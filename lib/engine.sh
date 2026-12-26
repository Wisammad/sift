#!/usr/bin/env bash

# shellcheck source=providers.sh
. "$LIB_DIR/providers.sh"
. "$LIB_DIR/findings.sh"
. "$LIB_DIR/reviewers.sh"
. "$LIB_DIR/github.sh"
. "$LIB_DIR/render.sh"
. "$LIB_DIR/post.sh"
. "$LIB_DIR/prompt.sh"
. "$LIB_DIR/diff.sh"
. "$LIB_DIR/verify.sh"
. "$LIB_DIR/graph.sh"
. "$LIB_DIR/brief.sh"

ONLY_PR=""; ONLY_REPO=""; DRY_RUN=false
RUN_LOCK_HELD=false
ACTIVE_CHECKOUT=""
ACTIVE_WORK=""
FANOUT_PIDS=""

cmd_run() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --pr)        ONLY_PR="$2"; shift 2 ;;
      --repo)      ONLY_REPO="$2"; shift 2 ;;
      --plan|--dry-run) DRY_RUN=true; shift ;;
      *) echo "sift run: unknown option $1" >&2; return 2 ;;
    esac
  done
  if [ -z "$ONLY_REPO" ] || [ -z "$ONLY_PR" ]; then
    echo "sift run: needs --repo OWNER/NAME --pr N" >&2; return 2
  fi

  cfg_ensure; cfg_backfill_defaults; sift_ensure_dirs
  sift_tmp_gc

  trap 'engine_checkout_release; pr_lock_release' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  engine_auth || return 1

  local provider="orchestrated"
  providers_load

  engine_repo "$ONLY_REPO" "$provider"
}

engine_run_lock_release() {
  if [ "$RUN_LOCK_HELD" = true ]; then lock_release; RUN_LOCK_HELD=false; fi
}

engine_checkout_dir() {
  printf '%s/checkout-%s-%s' "$RUNTMP" "$2" "$$"
}

engine_checkout_release() {
  [ -n "${ACTIVE_CHECKOUT:-}" ] && rm -rf "$ACTIVE_CHECKOUT"
  [ -n "${ACTIVE_WORK:-}" ] && rm -rf "$ACTIVE_WORK"
  ACTIVE_CHECKOUT=""; ACTIVE_WORK=""
}

engine_sweep() {
  local repo="$1" pr="$2" max="${3:-}"
  local result seen ids minor pass=0 outcome="" fresh=0 total=0 fresh_minor=0 total_minor=0

  [ -n "$max" ] || max="$(cfg_get '.maxPassesPerPr' 5)"
  case "$max" in ''|*[!0-9]*) max=5 ;; esac
  [ "$max" -lt 1 ] && max=1

  result="$RUNTMP/sweep-$pr-$$.json"
  seen="$RUNTMP/sweep-seen-$pr-$$.json"; echo '[]' > "$seen"
  SWEEP_FOUND="$RUNTMP/sweep-found-$pr-$$.json"; echo '[]' > "$SWEEP_FOUND"
  local brief="$RUNTMP/sweep-brief-$pr-$$.json"; rm -f "$brief"

  local sweep_started per_pass=""
  sweep_started="$(now_epoch)"

  log "sweeping $repo#$pr until a pass finds nothing new (at most $max pass(es))"

  while [ "$pass" -lt "$max" ]; do
    pass=$((pass + 1))
    rm -f "$result" 2>/dev/null
    log "--- pass $pass/$max ---"
    engine_sweep_pass "$repo" "$pr" "$result" "$brief" || true

    outcome="$(jq -r '.outcome // ""' "$result" 2>/dev/null)"

    ids="$(jq -c '(.ids // []) | map(select(. != null))' "$result" 2>/dev/null)"
    printf '%s' "$ids" | jq -e 'type == "array"' >/dev/null 2>&1 || ids='[]'
    fresh="$(jq -n --argjson ids "$ids" --slurpfile seen "$seen" \
      '($ids - $seen[0]) | unique | length' 2>/dev/null)"
    case "$fresh" in ''|*[!0-9]*) fresh=0 ;; esac
    minor="$(jq -c '(.minor // []) | map(select(. != null))' "$result" 2>/dev/null)"
    printf '%s' "$minor" | jq -e 'type == "array"' >/dev/null 2>&1 || minor='[]'
    fresh_minor="$(jq -n --argjson ids "$minor" --slurpfile seen "$seen" \
      '($ids - $seen[0]) | unique | length' 2>/dev/null)"
    case "$fresh_minor" in ''|*[!0-9]*) fresh_minor=0 ;; esac
    total_minor=$((total_minor + fresh_minor))
    jq --slurpfile seen "$seen" --slurpfile r "$result" '
      . + [($r[0].found // [])[] | select(.id as $i | $seen[0] | index($i) | not)]
      | unique_by(.id)' "$SWEEP_FOUND" > "$SWEEP_FOUND.t" 2>/dev/null \
      && mv "$SWEEP_FOUND.t" "$SWEEP_FOUND"
    jq -n --argjson ids "$ids" --argjson minor "$minor" --slurpfile seen "$seen" '($seen[0] + $ids + $minor) | unique' \
      > "$seen.t" 2>/dev/null && mv "$seen.t" "$seen"

    if [ "$outcome" != "posted" ]; then
      total=$((total + fresh))
      [ "$fresh" -gt 0 ] && per_pass="${per_pass:+$per_pass, }pass $pass: $fresh"
      log "sweep stopped after pass $pass: ${outcome:-the pass reported no outcome}"
      break
    fi

    if [ "$fresh" -eq 0 ]; then
      rm -f "$result" "$seen" "$brief" 2>/dev/null
      per_pass="${per_pass:+$per_pass, }pass $pass: 0"
      engine_sweep_summary "$repo" "$pr" "$pass" "$max" "$total" "$sweep_started" \
        "$per_pass" "clean — pass $pass raised nothing new" "$total_minor"
      return 0
    fi
    total=$((total + fresh))
    per_pass="${per_pass:+$per_pass, }pass $pass: $fresh"
    log "pass $pass posted $fresh new finding(s) — going again"
  done

  rm -f "$result" "$seen" "$brief" 2>/dev/null
  if [ "$outcome" != "posted" ]; then
    engine_sweep_summary "$repo" "$pr" "$pass" "$max" "$total" "$sweep_started" \
      "$per_pass" "stopped — ${outcome:-the pass reported no outcome}" "$total_minor"
    return 1
  fi
  log "milestone: $max passes on $repo#$pr, still finding things ($total posted)"
  log "run it again, or raise maxPassesPerPr in $CONFIG"
  engine_sweep_summary "$repo" "$pr" "$pass" "$max" "$total" "$sweep_started" \
    "$per_pass" "hit the $max-pass ceiling, still finding things" "$total_minor"
  return 0
}

engine_sweep_summary() {
  local repo="$1" pr="$2" passes="$3" max="$4" total="$5" started="$6" detail="$7" verdict="$8" minor="${9:-0}"
  local secs mins
  secs=$(( $(now_epoch) - started )); [ "$secs" -lt 0 ] && secs=0
  mins=$(( secs / 60 ))
  log "── sweep summary: $repo#$pr ──"
  log "   passes     $passes of $max"
  log "   findings   $total posted${detail:+  ($detail)}$([ "$minor" -gt 0 ] && echo " · $minor minor notes (P2)")"
  log "   totals     $(jq '{findings: .}' "${SWEEP_FOUND:-/dev/null}" 2>/dev/null \
    | jq -r -f "$SHARE_DIR/jq/counts.jq" 2>/dev/null || echo 'no findings') across $passes pass(es)"
  log "   badges     $(render_what <(jq '{findings: .}' "${SWEEP_FOUND:-/dev/null}") names)"
  rm -f "${SWEEP_FOUND:-}" 2>/dev/null
  log "   duration   ${mins}m$(printf '%02d' $(( secs % 60 )))s"
  log "   verdict    $verdict"
}

engine_sweep_pass() {
  SIFT_PASS_RESULT="$3" SIFT_SWEEP_BRIEF="$4" "$SIFT_APP/bin/$SIFT_SLUG" run --repo "$1" --pr "$2"
}

engine_found() { jq -c '[.findings[] | {id, severity, kind}]' "$1"; }

engine_pass_write() {
  [ -n "${SIFT_PASS_RESULT:-}" ] || return 0
  local ids="${4:-[]}" found="${5:-[]}" minor="${6:-[]}"
  printf '%s' "$ids" | jq -e 'type == "array"' >/dev/null 2>&1 || ids='[]'
  printf '%s' "$found" | jq -e 'type == "array"' >/dev/null 2>&1 || found='[]'
  printf '%s' "$minor" | jq -e 'type == "array"' >/dev/null 2>&1 || minor='[]'
  jq -nc --arg o "$1" --argjson f "${2:-0}" --arg h "${3:-}" --argjson ids "$ids" \
    --argjson found "$found" --argjson minor "$minor" \
    '{outcome:$o, findings:$f, head:$h, ids:$ids, found:$found, minor:$minor}' > "$SIFT_PASS_RESULT" 2>/dev/null || true
}

engine_fanout() {
  local repo="$1" max="${2:-}"
  local prs queue workers n i pid rc=0

  [ -n "$max" ] || max="$(cfg_get '.maxPassesPerPr' 5)"
  case "$max" in ''|*[!0-9]*) max=5 ;; esac
  [ "$max" -lt 1 ] && max=1

  workers="$(cfg_get '.fanoutWorkers' 3)"
  case "$workers" in ''|*[!0-9]*) workers=3 ;; esac
  [ "$workers" -lt 1 ] && workers=1
  [ "$workers" -gt 8 ] && workers=8

  if ! lock_acquire; then log "another run is active, exiting"; return 0; fi
  RUN_LOCK_HELD=true
  trap 'engine_fanout_stop; engine_run_lock_release; exit 130' INT TERM

  sift_ensure_dirs
  prs="$RUNTMP/fanout-prs-$$.json"
  queue="$RUNTMP/fanout-queue-$$.txt"
  gh_prs "$repo" "$prs" || {
    log "$repo: could not list PRs (no access?)"
    engine_run_lock_release
    trap - INT TERM
    return 1
  }
  jq -r 'sort_by(.createdAt // 0) | .[] | select(.draft != true) | (.number | tostring)' \
    "$prs" > "$queue" 2>/dev/null
  n="$(wc -l < "$queue" 2>/dev/null | tr -d ' ')"
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  [ "$n" -gt 0 ] && [ "$workers" -gt "$n" ] && workers="$n"

  log "fanout $repo: $n open PR(s), $workers worker(s) in parallel, $max pass(es) each"

  if [ "$n" -eq 0 ]; then
    rm -f "$prs" "$queue" 2>/dev/null
    engine_run_lock_release
    trap - INT TERM
    return 0
  fi

  FANOUT_PIDS=""
  i=1
  while [ "$i" -le "$workers" ]; do
    engine_fanout_worker "$repo" "$queue" "$max" "$i" &
    FANOUT_PIDS="$FANOUT_PIDS $!"
    i=$((i + 1))
  done
  for pid in $FANOUT_PIDS; do
    wait "$pid" || rc=1
  done
  FANOUT_PIDS=""
  rm -f "$prs" "$queue" 2>/dev/null
  engine_run_lock_release
  trap - INT TERM
  log "fanout $repo: done"
  return "$rc"
}

engine_fanout_stop() {
  local pid
  for pid in ${FANOUT_PIDS:-}; do
    kill "$pid" 2>/dev/null || true
  done
  FANOUT_PIDS=""
}

fanout_dequeue() {
  local queue="$1" pr="" locked=false
  sift_state_lock fanout-queue && locked=true
  if [ -s "$queue" ]; then
    pr="$(head -1 "$queue" | tr -d '\r\n')"
    tail -n +2 "$queue" > "$queue.t" 2>/dev/null && mv "$queue.t" "$queue"
  fi
  [ "$locked" = true ] && sift_state_unlock fanout-queue
  printf '%s' "$pr"
}

engine_fanout_worker() {
  local repo="$1" queue="$2" max="$3" id="$4" pr rc=0
  while :; do
    pr="$(fanout_dequeue "$queue")"
    [ -n "$pr" ] || break
    if pr_lock_busy "$repo" "$pr"; then
      log "fanout $id: #$pr is already being reviewed, skipping"
      continue
    fi
    log "fanout $id: taking $repo#$pr"
    engine_sweep "$repo" "$pr" "$max" || rc=1
    log "fanout $id: finished $repo#$pr"
  done
  log "fanout $id: queue empty, stopping"
  return "$rc"
}

parse_pr_url() {
  printf '%s' "$1" | sed -nE \
    's|^https://github\.com/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/pull/([1-9][0-9]*)(/[^?#]*)?([?#].*)?$|\1/\2 \3|p'
}

cmd_url() {
  local url="${1:-}" parsed repo pr arg plan=false
  shift 2>/dev/null || true

  parsed="$(printf '%s' "$url" | sed -nE \
    's|^https://github\.com/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/pulls/?([?#].*)?$|\1/\2|p')"
  if [ -n "$parsed" ]; then
    for arg in "$@"; do
      case "$arg" in
        --plan|--dry-run) echo "$SIFT_SLUG: --plan works on one PR URL, not on $url" >&2; return 2 ;;
      esac
    done
    cfg_ensure; cfg_backfill_defaults; sift_ensure_dirs
    engine_fanout "$parsed" ""
    return $?
  fi

  parsed="$(parse_pr_url "$url")"
  [ -n "$parsed" ] || { echo "not a GitHub pull request or pulls URL: $url" >&2; return 2; }
  repo="${parsed% *}"; pr="${parsed##* }"

  for arg in "$@"; do
    case "$arg" in
      --plan|--dry-run) plan=true ;;
    esac
  done

  cfg_ensure; cfg_backfill_defaults; sift_ensure_dirs
  sift_tmp_gc
  if [ "$plan" != true ]; then
    engine_sweep "$repo" "$pr" ""
    return $?
  fi
  cmd_run --repo "$repo" --pr "$pr" "$@"
}

engine_auth() {
  command -v gh  >/dev/null 2>&1 || { log "gh not found"; return 1; }
  command -v git >/dev/null 2>&1 || { log "git not found"; return 1; }
  SIFT_LOGIN="$(sift_login)"
  gh_pin_token "$SIFT_LOGIN" || { log "could not obtain a gh token for '$SIFT_LOGIN'"; return 1; }
  gh_assert_identity "$SIFT_LOGIN"
  case $? in
    1)
      log "token identity mismatch: token is '$GH_IDENTITY_ACTUAL', expected '$SIFT_LOGIN' — abort"
      return 1 ;;
    2)
      log "cannot reach the github api to confirm the token is '$SIFT_LOGIN' — abort, retrying next run"
      return 1 ;;
  esac
  export GIT_CONFIG_COUNT=1
  export GIT_CONFIG_KEY_0="url.https://x-access-token:${GH_TOKEN}@github.com/.insteadOf"
  export GIT_CONFIG_VALUE_0="https://github.com/"
  return 0
}

engine_repo() {
  local slug="$1" provider="$2" meta="$RUNTMP/meta-$$.json" entry
  gh_pr_meta "$slug" "$ONLY_PR" "$meta" || { log "$slug#$ONLY_PR: not found"; return 1; }
  entry="$(jq -c '{number, head, title, url, base}' "$meta")"
  rm -f "$meta"
  engine_pr "$slug" "$entry" "$provider"
}

engine_pr() {
  local slug="$1" entry="$2" provider="$3" pr rc
  pr="$(printf '%s' "$entry" | jq -r '.number')"
  if ! pr_lock_acquire "$slug" "$pr"; then
    log "  #$pr: another review of this PR is active, skipping"
    return 0
  fi
  engine_pr_unlocked "$slug" "$entry" "$provider"; rc=$?
  pr_lock_release
  return "$rc"
}

engine_pr_unlocked() {
  local slug="$1" entry="$2" provider="$3"
  local pr head title url base
  pr="$(printf '%s' "$entry"    | jq -r '.number')"
  head="$(printf '%s' "$entry"  | jq -r '.head')"
  title="$(printf '%s' "$entry" | jq -r '.title')"
  url="$(printf '%s' "$entry"   | jq -r '.url')"
  base="$(printf '%s' "$entry"  | jq -r '.base')"

  local prior last_sha=""
  if ! prior="$(gh_prior_review "$slug" "$pr")"; then
    log "  #$pr: could not read the earlier reviews — stopping"
    engine_pass_write "could not read the earlier reviews" 0 "$head"
    return 1
  fi
  [ -n "$prior" ] && last_sha="$(printf '%s' "$prior" | jq -r '.m.headSha // ""')"

  if [ "$DRY_RUN" != true ] && ! gh_pr_is_open "$slug" "$pr"; then
    log "  #$pr: already merged or closed, skipping"
    engine_pass_write "the PR is merged or closed"
    return 0
  fi

  engine_review_pr "$slug" "$pr" "$head" "$title" "$url" "$base" "$provider" "$last_sha" \
    "$(jq -r '.m.firstCode // empty' <<<"${prior:-null}")"
  local rc=$?
  engine_checkout_release
  return $rc
}

engine_drop_posted() {
  jq --slurpfile prior "$2" \
    '.findings |= map(select(. as $f | ($prior[0] | map(select(.fixed != true or .declined == true) | .id) | index($f.id)) == null))' \
    "$1" > "$1.next" 2>/dev/null && mv "$1.next" "$1"
}

engine_lint_note_once() {
  jq -e '.lint_note' "$1" >/dev/null || return 0
  local posted
  if ! posted="$(gh api --paginate "repos/$2/pulls/$3/reviews?per_page=100" --jq '.[].body // "" | select(contains("<!-- '"$SIFT_MARKER_NS"':review"))')"; then
    log "  #$3: lint suggestion left out: could not read the earlier reviews"
  elif ! grep -qF '**Could be a lint rule:**' <<<"$posted"; then
    return 0
  fi
  jq '.lint_note = null' "$1" > "$1.next" && mv "$1.next" "$1"
}

engine_review_pr() {
  local slug="$1" pr="$2" head="$3" title="$4" url="$5" base="$6" provider="$7" last_sha="$8"
  local work="$RUNTMP/pr-$pr-$$"; rm -rf "$work"; mkdir -p "$work/raw"
  ACTIVE_WORK="$work"

  [ "$DRY_RUN" != true ] && gh_status "$slug" "$head" pending "choosing reviewers"

  diff_fetch_files "$slug" "$pr" "$work/files.json"
  case $? in
    1) log "  #$pr: GitHub reports no changed files"
       engine_pass_write "GitHub returned no changed files"
       rm -rf "$work"; return 1 ;;
    2) log "  #$pr: could not read the changed files from GitHub${SIFT_FETCH_ERR:+ — $SIFT_FETCH_ERR}"
       engine_pass_write "could not read the changed files from GitHub"
       rm -rf "$work"; return 1 ;;
  esac
  diff_addressable "$work/files.json" "$work/addr.json"
  diff_annotated  "$work/files.json" "$work/diff.txt" "$(cfg_get '.maxDiffBytes' 400000)"
  if ! diff_growth "$work" "${9:-}"; then
    log "  #$pr: could not count the PR's lines of code — stopping"
    engine_pass_write "could not count the PR's lines of code" 0 "$head"
    rm -rf "$work"; return 1
  fi

  local repo_dir
  repo_dir="$(engine_checkout_dir "$slug" "$pr")"
  ACTIVE_CHECKOUT="$repo_dir"
  if ! engine_checkout "$slug" "$pr" "$repo_dir"; then
    log "  #$pr: could not check out the PR, so nothing can be verified — stopping"
    rm -rf "$repo_dir"; ACTIVE_CHECKOUT=""
    [ "$DRY_RUN" != true ] && gh_status "$slug" "$head" error "could not check out the PR"
    engine_pass_write "could not check out the PR" 0 "$head"
    rm -rf "$work"; return 1
  fi

  local graph_on; graph_on="$(cfg_get '.graph.enabled' false)"
  [ "$graph_on" = true ] || log "  #$pr: graph: off (graph.enabled)"
  if [ "$graph_on" = true ] && ! graph_build "$slug" "$pr" "$repo_dir" "$work/files.json" "$work/graph.md"; then
    log "  #$pr: the code graph failed: $GRAPH_ERR — stopping"
    rm -rf "$repo_dir"; ACTIVE_CHECKOUT=""
    [ "$DRY_RUN" != true ] && gh_status "$slug" "$head" error "the code graph failed: $GRAPH_ERR"
    engine_pass_write "the code graph failed: $GRAPH_ERR" 0 "$head"
    rm -rf "$work"; return 1
  fi

  if [ "$DRY_RUN" != true ] && ! brief_ensure "$slug" "$pr" "$base" "$repo_dir" "$work" "${SIFT_SWEEP_BRIEF:-$work/brief.json}"; then
    log "  #$pr: the project brief failed: $BRIEF_ERR — stopping"
    rm -rf "$repo_dir"; ACTIVE_CHECKOUT=""
    gh_status "$slug" "$head" error "the project brief failed: $BRIEF_ERR"
    engine_pass_write "the project brief failed: $BRIEF_ERR" 0 "$head"
    rm -rf "$work"; return 1
  fi

  gh_pr_meta "$slug" "$pr" "$work/pr.json" || printf '{"number":%s,"title":"%s","body":"","base":"%s","author":""}' "$pr" "$title" "$base" > "$work/pr.json"
  gh_pr_agent_evidence "$slug" "$pr" "$work/pr.json" "$work/agent-evidence.txt"
  reviewers_plan "$work/agent-evidence.txt" "$work/review-plan.json"
  local plan_note
  plan_note="$(jq -r '.note // ""' "$work/review-plan.json")"
  [ -n "$plan_note" ] && log "  #$pr: $plan_note"
  gh_ticket_context "$slug" "$pr" "$work/pr.json" "$work/ticket.txt" >/dev/null
  : > "$work/prior.txt"
  local prior_json="$work/prior.json"; echo '[]' > "$prior_json"
  if [ -n "$last_sha" ]; then
    if ! gh_prior_findings "$slug" "$pr" > "$prior_json"; then
      log "  #$pr: could not read the findings already posted on this PR"
      [ "$DRY_RUN" != true ] && gh_status "$slug" "$head" error "could not read earlier findings"
      engine_pass_write "could not read the findings already posted on this PR"
      rm -rf "$work"; return 1
    fi
    jq -r 'def one: tostring | gsub("[\\n\\r`]+"; " ") | .[0:200];
      (map(select(.declined == true)) + map(select(.declined != true)))[]
      | "- " + (if (.id // "" | tostring | test("^[0-9a-f]{6,64}$")) then "[\(.id)] " else "" end)
        + "\(.severity // "?" | one): \(.path // "?" | one):\(.line // "?" | one)"
        + (if (.title // "") != "" then " — \(.title | one)" else "" end)
        + (if .declined == true then " — DECLINED (\(.declinedHow // "declined" | one)), do not raise again" elif .fixed == true then " — FIXED earlier: if it is reported again, it came back" else "" end)' \
      "$prior_json" > "$work/prior.txt" 2>/dev/null
  fi

  prompt_build "$repo_dir" "$slug" "$work/pr.json" "$work/diff.txt" \
               "$work/ticket.txt" "$work/prior.txt" "$work/prompt.txt" "" "" "$work/brief.json"

  if [ "$DRY_RUN" = true ]; then
    engine_dry_run "$work" "$slug" "$pr" "$head" "$base" "$provider" "$repo_dir"
    rm -rf "$work"; return 0
  fi

  if ! provider_claude_probe | jq -e '.available and .authed' >/dev/null; then
    log "  #$pr: the verifier needs claude, installed and signed in, and it is not — stopping"
    gh_status "$slug" "$head" error "the verifier needs claude"
    engine_pass_write "the verifier needs the claude CLI" 0 "$head"
    rm -rf "$work"; return 1
  fi

  if ! reviewers_run "$work/review-plan.json" "$work/prompt.txt" "$repo_dir" "$work" \
     || ! reviewers_merge "$work/review-plan.json" "$work" "$work/norm.json" "$work/review-plan-final.json"; then
    local kind="reviewer_failure" errors
    errors="$(jq -rs '[.[] | select(.ok != true) | (.provider + ": " + (.error // "failed"))] | join("; ")' "$work"/meta-*.json 2>/dev/null)"
    log "  #$pr: review failed ${errors:+($errors)}"
    log "  #$pr: reviewers: $(reviewers_timings "$work")"
    rm -rf "$SIFT_HOME/last-failure"
    cp -R "$work" "$SIFT_HOME/last-failure" 2>/dev/null \
      && log "  #$pr: raw output kept at $SIFT_HOME/last-failure"
    gh_status "$slug" "$head" error "review failed: $kind"
    engine_pass_write "the review itself failed${errors:+ ($errors)}" 0 "$head"
    rm -rf "$work"; return 1
  fi
  log "  #$pr: reviewers: $(reviewers_timings "$work")"

  if [ -s "$prior_json" ] && [ "$(jq 'length' "$prior_json")" != "0" ]; then
    engine_drop_posted "$work/norm.json" "$prior_json"
  fi

  engine_lint_note_once "$work/norm.json" "$slug" "$pr"

  if ! verify_run "$work" "$slug" "$pr" "$repo_dir"; then
    log "  #$pr: verifier failed ($VERIFY_ERR)"
    rm -rf "$SIFT_HOME/last-failure"
    cp -R "$work" "$SIFT_HOME/last-failure" 2>/dev/null \
      && log "  #$pr: raw output kept at $SIFT_HOME/last-failure"
    gh_status "$slug" "$head" error "review failed: verifier"
    engine_pass_write "the review itself failed (verifier: $VERIFY_ERR)" 0 "$head"
    rm -rf "$work"; return 1
  fi

  engine_publish "$work" "$slug" "$pr" "$head" "$base" "$title" "$url" "$provider" "$prior_json" "$last_sha"
  local rc=$?
  rm -rf "$work"
  return $rc
}

engine_publish() {
  local work="$1" slug="$2" pr="$3" head="$4" base="$5" title="$6" url="$7" provider="$8" prior_json="$9"
  local last_sha="${10:-}"
  local plan="$work/review-plan-final.json" model cost
  provider="$(jq -r '[.reviewers[].provider] | join("+")' "$plan" 2>/dev/null)"
  model="$(jq -r '[.reviewers[] | (.provider + "/" + (.model // .provider))] | join(" + ")' "$plan" 2>/dev/null)"
  cost="$(jq '[.reviewers[].costUsd // 0] | add // 0 | . * 100 | round / 100' "$plan" 2>/dev/null)"

  diff_split_findings "$work/norm.json" "$work/addr.json" "$work/split.json"
  local event=COMMENT
  render_review_body "$work/norm.json" "$work/split.json" "$pr" "$head" "$base" \
                     "$provider" "$model" "$SIFT_LOGIN" "$work/files.json" "$event" "$plan" "$work/dropped.json" "$slug" > "$work/body.md"
  if ! post_build_review "$work/split.json" "$work/body.md" "$head" "$event" \
                         "$provider" "$model" "$pr" "$work/review.json"; then
    gh_status "$slug" "$head" error "review payload was incomplete"
    engine_pass_write "the review payload was incomplete" 0 "$head"
    return 1
  fi

  if ! gh_pr_is_open "$slug" "$pr"; then
    log "  #$pr: merged or closed during the review — not posting"
    engine_pass_write "the PR merged or closed during the review" 0 "$head"
    return 0
  fi

  local review_url
  if ! review_url="$(post_review "$slug" "$pr" "$work/review.json" "$work/err.json")"; then
    log "  #$pr: posting failed — $(head -c 200 "$work/err.json" 2>/dev/null)"
    rm -rf "$SIFT_HOME/last-failure"
    cp -R "$work" "$SIFT_HOME/last-failure" 2>/dev/null \
      && log "  #$pr: failed payload kept at $SIFT_HOME/last-failure"
    gh_status "$slug" "$head" error "could not post review"
    engine_pass_write "the review could not be posted" 0 "$head"
    return 1
  fi

  if [ -s "$prior_json" ] && [ "$(jq 'length' "$prior_json")" != "0" ] \
     && [ "$last_sha" != "$head" ]; then
    jq -c '.fixed_prior // []' "$work/norm.json" > "$work/fixedids.json"
    post_fixed_replies "$slug" "$pr" "$prior_json" "$work/fixedids.json" "$head"
  fi

  local counts inline_n
  counts="$(render_counts "$work/norm.json")"
  inline_n="$(jq '.inline | length' "$work/split.json")"
  local outcome=posted
  if [ "$(jq '.alone' "$plan")" = true ]; then
    outcome="only one reviewer answered and two are needed ($(jq -r '[.reviewers[] | select(.ok | not) | .provider + ": " + .error] | join("; ") | if . == "" then "no other is ready on this machine" else . end' "$plan"))"
    gh_status "$slug" "$head" error "only one reviewer answered · $counts" "$review_url"
  else
    gh_status "$slug" "$head" success "$counts · $model" "$review_url"
  fi

  engine_pass_write "$outcome" \
    "$(jq '.findings | length' "$work/norm.json" 2>/dev/null || echo 0)" "$head" \
    "$(jq -c '[.findings[] | select(.severity != "P2") | .id]' "$work/norm.json" 2>/dev/null || echo '[]')" \
    "$(engine_found "$work/norm.json" 2>/dev/null || echo '[]')" \
    "$(jq -c '[.findings[] | select(.severity == "P2") | .id]' "$work/norm.json" 2>/dev/null || echo '[]')"
  log "  #$pr: posted — $counts ($inline_n inline)${cost:+, \$$cost}"
  [ "$outcome" = posted ]
}

engine_dry_run() {
  local work="$1" slug="$2" pr="$3" head="$4" base="$5" provider="$6"
  local rules_dir="${7:-$work}"
  local contributor reviewers
  contributor="$(jq -r 'if .contributor.detected then .contributor.label else "none detected" end' "$work/review-plan.json")"
  reviewers="$(jq -r '[.reviewers[].label] | join(" + ")' "$work/review-plan.json")"
  echo
  echo "── dry run: $slug#$pr @ $(trunc "$head" 7) ────────────────────"
  echo "coding agent:      $contributor"
  echo "reviewers:         $reviewers (parallel)"
  echo "prompt:            $(wc -c < "$work/prompt.txt" | tr -d ' ') bytes  ($work/prompt.txt)"
  echo "diff:              $(wc -c < "$work/diff.txt" | tr -d ' ') bytes, $(jq 'length' "$work/files.json") files"
  echo "addressable lines: $(jq 'length' "$work/addr.json")"
  echo "review rules from: $(prompt_discover "$rules_dir" "$slug" 2>/dev/null | sed "s|$rules_dir/||" || echo '(none named)')"
  echo "project brief:     $(brief_sources "$(sift_repo_dir "$slug")" "origin/$base" 2>/dev/null | wc -l | tr -d ' ') written sources on origin/$base (a real run has the model read them)"
  echo "ticket context:    $([ -s "$work/ticket.txt" ] && echo "$(wc -c < "$work/ticket.txt" | tr -d ' ') bytes" || echo none)"
  echo "verifier:          $(cfg_get '.verifier.model' "$SIFT_VERIFIER_DEFAULT_MODEL") (would check every candidate finding after the reviewers)"
  echo "verdict would be:  comment → (computed after findings)"
  echo
  echo "no model was called and nothing was posted."
  echo "to see the assembled prompt:  less $work/prompt.txt"
  rm -rf "$SIFT_HOME/last-dry-run"
  cp -R "$work" "$SIFT_HOME/last-dry-run" 2>/dev/null && echo "copy kept at: $SIFT_HOME/last-dry-run"
}

engine_base_refresh() {
  local base="$1" lock err tries=0
  lock="$STATE_LOCKS_DIR/base-fetch-$(sift_hash "$base")"
  mkdir -p "$STATE_LOCKS_DIR" 2>/dev/null
  while ! lock_acquire "$lock" 20; do
    tries=$((tries + 1))
    [ "$tries" -ge 600 ] && { log "  base refresh: lock still held after 10m, skipping"; return 0; }
    sleep 1
  done
  err="${RUNTMP:-/tmp}/.base-fetch-err-$$"
  if ! git -C "$base" fetch --quiet origin 2>"$err"; then
    log "  base refresh failed (checkout will fetch itself): $(head -c 200 "$err" 2>/dev/null)"
  fi
  rm -f "$err"
  lock_release "$lock"
  return 0
}

engine_base_init() {
  local slug="$1" base="$2" lock tmp cerr tries=0
  lock="$STATE_LOCKS_DIR/base-init-$(sift_hash "$base")"
  mkdir -p "$STATE_LOCKS_DIR" "$(dirname "$base")" 2>/dev/null
  while ! lock_acquire "$lock" 60; do
    tries=$((tries + 1))
    [ "$tries" -ge 1800 ] && { log "  base clone: lock still held after 30m, giving up"; return 1; }
    sleep 1
  done
  rm -rf "$base"+cloning-* 2>/dev/null
  if [ -d "$base/.git" ]; then lock_release "$lock"; return 0; fi
  log "  no local base for $slug yet — cloning it once from GitHub"
  tmp="$base+cloning-$$"; cerr="${RUNTMP:-/tmp}/.clone-err-$$"
  rm -rf "$tmp"
  if ! git clone --quiet "https://github.com/$slug.git" "$tmp" 2>"$cerr"; then
    log "  base clone failed: $(head -c 200 "$cerr" 2>/dev/null)"
    rm -rf "$tmp"; rm -f "$cerr"; lock_release "$lock"; return 1
  fi
  rm -f "$cerr"
  rm -rf "$base"
  mv "$tmp" "$base" || { rm -rf "$tmp"; lock_release "$lock"; return 1; }
  lock_release "$lock"
  return 0
}

engine_checkout() {
  local slug="$1" pr="$2" dir="$3" base cerr
  base="$(sift_repo_dir "$slug")"
  cerr="${RUNTMP:-/tmp}/.clone-err-$$"
  if [ ! -d "$base/.git" ]; then
    engine_base_init "$slug" "$base" || return 1
  fi
  git -C "$base" config gc.auto 0 >/dev/null 2>&1 || true
  engine_base_refresh "$base"

  rm -rf "$dir"
  if ! git clone --quiet --shared --no-checkout "$base" "$dir" 2>"$cerr"; then
    log "  copy from the local base failed: $(head -c 200 "$cerr" 2>/dev/null)"
    log "  (base: $base — check it with: git -C \"$base\" fsck)"
    rm -rf "$dir"; rm -f "$cerr"; return 1
  fi
  rm -f "$cerr"
  git -C "$dir" remote set-url origin "https://github.com/$slug.git" 2>/dev/null
  local ferr="${RUNTMP:-/tmp}/.fetch-err-$$"
  if ! git -C "$dir" fetch --quiet origin 2>"$ferr"; then
    log "  fetch failed in $dir: $(head -c 200 "$ferr" 2>/dev/null)"
    rm -f "$ferr"; return 1
  fi
  if ! { git -C "$dir" fetch --quiet origin "pull/$pr/head" 2>"$ferr" \
         && git -C "$dir" checkout --quiet --detach FETCH_HEAD 2>"$ferr"; }; then
    log "  checkout of pull/$pr/head failed: $(head -c 200 "$ferr" 2>/dev/null)"
    rm -f "$ferr"; return 1
  fi
  rm -f "$ferr"
  return 0
}
