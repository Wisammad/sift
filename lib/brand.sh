#!/usr/bin/env bash
# brand.sh — the one place the product's identity lives.
#
# Everything derives from these, so a rename is a one-file change: the CLI name,
# the state directory, the hidden comment markers and every string Sift says.

SIFT_NAME="Sift"                  # how it introduces itself
SIFT_SHORT="Sift"                 # when "The" reads badly mid-sentence
SIFT_SLUG="sift"               # cli name, state dir, ref namespace, label
SIFT_VERSION="0.6.0"
SIFT_TAGLINE="sifts every PR until nothing new turns up"
SIFT_EMOJI="🐰"   # terminal output only
SIFT_REPO_URL="https://github.com/Wisammad/sift"
# Derived, never written twice.
SIFT_REPO_SLUG="${SIFT_REPO_URL#https://github.com/}"
# The pixel bunny and the SIFT block at the top of every posted review, served from this
# public repo like the priority badges.
SIFT_ICON_IMG="<img src=\"https://raw.githubusercontent.com/$SIFT_REPO_SLUG/main/share/ui/bunny.svg\" width=\"32\" height=\"32\" align=\"absmiddle\" alt=\"$SIFT_SHORT\">"
SIFT_WORDMARK_IMG="<img src=\"https://raw.githubusercontent.com/$SIFT_REPO_SLUG/main/share/ui/wordmark.svg\" width=\"58\" height=\"32\" align=\"absmiddle\" alt=\"$SIFT_SHORT\">"

# Hidden HTML marker prefix. Every artifact Sift posts carries one of:
#   <!-- sift:review  {...} -->   the grouped review body
#   <!-- sift:finding {...} -->   an inline comment
# Markers are the ONLY reliable machine identity: it runs under a human's user
# token, so GitHub reports user.type "User" — there is no [bot] suffix to match.
SIFT_MARKER_NS="$SIFT_SLUG"
# Reviews posted before the rename still carry an old prefix (goblin, and bob
# before that). Keep matching them or Sift would forget what it had already
# reviewed and post duplicates. A regex alternation: it is spliced into patterns.
SIFT_MARKER_NS_LEGACY="goblin|bob"

# The model the OpenCode adapter reviews with when none is configured. Free, and per
# opencode.ai/docs/zen its provider keeps no data and does not train on it. A paid
# Zen model (e.g. opencode/deepseek-v4.1-flash) needs credits on the account.
SIFT_OPENCODE_DEFAULT_MODEL="opencode/deepseek-v4.1-flash-free"

SIFT_AGY_DEFAULT_MODEL="gemini-4-neon-high"

# The model that checks every candidate finding when verifier.model is not set.
SIFT_VERIFIER_DEFAULT_MODEL="claude-opus-5-6"

# Priority vocabulary: P0 = must fix before merge, P1 = should fix, P2 = consider (never an
# inline comment). The order here IS the display/sort order.
SIFT_SEVERITIES="P0 P1 P2"

# sift_img <file under share/ui, no .svg> <alt> <hover text> — an image served from this public repo.
# SIFT_IMG_H: its height, 20 beside text. GitHub ignores a height alone, so the width is always set.
sift_img() {
  local h="${SIFT_IMG_H:-20}" w align=top
  w="$(sed -n '1s/^<svg[^>]* width="\([0-9]*\)" height="\([0-9]*\)".*/\1 \2/p' "$SHARE_DIR/ui/$1.svg")"
  [ "$h" -gt 20 ] && align=absmiddle
  printf '<img src="https://raw.githubusercontent.com/%s/main/share/ui/%s.svg" alt="%s" title="%s" width="%s" height="%s" align="%s">' \
    "$SIFT_REPO_SLUG" "$1" "$2" "$3" "$(( ${w% *} * h / ${w#* } ))" "$h" "$align"
}

# sift_priority_img <P0|P1|P2>
sift_priority_img() { sift_img "badges/$(sift_priority_badge "$1")" "$1" "$(sift_hover "$1")"; }

# sift_hover <badge> — what a badge means, shown when the mouse is over it.
sift_hover() {
  case "$1" in
    P0) echo "Blocks the merge: it hurts someone the day it ships, or is harder to undo once merged" ;;
    P1) echo "Should fix, but safe to fix after" ;;
    P2) echo "Minor: worth a look" ;;
    rule) echo "Breaks a rule this repo wrote down" ;;
    question) echo "Needs an answer from the author" ;;
    yap) echo "Too much yap: a comment the code does not need" ;;
    test) echo "A test that proves nothing, or whose result can change between runs" ;;
    stale-doc) echo "A doc this PR makes wrong" ;;
    reuse) echo "Less code: it repeats what exists, or nobody needs it" ;;
    idea-aligned) echo "Fits what this project is for" ;;
    idea-drifting) echo "Drifts from what this project is for" ;;
    idea-against) echo "Goes against what this project is for" ;;
    graph) echo "Code graph: showed the reviewers where the changed code is used elsewhere" ;;
    lint-rule) echo "A lint rule could catch this every time. An engineer decides" ;;
    fulfils) echo "Clean" ;; incomplete) echo "Has findings to look at" ;; diverges) echo "Blocks the merge" ;;
  esac
}

# sift_reviewer_img <provider> <model> — the logo of the model that answered, not of the tool that ran it.
sift_reviewer_img() {
  local logo="$1" name
  case "$2" in *grok*) logo=grok ;; *deepseek*) logo=deepseek ;; *gemini*|agy) logo=gemini ;; *claude*) logo=claude ;; esac
  case "$logo" in
    claude) name=Claude ;; codex) name=Codex ;; gemini) name=Gemini ;; grok) name=Grok ;;
    deepseek) name=DeepSeek ;; cursor) name=Cursor ;; opencode) name=OpenCode ;; *) name="$logo" ;;
  esac
  SIFT_IMG_H=28 sift_img "reviewers/$logo" "$name" "$name · $2"
}

# sift_priority_badge <P0|P1|P2> — the badge file's name in share/ui/badges, without .svg.
sift_priority_badge() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }

sift_kind_img() { sift_img "badges/$(sift_kind_badge "$1")" "$1" "$(sift_hover "$(sift_kind_badge "$1")")"; }

# sift_kind_badge <kind> — the badge file's name in share/ui/badges, without .svg.
sift_kind_badge() {
  case "$1" in cant-fail|flaky) echo test ;; idea) echo idea-against ;; *) echo "$1" ;; esac
}

# sift_kind_tag <kind> — the words after a finding's title; a bug has none.
sift_kind_tag() {
  case "$1" in
    rule) echo "rules forbid" ;; question) echo "question" ;; yap) echo "too much yap" ;;
    cant-fail) echo "test can't fail" ;; flaky) echo "flaky test" ;; stale-doc) echo "stale doc" ;;
    idea) echo "against the core idea" ;; reuse) echo "reuse what exists" ;;
  esac
}

SIFT_KINDS="rule question yap cant-fail flaky stale-doc idea reuse"

# sift_kind_imgs [names|badges] — the badge of every kind that has one, as {kind: img}, for jq to
# look up; `names`: the badge file's name; `badges`: {badge name: img}, the alt naming the badge.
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

# sift_kind_tags — the words of every kind that has them, as {kind: words}, for jq to look up.
sift_kind_tags() {
  local k
  for k in $SIFT_KINDS; do
    jq -nc --arg k "$k" --arg t "$(sift_kind_tag "$k")" '{($k): $t}'
  done | jq -sc add
}

# sift_verdict_img <fulfils|incomplete|diverges|unknown> — the intent verdict's badge, in the
# same pixel style.
sift_verdict_img() { sift_img "verdicts/$1" "$1" "$(sift_hover "$1")"; }

# --- Sift's voice ----------------------------------------------------
# SCOPE: Sift speaks in the REVIEW HEADER ONLY. Inline findings stay in a
# plain professional register — they are the working surface a developer reads
# while deciding whether to change code, and character there costs credibility.
# render_inline_body deliberately carries nothing but a priority badge and an
# attribution footer. Keep it that way.
#
# One line per verdict, so a reviewer can tell at a glance how bad it is before
# reading a word of detail. Each line must be TRUE of the counts that produced
# it: an earlier revision announced "smells an unhandled exception" over a
# single em-dash convention hit, which reads as noise and trains people to skip
# the header.
#   sift_verdict_line <P0 count> <total> <event> <what>   (what: the notes' badges)
sift_verdict_line() {
  local blockers="${1:-0}" total="${2:-0}" event="${3:-COMMENT}" SIFT_IMG_H=32
  # Never plain text (owner): a red X blocks, a ! has notes, a green tick is clean.
  if [ "$event" = "APPROVE" ]; then
    printf '%s Sift approves.' "$(sift_verdict_img fulfils)"
  elif [ "${blockers:-0}" -gt 0 ] 2>/dev/null; then
    printf '%s Sift blocks the merge.' "$(sift_verdict_img diverges)"
  elif [ "${total:-0}" -gt 0 ] 2>/dev/null; then
    printf '%s %s' "$(sift_verdict_img incomplete)" "${4:-}"
  else
    printf '%s Clean: nothing found.' "$(sift_verdict_img fulfils)"
  fi
}
