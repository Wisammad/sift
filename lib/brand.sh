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
# The icon at the top of every posted review, served from this public repo.
SIFT_ICON_IMG="<img src=\"https://raw.githubusercontent.com/$SIFT_REPO_SLUG/main/share/ui/sift.png\" width=\"20\" align=\"top\" alt=\"$SIFT_SHORT\">"

# Hidden HTML marker prefix. Every artifact Sift posts carries one of:
#   <!-- sift:review  {...} -->   the grouped review body
#   <!-- sift:finding {...} -->   an inline comment
#   <!-- sift:intent  {...} -->   the "does this do what the ticket asked" comment
# Markers are the ONLY reliable machine identity: it runs under a human's user
# token, so GitHub reports user.type "User" — there is no [bot] suffix to match.
SIFT_MARKER_NS="$SIFT_SLUG"
# Reviews posted before the rename still carry an old prefix (goblin, and bob
# before that). Keep matching them or Sift would forget what it had already
# reviewed and post duplicates. A regex alternation: it is spliced into patterns.
SIFT_MARKER_NS_LEGACY="goblin|bob"

# The model the Cursor adapter reviews with when nothing else is configured.
# Cursor's own default is `auto`, which picks whatever is cheapest for the account
# rather than whatever is best at reading code, so Sift names one. Ids are
# what `cursor-agent models` prints; a stale id fails at review time with an
# opaque provider error, so this changes only against that list.
SIFT_CURSOR_DEFAULT_MODEL="cursor-grok-4.6-high"

# The model the OpenCode adapter reviews with when none is configured. Free, and per
# opencode.ai/docs/zen its provider keeps no data and does not train on it. A paid
# Zen model (e.g. opencode/deepseek-v4.1-flash) needs credits on the account.
SIFT_OPENCODE_DEFAULT_MODEL="opencode/deepseek-v4.1-flash-free"

# Priority vocabulary: P0 = must fix before merge, P1 = should fix, P2 = consider (never an
# inline comment). The order here IS the display/sort order.
SIFT_SEVERITIES="P0 P1 P2"

# sift_priority_img <P0|P1|P2> — the badge image, served from this public repo like the icon.
sift_priority_img() {
  local p; p="$(printf '%s' "$1" | tr 'A-Z' 'a-z')"
  printf '<img src="https://raw.githubusercontent.com/%s/main/share/ui/badges/%s.svg" alt="%s" width="20" height="20" align="top">' \
    "$SIFT_REPO_SLUG" "$p" "$1"
}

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
#   sift_verdict_line <P0 count> <total> <event>
sift_verdict_line() {
  local blockers="${1:-0}" total="${2:-0}" event="${3:-COMMENT}"
  if [ "$event" = "APPROVE" ]; then
    printf '%s' "Sift approves."
  elif [ "${blockers:-0}" -gt 0 ] 2>/dev/null; then
    printf '%s' "Sift blocks the merge."
  elif [ "${total:-0}" -gt 0 ] 2>/dev/null; then
    printf '%s' "Sift has notes."
  else
    printf '%s' "Clean: nothing found."
  fi
}
