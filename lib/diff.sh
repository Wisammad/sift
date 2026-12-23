#!/usr/bin/env bash
# diff.sh — build (a) a line-numbered diff for the model and (b) the set of
# positions GitHub will actually accept a comment on.
#
# Why (b) matters: POST /pulls/{n}/reviews with comments[] is ALL-OR-NOTHING.
# One comment on a line that isn't in the diff 422s the entire review and every
# other finding is lost. So we validate before posting, never after.
#
# The jq programs live in share/jq/*.jq and are run with `jq -f`: keeping them
# out of shell quoting removes a whole class of escaping bugs and lets them be
# tested standalone.

# diff_fetch_files <slug> <pr> <out.json>
# GitHub's files payload is the source of truth for what is addressable — the
# local checkout can legitimately differ from what GitHub thinks the diff is.
# diff_fetch_files <slug> <pr> <out>
#   0 — files written
#   1 — GitHub answered, and the PR really has no changed files
#   2 — could not ask; GitHub_FETCH_ERR carries why
#
# These used to be one branch: the gh error went to /dev/null and any empty
# result became "GitHub returned no changed files", which ABORTS the sweep. An
# open PR with genuinely zero changed files barely happens; a blipping API call
# happens all the time, and #1970 was stopped at pass 2 of 5 by one while the PR
# had a changed file the API served on the next request.
diff_fetch_files() {
  local slug="$1" pr="$2" out="$3" raw="$3.raw" err="$3.err" i=0
  SIFT_FETCH_ERR=""
  while [ "$i" -lt 3 ]; do
    if gh api --paginate "repos/$slug/pulls/$pr/files?per_page=100" \
         --jq '.[] | {filename, status, additions, deletions, patch}' > "$raw" 2>"$err"; then
      jq -s '.' < "$raw" > "$out" 2>/dev/null || echo '[]' > "$out"
      if jq -e 'type == "array" and length > 0' "$out" >/dev/null 2>&1; then
        rm -f "$raw" "$err"; return 0
      fi
      # gh succeeded and reported nothing: that is an answer, not a blip.
      echo '[]' > "$out"; rm -f "$raw" "$err"; return 1
    fi
    SIFT_FETCH_ERR="$(head -c 200 "$err" 2>/dev/null)"
    i=$((i + 1)); [ "$i" -lt 3 ] && sleep 2
  done
  echo '[]' > "$out"; rm -f "$raw" "$err"
  return 2
}

diff_addressable() { jq -f "$SHARE_DIR/jq/addressable.jq" "$1" > "$2"; }

# diff_annotated <files.json> <out.diff> [max_bytes]
diff_annotated() {
  local files="$1" out="$2" max="${3:-400000}"
  jq -r -f "$SHARE_DIR/jq/annotate.jq" "$files" 2>/dev/null | head_bytes_utf8 "$max" > "$out"

  # -3 rather than -eq $max: a character dropped at the cut costs up to 3 bytes,
  # and losing the "truncated" notice would leave the model reviewing a cut diff
  # believing it saw all of it.
  if [ "$(wc -c < "$out" 2>/dev/null || echo 0)" -ge "$((max - 3))" ]; then
    printf '\n\n[diff truncated at %s bytes — review what is shown above]\n' "$max" >> "$out"
  fi

  # Files with no patch (binary, or too large for GitHub to diff) still matter —
  # the model should know they changed even though it can't comment on lines.
  local nopatch
  nopatch="$(jq -r '.[] | select(.patch == null) | "  \(.filename) (\(.status))"' "$files" 2>/dev/null)"
  if [ -n "$nopatch" ]; then
    { printf '\n\nChanged files with no inline diff available (reference these by path only):\n'
      printf '%s\n' "$nopatch"; } >> "$out"
  fi
}

# diff_split_findings <normalized.json> <addressable.json> <out.json>
diff_split_findings() {
  jq --slurpfile ok "$2" -f "$SHARE_DIR/jq/split-findings.jq" "$1" > "$3"
}

# diff_growth <work> [code lines at the PR's first review] — growth.json {first, now}: code lines
# added, without tests, docs, lock, data and generated files; growth.md, for the prompt, when they grew a lot.
diff_growth() {
  jq --arg first "${2:-}" -f "$SHARE_DIR/jq/growth.jq" "$1/files.json" > "$1/growth.json" || return 1
  cfg_lens_on reuse && jq -e '.grew' "$1/growth.json" >/dev/null || return 0
  sed "s/{{first}}/$(jq .first "$1/growth.json")/; s/{{now}}/$(jq .now "$1/growth.json")/" "$SHARE_DIR/prompt/growth.md" > "$1/growth.md"
}
