#!/usr/bin/env bash

SIFT_HOME="${SIFT_HOME:-$HOME/.$SIFT_SLUG}"

CONFIG="$SIFT_HOME/config.json"
LOCKDIR="$SIFT_HOME/.lock"
PR_LOCKS_DIR="$SIFT_HOME/pr-locks"
STATE_LOCKS_DIR="$SIFT_HOME/state-locks"
REPOS_DIR="$SIFT_HOME/repos"
RUNTMP="$SIFT_HOME/tmp"
CURSOR_CHATS="${CURSOR_CHATS:-$HOME/.cursor/chats}"

if [ -z "${SIFT_APP:-}" ]; then
  _sift_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  SIFT_APP="$(cd "$_sift_lib_dir/.." && pwd)"
fi
LIB_DIR="$SIFT_APP/lib"
SHARE_DIR="$SIFT_APP/share"
PROVIDER_DIR="$LIB_DIR/providers"

SCHEMA_FILE="$SHARE_DIR/schema/findings.schema.json"

sift_ensure_dirs() {
  mkdir -p "$SIFT_HOME" "$PR_LOCKS_DIR" "$STATE_LOCKS_DIR" "$REPOS_DIR" "$RUNTMP" 2>/dev/null || true
  chmod 700 "$SIFT_HOME" 2>/dev/null || true
}

sift_tmp_gc() {
  [ -n "${SIFT_TMP_GC_DONE:-}" ] && return 0
  SIFT_TMP_GC_DONE=1
  [ -d "$RUNTMP" ] || return 0
  local days; days="$(cfg_get '.tmpRetentionDays' 2)"
  case "$days" in ''|*[!0-9]*) days=2 ;; esac
  [ "$days" -lt 1 ] && days=1
  find "$RUNTMP" -mindepth 1 -maxdepth 1 -mtime "+$days" -exec rm -rf {} + 2>/dev/null || true
  sift_cursor_chats_gc
}

sift_cursor_chats_gc() {
  [ -d "$CURSOR_CHATS" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0

  local days; days="$(cfg_get '.tmpRetentionDays' 2)"
  case "$days" in ''|*[!0-9]*) days=2 ;; esac
  [ "$days" -lt 1 ] && days=1

  local grace; grace="${SIFT_CHAT_GRACE_MIN:-60}"
  case "$grace" in ''|*[!0-9]*) grace=60 ;; esac

  local meta dir cwd
  while IFS= read -r meta; do
    [ -n "$meta" ] || continue
    dir="$(dirname "$meta")"
    cwd="$(jq -r '.cwd // ""' "$meta" 2>/dev/null)"
    case "$cwd" in "$SIFT_HOME"/?*) ;; *) continue ;; esac
    if [ -d "$cwd" ]; then
      find "$dir" -maxdepth 0 -mtime "+$days" -exec rm -rf {} + 2>/dev/null || true
    else
      rm -rf "$dir" 2>/dev/null || true
    fi
  done <<EOF
$(find "$CURSOR_CHATS" -mindepth 3 -maxdepth 3 -name meta.json -mmin "+$grace" 2>/dev/null)
EOF

  find "$CURSOR_CHATS" -mindepth 1 -maxdepth 1 -type d -empty -delete 2>/dev/null || true
}

sift_repo_dir() {
  printf '%s/%s' "$REPOS_DIR" "$(printf '%s' "$1" | tr '/' '_' | tr -cd '[:alnum:]._-')"
}
