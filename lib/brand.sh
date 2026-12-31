#!/usr/bin/env bash

SIFT_NAME="Sift"
SIFT_SHORT="Sift"
SIFT_SLUG="sift"
SIFT_VERSION="0.6.0"
SIFT_TAGLINE="sifts every PR until nothing new turns up"
SIFT_EMOJI="🐰"
SIFT_REPO_URL="https://github.com/Wisammad/sift"
SIFT_REPO_SLUG="${SIFT_REPO_URL#https://github.com/}"
SIFT_ICON_IMG="<img src=\"https://raw.githubusercontent.com/$SIFT_REPO_SLUG/main/share/ui/bunny.svg\" width=\"32\" height=\"32\" align=\"absmiddle\" alt=\"$SIFT_SHORT\">"
SIFT_WORDMARK_IMG="<img src=\"https://raw.githubusercontent.com/$SIFT_REPO_SLUG/main/share/ui/wordmark.svg\" width=\"58\" height=\"32\" align=\"absmiddle\" alt=\"$SIFT_SHORT\">"

SIFT_MARKER_NS="$SIFT_SLUG"
SIFT_MARKER_NS_LEGACY="goblin|bob"

SIFT_OPENCODE_DEFAULT_MODEL="opencode/deepseek-v4.1-flash-free"

SIFT_AGY_DEFAULT_MODEL="gemini-4-neon-medium"

SIFT_VERIFIER_DEFAULT_MODEL="claude-opus-5-6"

SIFT_SEVERITIES="P0 P1 P2"

sift_img() {
  local h="${SIFT_IMG_H:-20}" w align=top
  w="$(sed -n '1s/^<svg[^>]* width="\([0-9]*\)" height="\([0-9]*\)".*/\1 \2/p' "$SHARE_DIR/ui/$1.svg")"
  [ "$h" -gt 20 ] && align=absmiddle
  printf '<img src="https://raw.githubusercontent.com/%s/main/share/ui/%s.svg" alt="%s" title="%s" width="%s" height="%s" align="%s">' \
    "$SIFT_REPO_SLUG" "$1" "$2" "$3" "$(( ${w% *} * h / ${w#* } ))" "$h" "$align"
}

sift_priority_img() { sift_img "badges/$(sift_priority_badge "$1")" "$1" "$(sift_hover "$1")"; }

sift_hover() {
  case "$1" in
    P0) echo "Blocks the merge: it hurts someone the day it ships, or is harder to undo once merged" ;;
    P1) echo "Should fix, but safe to fix after" ;;
    P2) echo "Minor: worth a look" ;;
    rule) echo "Breaks a rule this repo wrote down" ;;
    question) echo "Needs an answer from the author" ;;
    security) echo "Security: someone could get in, see or change what they should not" ;;
    cost) echo "Money: a wrong or missing cost, unapproved spending, or wasted compute, calls or logs" ;;
    yap) echo "Too much yap: a comment the code does not need" ;;
    test) echo "A test that proves nothing, or whose result can change between runs" ;;
    stale-doc) echo "A doc this PR makes wrong" ;;
    reuse) echo "Less code: it repeats what exists, or nobody needs it" ;;
    idea-aligned) echo "Fits what this project is for" ;;
    idea-drifting) echo "Drifts from what this project is for" ;;
    idea-against) echo "Goes against what this project is for" ;;
    lint-rule) echo "A lint rule could catch this every time. An engineer decides" ;;
    graph) echo "Code graph: showed the reviewers where the changed code is used elsewhere" ;;
    fulfils) echo "Clean" ;; incomplete) echo "Has findings to look at" ;; diverges) echo "Blocks the merge" ;;
  esac
}

sift_reviewer_img() {
  local logo="$1" name
  [ "$logo" = agy ] && logo=gemini
  case "$(lc "$2")" in *grok*) logo=grok ;; *deepseek*) logo=deepseek ;; *gemini*) logo=gemini ;; *claude*) logo=claude ;; *codex*) logo=codex ;; esac
  case "$logo" in
    claude) name=Claude ;; codex) name=Codex ;; gemini) name=Gemini ;; grok) name=Grok ;;
    deepseek) name=DeepSeek ;; cursor) name=Cursor ;; opencode) name=OpenCode ;;
  esac
  SIFT_IMG_H=28 sift_img "reviewers/$logo" "$name" "$name · $(jq -rn --arg m "$2" '$m | @html')"
}

sift_priority_badge() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }

sift_kind_img() { sift_img "badges/$(sift_kind_badge "$1")" "$1" "$(sift_hover "$(sift_kind_badge "$1")")"; }

sift_kind_badge() {
  case "$1" in cant-fail|flaky) echo test ;; idea) echo idea-against ;; *) echo "$1" ;; esac
}

sift_kind_tag() {
  case "$1" in
    security) echo "security" ;; rule) echo "rules forbid" ;; question) echo "question" ;; cost) echo "cost" ;; yap) echo "too much yap" ;;
    cant-fail) echo "test can't fail" ;; flaky) echo "flaky test" ;; stale-doc) echo "stale doc" ;;
    idea) echo "against the core idea" ;; reuse) echo "less code" ;;
  esac
}

SIFT_KINDS="security cost rule question yap cant-fail flaky stale-doc idea reuse"

sift_kind_imgs() {
  local k
  for k in $SIFT_KINDS; do
    case "${1:-}" in
      names)  jq -nc --arg k "$k" --arg i "$(sift_kind_badge "$k")" '{($k): $i}' ;;
      badges) jq -nc --arg b "$(sift_kind_badge "$k")" --arg i "$(sift_kind_img "$(sift_kind_badge "$k")")" '{($b): $i}' ;;
      *)      jq -nc --arg k "$k" --arg i "$(sift_kind_img "$k")" '{($k): $i}' ;;
    esac
  done | jq -sc add
}

sift_kind_tags() {
  local k
  for k in $SIFT_KINDS; do
    jq -nc --arg k "$k" --arg t "$(sift_kind_tag "$k")" '{($k): $t}'
  done | jq -sc add
}

sift_verdict_img() { sift_img "verdicts/$1" "$1" "$(sift_hover "$1")"; }

sift_verdict_line() {
  local blockers="${1:-0}" total="${2:-0}" event="${3:-COMMENT}" SIFT_IMG_H=32
  if [ "$event" = "APPROVE" ]; then
    printf '%s Sift approves.' "$(sift_verdict_img fulfils)"
  elif [ "${blockers:-0}" -gt 0 ] 2>/dev/null; then
    printf '%s Sift blocks the merge.' "$(sift_verdict_img diverges)"
  elif [ "${total:-0}" -gt 0 ] 2>/dev/null; then
    printf '%s %s' "$(sift_verdict_img incomplete)" "${4:-}"
  elif [ "${5:-}" = true ]; then
    printf '%s Not finished.' "$(sift_verdict_img incomplete)"
  else
    printf '%s Clean: nothing found.' "$(sift_verdict_img fulfils)"
  fi
}
