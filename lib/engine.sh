#!/usr/bin/env bash
# engine.sh — one PR: auth → review in passes until clean → post.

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
REVIEWS_THIS_RUN=0
RUN_LOCK_HELD=false
ACTIVE_CHECKOUT=""
ACTIVE_WORK=""
FANOUT_PIDS=""

# One pass over one PR: the unit a sweep spawns (`sift run --repo X --pr N`).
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

  # Cleanup runs once, on EXIT. INT/TERM only exit, which fires the EXIT trap.
  # A trap on INT/TERM that cleaned up without exiting deleted the live review's
  # scratch and then let the run carry on against it. (No `exit` inside the EXIT
  # trap itself: bash 3.2 re-enters it.)
  trap 'engine_checkout_release; pr_lock_release' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  log "=== run start (pr #$ONLY_PR) $([ "$DRY_RUN" = true ] && echo '(dry run)')"

  engine_auth || return 1

  local provider="orchestrated"
  # Load every adapter in THIS shell: contributor-aware reviews select two per PR.
  providers_load
  log "review mode: contributor-aware parallel reviewers"

  engine_repo "$ONLY_REPO" "$provider"

  log "=== run done ($REVIEWS_THIS_RUN reviewed) ==="
}

engine_run_lock_release() {
  if [ "$RUN_LOCK_HELD" = true ]; then lock_release; RUN_LOCK_HELD=false; fi
}

# Every review gets its own copy, made fresh and deleted when the review ends —
# every pass of a sweep. The shared base under repos/ is
# only ever an object store to clone from, never a tree a review reads: a copy
# reused across reviews carried one review's state into the next, and one left
# behind by a failed fetch was picked up by the next pass as-is. A copy is a
# local `--shared` clone of a base kept fresh by engine_base_refresh, so making
# it per review costs well under a second and no network.
engine_checkout_dir() {
  printf '%s/checkout-%s-%s' "$RUNTMP" "$2" "$$"
}

# Deletes this process's review copy and review scratch. Called when each review
# returns and again from the EXIT/INT/TERM trap, so a killed or crashed review
# leaves nothing behind either; sift_tmp_gc only has to catch a SIGKILL.
engine_checkout_release() {
  [ -n "${ACTIVE_CHECKOUT:-}" ] && rm -rf "$ACTIVE_CHECKOUT"
  [ -n "${ACTIVE_WORK:-}" ] && rm -rf "$ACTIVE_WORK"
  ACTIVE_CHECKOUT=""; ACTIVE_WORK=""
}

# --- sweep: one PR, reviewed until a pass finds nothing new ----------------
#
# One paste of a PR link used to be one review, and a second problem hiding
# behind the first stayed hidden until somebody ran the command again by hand.
# That manual restart worked for a reason worth automating: every pass reads the
# findings already posted on this PR (gh_prior_findings), tells the model not to
# raise them again, and posts only what is new. The passes therefore converge —
# the pass that adds nothing is the pass that says the PR is clean.
#
# "New" is decided from the finding IDS this sweep has already seen, not from a
# per-pass count. GitHub's own dedupe cannot close the loop on its own: it works
# off the inline comments on the PR (gh_prior_findings), and a finding on a line
# outside the diff is never an inline comment — it is demoted into the review
# body, where the next pass cannot see it, and would be raised again by every
# pass forever. Tracking ids here is what makes the sweep converge on those too.
#
# Bounded on purpose. Each pass is a real review, on a provider that meters.
# maxPassesPerPr is the ceiling, and the loop stops well short of it on any
# outcome that is not "posted something new" — a failure, the PR merging
# underneath it. It never spins on a no-op.
engine_sweep() {
  local repo="$1" pr="$2" max="${3:-}"
  local result seen ids minor pass=0 outcome="" findings=0 fresh=0 total=0 fresh_minor=0 total_minor=0

  [ -n "$max" ] || max="$(cfg_get '.maxPassesPerPr' 5)"
  case "$max" in ''|*[!0-9]*) max=5 ;; esac
  [ "$max" -lt 1 ] && max=1

  # Keyed on the PR as well as $$: fanout workers are background jobs of one
  # shell, and in bash a background job's $$ is still the parent's pid, so $$
  # alone gave every worker the same files.
  result="$RUNTMP/sweep-$pr-$$.json"
  seen="$RUNTMP/sweep-seen-$pr-$$.json"; echo '[]' > "$seen"
  # Every finding new to THIS sweep, with its severity, for the one-line total.
  SWEEP_FOUND="$RUNTMP/sweep-found-$pr-$$.json"; echo '[]' > "$SWEEP_FOUND"
  # The project brief: pass 1 builds it, the later passes read it, and it ends with the sweep.
  local brief="$RUNTMP/sweep-brief-$pr-$$.json"; rm -f "$brief"

  # Each pass is a separate review with its own fresh copy (engine_checkout_dir).
  local sweep_started per_pass=""
  sweep_started="$(now_epoch)"

  log "sweeping $repo#$pr until a pass finds nothing new (at most $max pass(es))"

  while [ "$pass" -lt "$max" ]; do
    pass=$((pass + 1))
    rm -f "$result" 2>/dev/null
    log "--- pass $pass/$max ---"
    engine_sweep_pass "$repo" "$pr" "$result" "$brief" || true

    # An absent or unreadable result means the pass never reached a decision it
    # could report: it was gated, it crashed, or someone interrupted it. There
    # is nothing to converge on either way, so stop rather than pay for another.
    outcome="$(jq -r '.outcome // ""' "$result" 2>/dev/null)"
    findings="$(jq -r '.findings // 0' "$result" 2>/dev/null)"
    case "$findings" in ''|*[!0-9]*) findings=0 ;; esac

    if [ "$outcome" != "posted" ]; then
      log "sweep stopped after pass $pass: ${outcome:-the pass reported no outcome}"
      break
    fi

    ids="$(jq -c '(.ids // []) | map(select(. != null))' "$result" 2>/dev/null)"
    printf '%s' "$ids" | jq -e 'type == "array"' >/dev/null 2>&1 || ids='[]'
    fresh="$(jq -n --argjson ids "$ids" --slurpfile seen "$seen" \
      '($ids - $seen[0]) | unique | length' 2>/dev/null)"
    case "$fresh" in ''|*[!0-9]*) fresh=0 ;; esac
    # P2 notes are in the review body only: they never keep the sweep going, and are counted apart.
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

    if [ "$fresh" -eq 0 ]; then
      if [ "$findings" -eq 0 ]; then
        log "pass $pass found nothing — $repo#$pr is clean after $pass pass(es), $total finding(s) posted"
      else
        log "pass $pass raised nothing this sweep had not already seen — done after $pass pass(es), $total finding(s) posted"
      fi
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
  # The sweep ends on its own once a pass raises nothing new, so this only catches
  # a sweep that would otherwise never terminate. It is a loop guard, not a quota,
  # and reaching it is a result, not a failure, so say so and exit 0.
  log "milestone: $max passes on $repo#$pr, still finding things ($total posted)"
  log "run it again, or raise maxPassesPerPr in $CONFIG"
  engine_sweep_summary "$repo" "$pr" "$pass" "$max" "$total" "$sweep_started" \
    "$per_pass" "hit the $max-pass ceiling, still finding things" "$total_minor"
  return 0
}

# What the whole loop did, once, at the end — the per-pass lines scroll away and
# the thing you actually want ("did this converge, and what did it cost") was
# never stated anywhere.
engine_sweep_summary() {   # <repo> <pr> <passes> <max> <total> <started> <per-pass> <verdict> <minor>
  local repo="$1" pr="$2" passes="$3" max="$4" total="$5" started="$6" detail="$7" verdict="$8" minor="${9:-0}"
  local secs mins
  secs=$(( $(now_epoch) - started )); [ "$secs" -lt 0 ] && secs=0
  mins=$(( secs / 60 ))
  log "── sweep summary: $repo#$pr ──"
  log "   passes     $passes of $max"
  log "   findings   $total posted${detail:+  ($detail)}$([ "$minor" -gt 0 ] && echo " · $minor minor notes (P2)")"
  # One line for the whole sweep: what was found, by severity, across its passes.
  log "   totals     $(jq '{findings: .}' "${SWEEP_FOUND:-/dev/null}" 2>/dev/null \
    | jq -r -f "$SHARE_DIR/jq/counts.jq" 2>/dev/null || echo 'no findings') across $passes pass(es)"
  rm -f "${SWEEP_FOUND:-}" 2>/dev/null
  log "   duration   ${mins}m$(printf '%02d' $(( secs % 60 )))s"
  log "   checkout   a fresh copy per pass, deleted when it ended"
  log "   verdict    $verdict"
}

# engine_sweep_pass <repo> <pr> <result-file> <brief-file>
#
# One pass, in a FRESH process. Looping in-process would carry pass 1's
# REVIEWS_THIS_RUN and EXIT trap into pass 2, and the cleanup trap would fire
# once at the very end instead of after each pass.
engine_sweep_pass() {
  SIFT_PASS_RESULT="$3" SIFT_SWEEP_BRIEF="$4" "$SIFT_APP/bin/$SIFT_SLUG" run --repo "$1" --pr "$2"
}

# engine_pass_write <outcome> [findings] [head] [ids-json] [found-json] [minor-ids-json] — how this run ended,
# for the sweep loop that spawned it. A no-op when nobody asked, so no other
# caller has to know the mechanism exists.
#
# Written only where a run reaches a decision. Every other exit leaves the file
# absent, and engine_sweep reads absence as "stop" — the loop continues on an
# explicit `posted` carrying a finding id it has not seen, and on nothing else,
# so a path nobody instrumented can cost a sweep its remaining passes but can
# never make it spin.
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

# --- fanout: every open PR, N workers, each sweeping until clean -----------
#
# Pasting the repo's /pulls page is "audit everything", not "audit the one PR
# in the address bar". One worker per PR would serialize a backlog; one
# process for the whole list already exists (`sift run --repo`) and cannot
# overlap. fanoutWorkers (default 3) background workers pull from a shared
# queue: each one sweeps a PR up to maxPassesPerPr, then takes the next PR
# that no other worker — and no other Sift on this machine — is holding.
#
# The parent keeps the global run lock so a second fanout does not start
# underneath this. The workers themselves are exact-PR sweeps, so they skip that
# lock and only contend on per-PR locks.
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

# fanout_dequeue <queue-file> — atomically pop the next PR number. Empty → "".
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
  local repo="$1" queue="$2" max="$3" id="$4" pr
  while :; do
    pr="$(fanout_dequeue "$queue")"
    [ -n "$pr" ] || break
    if pr_lock_busy "$repo" "$pr"; then
      log "fanout $id: #$pr is already being reviewed, skipping"
      continue
    fi
    log "fanout $id: taking $repo#$pr"
    engine_sweep "$repo" "$pr" "$max" || true
    log "fanout $id: finished $repo#$pr"
  done
  log "fanout $id: queue empty, stopping"
}

# parse_pr_url <url> — "owner/repo N" for a pull request URL (any tab, query or
# fragment after the number), empty otherwise.
parse_pr_url() {
  # GitHub's Files/Commits/Checks tabs put a path segment after the number
  # (.../pull/23/files, .../pull/23/checks?check_run_id=5) — exactly what the
  # address bar holds on those tabs, and a normal thing to paste. `/?` only
  # tolerated a single bare trailing slash, so those pastes were rejected.
  printf '%s' "$1" | sed -nE \
    's|^https://github\.com/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/pull/([1-9][0-9]*)(/[^?#]*)?([?#].*)?$|\1/\2 \3|p'
}

# `sift <PR_URL>` — review exactly the pull request someone pasted, in passes.
# `sift <repo>/pulls` — fan the same sweep out across every open PR.
cmd_url() {
  local url="${1:-}" parsed repo pr arg plan=false
  shift 2>/dev/null || true

  # The repo's pull-request list (`.../pulls`, query string included) is "every
  # open PR", not a single review. Parsed first so `/pulls` cannot be mistaken
  # for a malformed `/pull/N`.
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
      # A dry run posts nothing, so there is no new posted finding for a second
      # pass to read back and nothing for the loop to converge on. One pass.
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
      # Abort, but do not blame the token: every later step is an API call too, so
      # there is nothing useful to do this pass; an unreachable API is transient
      # and must not read as a wrong token.
      log "cannot reach the github api to confirm the token is '$SIFT_LOGIN' — abort, retrying next run"
      return 1 ;;
  esac
  # git gets its credentials from the token via URL rewrite, not the keychain.
  # Env vars mean every child git process inherits it.
  export GIT_CONFIG_COUNT=1
  export GIT_CONFIG_KEY_0="url.https://x-access-token:${GH_TOKEN}@github.com/.insteadOf"
  export GIT_CONFIG_VALUE_0="https://github.com/"
  return 0
}

# --- per repo -------------------------------------------------------------
engine_repo() {
  local slug="$1" provider="$2" meta="$RUNTMP/meta-$$.json" entry
  gh_pr_meta "$slug" "$ONLY_PR" "$meta" || { log "$slug#$ONLY_PR: not found"; return 1; }
  entry="$(jq -c '{number, head, title, url, base}' "$meta")"
  rm -f "$meta"
  engine_pr "$slug" "$entry" "$provider" || true
}

# --- per PR ---------------------------------------------------------------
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

  # The last review's head sha: the findings it posted drive what a later pass
  # must not raise again.
  local prior last_sha=""
  prior="$(gh_prior_review "$slug" "$pr")"
  [ -n "$prior" ] && last_sha="$(printf '%s' "$prior" | jq -r '.m.headSha // ""')"

  # --- gate: is it still open? (1 call, saves a whole model run) ---
  # Reviewing a merged PR costs a model call and posts advice nobody will read.
  if [ "$DRY_RUN" != true ] && ! gh_pr_is_open "$slug" "$pr"; then
    log "  #$pr: already merged or closed, skipping"
    engine_pass_write "the PR is merged or closed"
    return 0
  fi

  engine_review_pr "$slug" "$pr" "$head" "$title" "$url" "$base" "$provider" "$last_sha"
  local rc=$?
  engine_checkout_release
  return $rc
}

# engine_drop_posted <norm.json> <prior.json> — drop findings already posted on the PR.
# One that was fixed (Sift's "no longer flagged" or a "Fixed in" reply) is kept: the bug
# came back, so it is raised again. A later decline still wins over an earlier fix.
engine_drop_posted() {
  jq --slurpfile prior "$2" \
    '.findings |= map(select(. as $f | ($prior[0] | map(select(.fixed != true or .declined == true) | .id) | index($f.id)) == null))' \
    "$1" > "$1.next" 2>/dev/null && mv "$1.next" "$1"
}

# --- the actual review ----------------------------------------------------
engine_review_pr() {
  local slug="$1" pr="$2" head="$3" title="$4" url="$5" base="$6" provider="$7" last_sha="$8"
  local work="$RUNTMP/pr-$pr-$$"; rm -rf "$work"; mkdir -p "$work/raw"
  ACTIVE_WORK="$work"

  log "  #$pr: reviewing ($title)"
  [ "$DRY_RUN" != true ] && gh_status "$slug" "$head" pending "selecting independent reviewers"

  # 1. the diff, from GitHub (source of truth for what is commentable)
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

  # 2. a checkout, so the model can read surrounding code
  local repo_dir
  repo_dir="$(engine_checkout_dir "$slug" "$pr")"
  ACTIVE_CHECKOUT="$repo_dir"
  if ! engine_checkout "$slug" "$pr" "$repo_dir"; then
    # The verifier must read the code, so a diff-only review could never post:
    # stop here, before the reviewers spend anything.
    log "  #$pr: could not check out the PR, so nothing can be verified — stopping"
    rm -rf "$repo_dir"; ACTIVE_CHECKOUT=""
    [ "$DRY_RUN" != true ] && gh_status "$slug" "$head" error "could not check out the PR"
    engine_pass_write "could not check out the PR" 0 "$head"
    rm -rf "$work"; return 1
  fi

  # The graph is part of what every reviewer and the verifier are given: without it the
  # pass would be a different review, so a failure stops the pass instead of degrading it.
  if [ "$(cfg_get '.graph.enabled' false)" = true ] && ! graph_build "$slug" "$pr" "$repo_dir" "$work/files.json" "$work/graph.md"; then
    log "  #$pr: the code graph failed: $GRAPH_ERR — stopping"
    rm -rf "$repo_dir"; ACTIVE_CHECKOUT=""
    [ "$DRY_RUN" != true ] && gh_status "$slug" "$head" error "the code graph failed: $GRAPH_ERR"
    engine_pass_write "the code graph failed: $GRAPH_ERR" 0 "$head"
    rm -rf "$work"; return 1
  fi

  # What the project says about itself goes to every reviewer and the verifier: a pass
  # without it would be a different review, so a failure stops the pass. A dry run calls no model.
  if [ "$DRY_RUN" != true ] && ! brief_ensure "$slug" "$pr" "$base" "$repo_dir" "$work" "${SIFT_SWEEP_BRIEF:-$work/brief.json}"; then
    log "  #$pr: the project brief failed: $BRIEF_ERR — stopping"
    rm -rf "$repo_dir"; ACTIVE_CHECKOUT=""
    gh_status "$slug" "$head" error "the project brief failed: $BRIEF_ERR"
    engine_pass_write "the project brief failed: $BRIEF_ERR" 0 "$head"
    rm -rf "$work"; return 1
  fi

  # 3. context: PR meta, ticket, findings already posted
  gh_pr_meta "$slug" "$pr" "$work/pr.json" || printf '{"number":%s,"title":"%s","body":"","base":"%s","author":""}' "$pr" "$title" "$base" > "$work/pr.json"
  gh_pr_agent_evidence "$slug" "$pr" "$work/pr.json" "$work/agent-evidence.txt"
  reviewers_plan "$work/agent-evidence.txt" "$work/review-plan.json"
  local contributor reviewer_names plan_note
  # Every detected contributor, not just the highest-scoring one — the whole
  # point is that none of them is asked to review.
  contributor="$(jq -r 'if (.contributors // []) | length > 0
                        then [.contributors[].label] | join(" + ")
                        else "none detected" end' "$work/review-plan.json")"
  reviewer_names="$(jq -r '[.reviewers[].label] | join(" + ")' "$work/review-plan.json")"
  plan_note="$(jq -r '.note // ""' "$work/review-plan.json")"
  log "  #$pr: coding-agent contributor(s): $contributor"
  log "  #$pr: independent reviewers (parallel): $reviewer_names"
  [ -n "$plan_note" ] && log "  #$pr: $plan_note"
  gh_ticket_context "$slug" "$pr" "$work/pr.json" "$work/ticket.txt" >/dev/null
  : > "$work/prior.txt"
  local prior_json="$work/prior.json"; echo '[]' > "$prior_json"
  if [ -n "$last_sha" ]; then
    # Without these, the pass would post every earlier finding again: stop instead.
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
    log "  #$pr: prior findings (last reviewed $(trunc "$last_sha" 7), $(jq 'length' "$prior_json") prior finding(s), $(jq '[.[] | select(.declined)] | length' "$prior_json") declined)"
  fi

  # 4. assemble the prompt from THIS repo's own review rules
  prompt_build "$repo_dir" "$slug" "$work/pr.json" "$work/diff.txt" \
               "$work/ticket.txt" "$work/prior.txt" "$work/prompt.txt" "" "" "$work/brief.json"

  if [ "$DRY_RUN" = true ]; then
    engine_dry_run "$work" "$slug" "$pr" "$head" "$base" "$provider" "$repo_dir"
    rm -rf "$work"; return 0
  fi

  # The verifier runs on claude: without it no pass can post, so stop before the reviewers spend.
  if ! provider_claude_probe | jq -e '.available and .authed' >/dev/null; then
    log "  #$pr: the verifier needs claude, installed and signed in, and it is not — stopping"
    gh_status "$slug" "$head" error "the verifier needs claude"
    engine_pass_write "the verifier needs the claude CLI" 0 "$head"
    rm -rf "$work"; return 1
  fi

  # 5. run both non-contributor reviewers concurrently, then merge their output.
  if ! reviewers_run "$work/review-plan.json" "$work/prompt.txt" "$repo_dir" "$work" \
     || ! reviewers_merge "$work/review-plan.json" "$work" "$work/norm.json" "$work/review-plan-final.json"; then
    local kind="reviewer_failure" errors
    errors="$(jq -rs '[.[] | select(.ok != true) | (.provider + ": " + (.error // "failed"))] | join("; ")' "$work"/meta-*.json 2>/dev/null)"
    log "  #$pr: independent review failed ${errors:+($errors)}"
    log "  #$pr: reviewers: $(reviewers_timings "$work")"
    # Keep the evidence. Without this a failure is unreproducible — you'd have
    # to pay for another review just to see what the model actually said.
    rm -rf "$SIFT_HOME/last-failure"
    cp -R "$work" "$SIFT_HOME/last-failure" 2>/dev/null \
      && log "  #$pr: raw output kept at $SIFT_HOME/last-failure"
    gh_status "$slug" "$head" error "review failed: $kind"
    engine_pass_write "the review itself failed${errors:+ ($errors)}" 0 "$head"
    rm -rf "$work"; return 1
  fi
  log "  #$pr: reviewers: $(reviewers_timings "$work")"

  # 6. drop findings that were already posted and still stand
  if [ -s "$prior_json" ] && [ "$(jq 'length' "$prior_json")" != "0" ]; then
    engine_drop_posted "$work/norm.json" "$prior_json"
  fi

  # 7. a second model checks each candidate against the code; failure posts nothing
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
  cost="$(jq '[.reviewers[].costUsd // 0] | add // 0' "$plan" 2>/dev/null)"

  diff_split_findings "$work/norm.json" "$work/addr.json" "$work/split.json"
  # Never APPROVE, never REQUEST_CHANGES: the review is only ever a comment.
  local event=COMMENT
  render_review_body "$work/norm.json" "$work/split.json" "$pr" "$head" "$base" \
                     "$provider" "$model" "$SIFT_LOGIN" "$work/files.json" "$event" "$plan" "$work/dropped.json" "$slug" > "$work/body.md"
  if ! post_build_review "$work/split.json" "$work/body.md" "$head" "$event" \
                         "$provider" "$model" "$pr" "$work/review.json"; then
    gh_status "$slug" "$head" error "review payload was incomplete"
    engine_pass_write "the review payload was incomplete" 0 "$head"
    return 1
  fi

  # Second liveness check. The model run above takes a minute or two, which is
  # long enough on this repo for the PR to merge underneath us.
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

  # the second comment: does this do what the ticket asked?
  local intent; intent="$(jq -c '.intent_note // empty' "$work/norm.json" 2>/dev/null)"
  if [ -n "$intent" ] && [ "$(printf '%s' "$intent" | jq -r '.verdict')" != "no_ticket" ]; then
    render_intent_body "$intent" "$pr" "$head" "$provider" "$model" "$SIFT_LOGIN" > "$work/intent.md"
    post_intent "$slug" "$pr" "$work/intent.md"
  fi

  # tell prior threads that their finding is fixed
  #
  # Only the ids a reviewer positively listed in fixed_prior: the prompt says not to
  # repeat a finding that still stands, so absence from this review means nothing.
  # And only when the code MOVED: a re-review of the SAME commit (every sweep pass
  # after the first) cannot have fixed anything.
  if [ -s "$prior_json" ] && [ "$(jq 'length' "$prior_json")" != "0" ] \
     && [ "$last_sha" != "$head" ]; then
    jq -c '.fixed_prior // []' "$work/norm.json" > "$work/fixedids.json"
    post_fixed_replies "$slug" "$pr" "$prior_json" "$work/fixedids.json" "$head"
  fi

  local counts inline_n
  counts="$(render_counts "$work/norm.json")"
  inline_n="$(jq '.inline | length' "$work/split.json")"
  gh_status "$slug" "$head" success "$counts · $model" "$review_url"

  # What a sweep converges on: the findings NEW in this review, after the ones
  # already posted on the PR were dropped above. The ids matter more than the
  # count — the sweep ends when a pass carries no id it has not already seen,
  # which is the only way a finding GitHub never anchored inline stops being
  # re-raised forever.
  engine_pass_write posted \
    "$(jq '.findings | length' "$work/norm.json" 2>/dev/null || echo 0)" "$head" \
    "$(jq -c '[.findings[] | select(.severity != "P2") | .id]' "$work/norm.json" 2>/dev/null || echo '[]')" \
    "$(jq -c '[.findings[] | {id, severity}]' "$work/norm.json" 2>/dev/null || echo '[]')" \
    "$(jq -c '[.findings[] | select(.severity == "P2") | .id]' "$work/norm.json" 2>/dev/null || echo '[]')"
  REVIEWS_THIS_RUN=$((REVIEWS_THIS_RUN + 1))
  log "  #$pr: posted — $counts ($inline_n inline)${cost:+, \$$cost}"
  return 0
}

engine_dry_run() {
  local work="$1" slug="$2" pr="$3" head="$4" base="$5" provider="$6"
  # The tree prompt_build read: the PR checkout. Not the shared base, which
  # stays on the default branch it was first cloned at.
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
  # Keep the workdir for inspection. Remove any previous copy first: `cp -R src
  # dst` nests src INSIDE dst when dst already exists, which silently leaves the
  # stale run in place.
  rm -rf "$SIFT_HOME/last-dry-run"
  cp -R "$work" "$SIFT_HOME/last-dry-run" 2>/dev/null && echo "copy kept at: $SIFT_HOME/last-dry-run"
}

# Bring the shared base up to date before an isolated checkout borrows from it.
# Nothing else ever fetched the base once scheduled sweeps were off: every
# isolated checkout fetched into its own throwaway clone, so the base froze
# (measured 2026-09-30: 16 days stale) and EVERY review re-downloaded the same
# ~64MB of 16 days of branches over HTTP/2, which broke mid-transfer ("curl 92
# ... CANCEL") often enough to fail many reviews a day. Fetching here lands the
# objects once, where every later checkout shares them, so the checkout's own
# fetch shrinks to the few commits pushed since.
#
# One fetch at a time: concurrent sweeps wait on the lock instead of racing the
# same download (two transfers in flight is what saturated the link before).
# A waiter fetches too once it holds the lock: the holder it waited on may have
# failed, and skipping then sent every waiter's checkout to GitHub at once. After
# a holder that succeeded, the repeat is only a ref listing.
# Best-effort: a failed refresh is logged and the checkout's fetch still runs,
# so a flaky network costs no more than it did without this.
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

# engine_base_init <slug> <base> — the first clone of a repo never reviewed here.
#
# Fanout runs several workers at once, and on a repo's first review they all
# found no base together: each deleted and cloned into the same directory, and a
# failing one deleted a clone another had just finished. One worker clones under
# a per-base lock; the rest wait, then find the base already there. The clone
# lands in a temp directory and is renamed into place only when complete, so a
# `.git` at <base> always means a whole repository — even after a crash.
engine_base_init() {
  local slug="$1" base="$2" lock tmp cerr tries=0
  lock="$STATE_LOCKS_DIR/base-init-$(sift_hash "$base")"
  mkdir -p "$STATE_LOCKS_DIR" "$(dirname "$base")" 2>/dev/null
  while ! lock_acquire "$lock" 60; do
    tries=$((tries + 1))
    [ "$tries" -ge 1800 ] && { log "  base clone: lock still held after 30m, giving up"; return 1; }
    sleep 1
  done
  # A clone killed mid-way (INT, TERM, SIGKILL, power loss) leaves its temp dir
  # beside the base, and nothing else reaps it. Holding the lock means no live
  # init is using one. '+' is a character sift_repo_dir strips, so this glob
  # cannot match another repository's base (a repo named "x.cloning-5" could).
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
  # Anything at <base> without a .git is a leftover from before this lock existed.
  rm -rf "$base"
  mv "$tmp" "$base" || { rm -rf "$tmp"; lock_release "$lock"; return 1; }
  lock_release "$lock"
  return 0
}

# engine_checkout <slug> <pr> <dir> — a fresh copy of the PR in <dir>.
#
# Never a worktree under ~/Documents (macOS TCC blocks launchd from reading
# there). Always a NEW directory: whatever is at <dir> is removed first, so no
# review ever starts from another review's tree.
#
# The copy borrows objects from the base on DISK (`clone --shared`), then points
# origin back at GitHub. Not `--reference <base> <url>`: that still negotiates the
# whole repository with the server, and when that transfer broke mid-way ("curl
# 18 Transferred a partial file") the old fallback answered a failed transfer by
# starting a BIGGER one, a full 737MB clone. With several sweeps running that
# saturated the link, which caused more partial transfers: `git ls-remote`
# measured 40s with two clones in flight against 4.5s with one. A local clone
# moves no bytes over the network; engine_base_refresh keeps the base current, so
# the fetch below pulls only what was pushed in the last few seconds.
engine_checkout() {
  local slug="$1" pr="$2" dir="$3" base cerr
  base="$(sift_repo_dir "$slug")"
  cerr="${RUNTMP:-/tmp}/.clone-err-$$"
  if [ ! -d "$base/.git" ]; then
    engine_base_init "$slug" "$base" || return 1
  fi
  # Borrowed objects live in the base repo, so a gc there could prune one out
  # from under a live copy.
  git -C "$base" config gc.auto 0 >/dev/null 2>&1 || true
  engine_base_refresh "$base"

  log "  fresh copy for $slug#$pr"
  rm -rf "$dir"
  # No network fallback on purpose. A base that exists but cannot be cloned from
  # is a real fault (corrupt repo, full disk, permission), and answering it with
  # a 737MB download is exactly what turned one broken transfer into an hour of
  # saturated link. Fail, say why, and let the next run retry a cheap local clone.
  if ! git clone --quiet --shared --no-checkout "$base" "$dir" 2>"$cerr"; then
    log "  copy from the local base failed: $(head -c 200 "$cerr" 2>/dev/null)"
    log "  (base: $base — check it with: git -C \"$base\" fsck)"
    rm -rf "$dir"; rm -f "$cerr"; return 1
  fi
  rm -f "$cerr"
  git -C "$dir" remote set-url origin "https://github.com/$slug.git" 2>/dev/null
  # Both of these used to fail mutely, and the caller then reported the generic
  # "could not check out the PR" — with the reason nowhere in the log.
  local ferr="${RUNTMP:-/tmp}/.fetch-err-$$"
  if ! git -C "$dir" fetch --quiet origin 2>"$ferr"; then
    log "  fetch failed in $dir: $(head -c 200 "$ferr" 2>/dev/null)"
    rm -f "$ferr"; return 1
  fi
  # refs/pull/N/head outlives the branch (deleted on merge) and covers fork PRs;
  # `gh pr checkout` goes by branch name and failed on exactly those.
  if ! { git -C "$dir" fetch --quiet origin "pull/$pr/head" 2>"$ferr" \
         && git -C "$dir" checkout --quiet --detach FETCH_HEAD 2>"$ferr"; }; then
    log "  checkout of pull/$pr/head failed: $(head -c 200 "$ferr" 2>/dev/null)"
    rm -f "$ferr"; return 1
  fi
  rm -f "$ferr"
  return 0
}
