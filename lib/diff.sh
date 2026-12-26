#!/usr/bin/env bash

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
      echo '[]' > "$out"; rm -f "$raw" "$err"; return 1
    fi
    SIFT_FETCH_ERR="$(head -c 200 "$err" 2>/dev/null)"
    i=$((i + 1)); [ "$i" -lt 3 ] && sleep 2
  done
  echo '[]' > "$out"; rm -f "$raw" "$err"
  return 2
}

diff_addressable() { jq -f "$SHARE_DIR/jq/addressable.jq" "$1" > "$2"; }

diff_annotated() {
  local files="$1" out="$2" max="${3:-400000}"
  jq -r -f "$SHARE_DIR/jq/annotate.jq" "$files" 2>/dev/null | head_bytes_utf8 "$max" > "$out"

  if [ "$(wc -c < "$out" 2>/dev/null || echo 0)" -ge "$((max - 3))" ]; then
    printf '\n\n[diff truncated at %s bytes — review what is shown above]\n' "$max" >> "$out"
  fi

  local nopatch
  nopatch="$(jq -r '.[] | select(.patch == null) | "  \(.filename) (\(.status))"' "$files" 2>/dev/null)"
  if [ -n "$nopatch" ]; then
    { printf '\n\nChanged files with no inline diff available (reference these by path only):\n'
      printf '%s\n' "$nopatch"; } >> "$out"
  fi
}

diff_split_findings() {
  jq --slurpfile ok "$2" -f "$SHARE_DIR/jq/split-findings.jq" "$1" > "$3"
}

diff_growth() {
  jq --arg first "${2:-}" -f "$SHARE_DIR/jq/growth.jq" "$1/files.json" > "$1/growth.json" || return 1
  cfg_lens_on reuse && jq -e '.grew' "$1/growth.json" >/dev/null || return 0
  sed "s/{{first}}/$(jq .first "$1/growth.json")/; s/{{now}}/$(jq .now "$1/growth.json")/" "$SHARE_DIR/prompt/growth.md" > "$1/growth.md"
}
