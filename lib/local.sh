#!/usr/bin/env bash
# local.sh — `sift local`: one review pass over the current branch's unpushed work, before any PR
# exists. The pipeline is engine_review_pr's, fed from git instead of GitHub; nothing is posted.

# local_snapshot <root> <dest> <parent> — prints the commit of <root>'s working tree (tracked and untracked,
# not ignored) on top of <parent>, checked out in <dest>; the caller's files and index stay untouched.
local_snapshot() {
  local root="$1" dest="$2" idx="$ACTIVE_WORK/index" tree commit g=(git -c core.hooksPath=/dev/null -C "$1")
  # Seeded from the caller's index so a file added with `git add -f` stays in; assume-unchanged and,
  # for a file on disk, skip-worktree are cleared there (not in the caller's) or `add -A` skips edits.
  (cd "$root" && cp "$(git rev-parse --git-path index)" "$idx") \
    && (set -o pipefail; export GIT_INDEX_FILE="$idx"
        for f in assume-unchanged skip-worktree; do
          "${g[@]}" ls-files -v -z | while IFS= read -r -d '' l; do p="${l#? }"
            case "$f:$l" in assume-unchanged:[a-z]" "*) ;; skip-worktree:[Ss]" "*) [ -e "$root/$p" ] || [ -L "$root/$p" ] || continue ;; *) continue ;; esac
            printf '%s\0' "$p"; done | "${g[@]}" update-index --no-"$f" -z --stdin || exit 1
        done) \
    && GIT_INDEX_FILE="$idx" "${g[@]}" add -A \
    && tree="$(GIT_INDEX_FILE="$idx" "${g[@]}" write-tree)" \
    && commit="$("${g[@]}" -c user.name=sift -c user.email=sift@localhost commit-tree "$tree" -p "$3" -m "sift local snapshot")" \
    && reviewer_checkout "$root" "$dest" "$commit" || return 1
  printf '%s' "$commit"
}

# local_files <root> <from> <to> <out.json> — the changed files in the shape GitHub's
# /pulls/{n}/files gives (filename, status, additions, deletions, patch), which diff.sh reads.
local_files() {
  local root="$1" st p raw="$4.raw" patch="$4.patch" gd=(git --literal-pathspecs -C "$1" diff --no-ext-diff --no-color --no-textconv --no-renames --ignore-submodules=none --submodule=short)
  # Files, not arguments or process substitution: a patch past 128 KiB does not fit in an argv
  # on Linux, and a failing git diff must not read as "nothing changed".
  "${gd[@]}" -z --name-status "$2" "$3" > "$4.list" || return 1
  : > "$4.lines"
  while IFS= read -r -d '' st && IFS= read -r -d '' p; do
    "${gd[@]}" --diff-filter="$st" "$2" "$3" -- "$p" > "$raw" || return 1
    # Hunks only: a type change (file to symlink) is two patches, and the second one's headers are not lines.
    awk '/^diff --git /{h=1; next} /^@@/{h=0} !h' "$raw" > "$patch"
    jq -nc --arg f "$p" --arg s "$st" --rawfile raw "$patch" '
      ($raw | sub("\n+$"; "")) as $patch | ($patch | split("\n")) as $l
      | {filename: $f, status: ({A: "added", D: "removed"}[$s] // "modified"),
         additions: ([$l[] | select(startswith("+"))] | length), deletions: ([$l[] | select(startswith("-"))] | length),
         patch: (if $patch == "" then null else $patch end)}' >> "$4.lines" || return 1
  done < "$4.list"
  jq -s '.' "$4.lines" > "$4" && rm -f "$4.lines" "$4.list" "$raw" "$patch"
}

# local_report <norm.json> <plan.json> <dropped.json> <title> — the findings as markdown with no
# HTML, so the terminal and the saved file read the same.
local_report() {
  local norm="$1" plan="$2" dropped="$3" blockers
  blockers="$(jq '[.findings[] | select(.severity == "P0")] | length' "$norm")"
  printf '# %s\n\n' "$4"
  printf 'Reviewers: %s\n\n' "$(jq -r '[.reviewers[] | select(.ok) | .label + " `" + (.model // .provider) + "`"] | join(" · ")' "$plan")"
  # The same disclosure the PR review carries (render.sh), in plain text.
  jq -r 'if (.note // "") != "" then "**Note:** \(.note)\n" else empty end' "$plan"
  if [ "$blockers" -gt 0 ]; then printf 'Sift blocks the merge. %s\n\n' "$(render_counts "$norm")"
  elif [ "$(jq '.findings | length' "$norm")" -gt 0 ]; then printf '%s\n\n' "$(render_counts "$norm")"
  elif [ "$(jq '.alone' "$plan")" = true ]; then printf 'Not finished.\n\n'
  else printf 'Clean: nothing found.\n\n'; fi
  render_graph_line "$(dirname "$norm")/graph.md"
  jq -r --argjson ktags "$(sift_kind_tags)" '.findings | sort_by(.severity)[] | ($ktags[.kind // "bug"] // "") as $tag |
    "## \(.severity)\(if $tag == "" then "" else " · " + $tag end) · `\(.path // "repo")\(if .line then ":\(if .start_line and .start_line != .line then "\(.start_line)-" else "" end)\(.line)" else "" end)`\(if .side == "LEFT" then " (old file)" else "" end)\n\n**\(.title)**\n\n\(.body)\n"
    + (if (.suggestion // "") != "" then "\nSuggested change:\n\n```\n\(.suggestion)\n```\n" else "" end)
    + (if (.reviewers // []) != [] then "\nReported by \(.reviewers | map("`" + .provider + "/" + .model + "`") | join(" + "))\n" else "" end)' "$norm" || return 1
  if cfg_lens_on lint-rule && jq -e '.lint_note' "$norm" >/dev/null; then render_lint_note "$norm"; echo; fi
  if [ -s "$dropped" ] && [ "$(jq 'length' "$dropped")" -gt 0 ]; then
    printf 'The verifier dropped %s candidate(s).\n' "$(jq 'length' "$dropped")"
  fi
}

# local_review <root> <base> <work> — steps 1-7 of engine_review_pr. 0 with <work>/report.md,
# 1 when the review itself failed, 2 when there is nothing to review.
local_review() {
  local root="$1" base="$2" work="$3" mb snap commit slug branch dirty head gitdir
  head="$(git -C "$root" rev-parse HEAD)" && branch="$(git -C "$root" rev-parse --abbrev-ref HEAD)" || return 1
  mb="$(git -C "$root" merge-base "$base" "$head")" || { log "no merge base between $base and HEAD"; return 1; }
  snap="$RUNTMP/checkout-local-$$"; ACTIVE_CHECKOUT="$snap"
  commit="$(local_snapshot "$root" "$snap" "$head")" || { log "could not snapshot the working tree"; return 1; }
  dirty="$(git -C "$root" submodule foreach --quiet --recursive 's="$(git --no-optional-locks status --porcelain)" || exit 1; test -z "$s" || echo "$displaypath"' | paste -sd, -)" \
    || { log "could not read the submodules' state"; return 1; }
  [ -z "$dirty" ] || log "not reviewed: uncommitted changes inside submodule(s) $dirty; run sift local inside each"
  local_files "$root" "$mb" "$commit" "$work/files.json" || { log "could not read the changed files"; return 1; }
  [ "$(jq 'length' "$work/files.json")" -gt 0 ] || return 2
  diff_annotated "$work/files.json" "$work/diff.txt" "$(cfg_get '.maxDiffBytes' 400000)"

  if [ "$(cfg_get '.graph.enabled' false)" = true ]; then
    gitdir="$(git -C "$root" rev-parse --path-format=absolute --git-common-dir)" || return 1
    graph_build "local/$(sift_hash "$gitdir")" local "$snap" "$work/files.json" "$work/graph.md" \
      || { log "the code graph failed: $GRAPH_ERR"; return 1; }
  fi

  slug="local/$(basename "$root")"
  brief_ensure "$slug" local "$base" "$snap" "$work" "$work/brief.json" "$root" "$mb" \
    || { log "the project brief failed: $BRIEF_ERR"; return 1; }
  { printf '%s\n' "$branch"; git -C "$root" log --format=%B "$mb..$head"; } > "$work/agent-evidence.txt" || return 1
  jq -n --arg t "unpushed work on $branch" --arg b "$base" --rawfile log "$work/agent-evidence.txt" '{number:"local",title:$t,body:$log,base:$b,author:""}' > "$work/pr.json"
  : > "$work/ticket.txt"; : > "$work/prior.txt"; echo '[]' > "$work/prior.json"
  reviewers_plan "$work/agent-evidence.txt" "$work/review-plan.json"
  prompt_build "$snap" "$slug" "$work/pr.json" "$work/diff.txt" "$work/ticket.txt" "$work/prior.txt" "$work/prompt.txt" "" "" "$work/brief.json"

  provider_claude_probe | jq -e '.available and .authed' >/dev/null \
    || { log "the verifier needs claude, installed and signed in, and it is not"; return 1; }
  if ! reviewers_run "$work/review-plan.json" "$work/prompt.txt" "$snap" "$work" \
     || ! reviewers_merge "$work/review-plan.json" "$work" "$work/norm.json" "$work/review-plan-final.json"; then
    log "review failed: $(jq -rs '[.[] | select(.ok != true) | (.provider + ": " + (.error // "failed"))] | join("; ")' "$work"/meta-*.json)"
    return 1
  fi
  log "reviewers: $(reviewers_timings "$work")"
  verify_run "$work" "$slug" local "$snap" || { log "verifier failed: $VERIFY_ERR"; return 1; }
  local_report "$work/norm.json" "$work/review-plan-final.json" "$work/dropped.json" \
    "Sift local: $branch against $base, $(jq 'length' "$work/files.json") file(s)" \
    | tr -d '\000-\010\013-\037\177' > "$work/report.md" || return 1
  log "  badges     $(render_what "$work/norm.json" names)"
  local_page "$work" "$commit" "$base" | tr -d '\000-\010\013-\037\177' > "$work/page.md" || { log "could not draw the review's page"; return 1; }
}

local_page() {
  local work="$1" head="$2" base="$3" f
  jq '.findings | {inline: map(select(.severity != "P2")), minor: map(select(.severity == "P2")), demoted: []}' "$work/norm.json" > "$work/split.json" || return 1
  render_review_body "$work/norm.json" "$work/split.json" 0 "$head" "$base" local local "" "$work/files.json" COMMENT \
    "$work/review-plan-final.json" "$work/dropped.json" "" || return 1
  jq -c '(.inline // []) | sort_by([.severity, .path, .line])[]' "$work/split.json" | while IFS= read -r f; do
    printf '\n---\n\n`%s`\n\n' "$(jq -r '(.path // "repo") + (if .line then ":" + (if .start_line and .start_line != .line then "\(.start_line)-" else "" end) + "\(.line)" else "" end) + (if .side == "LEFT" then " (old file)" else "" end)' <<<"$f")"
    render_inline_body "$f" local local 0 "$head"; echo
  done
}

cmd_local() {
  local base="" root work rc
  while [ $# -gt 0 ]; do
    case "$1" in
      --base) [ -n "${2:-}" ] || { echo "sift local: --base needs a ref" >&2; return 2; }; base="$2"; shift 2 ;;
      *) echo "sift local: unknown option $1" >&2; return 2 ;;
    esac
  done
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE   # a caller's hook or alias may export them; the snapshot must not act on that repo
  root="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "sift local: not inside a git repository" >&2; return 2; }
  [ -n "$base" ] || base="$(git -C "$root" symbolic-ref --short -q refs/remotes/origin/HEAD)" \
    || { echo "sift local: cannot resolve the remote's default branch (origin/HEAD); pass --base <ref>" >&2; return 2; }

  cfg_ensure; cfg_backfill_defaults; sift_ensure_dirs; sift_tmp_gc
  trap 'engine_checkout_release' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  providers_load
  work="$RUNTMP/local-$$"; rm -rf "$work"; mkdir -p "$work/raw"; ACTIVE_WORK="$work"

  # The engine logs to stdout; here stdout is the report.
  local_review "$root" "$base" "$work" >&2; rc=$?
  case "$rc" in
    0) # The work dir goes with the run, so the report is kept beside last-dry-run.
       cp "$work/report.md" "$SIFT_HOME/last-local.md" && cp "$work/page.md" "$SIFT_HOME/last-local-page.md" || return 1
       cat "$work/report.md"; echo "saved: $SIFT_HOME/last-local.md and $SIFT_HOME/last-local-page.md"
       [ "$(jq '.alone' "$work/review-plan-final.json")" = true ] && rc=1 ;;
    2) echo "nothing to review: no changes against $base" ;;
  esac
  [ "$rc" = 2 ] && rc=0
  return "$rc"
}
