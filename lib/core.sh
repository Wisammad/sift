#!/usr/bin/env bash

sift_gateway_token() { printf '%s' "${SIFT_SAVED_SIFT_GATEWAY_TOKEN:-${SIFT_GATEWAY_TOKEN:-sift}}"; }

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$HOME/.local/bin:$HOME/bin:$PATH"

now_epoch() { date +%s; }

log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }

SIFT_REVIEWER_LIMIT_SECS="${SIFT_REVIEWER_LIMIT_SECS:-3600}"

sift_kill_tree() {
  local c
  for c in $(pgrep -P "$1" 2>/dev/null); do sift_kill_tree "$c"; done
  kill -TERM "$1" 2>/dev/null
}

sift_tree_pids() {
  local c
  for c in $(pgrep -P "$1" 2>/dev/null); do sift_tree_pids "$c"; done
  echo "$1"
}

SIFT_SCRUB_VARS="GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 SIFT_GATEWAY_TOKEN"

sift_wait_limited() {
  local pid="$1" err="${2:-}" jout="${3:-}" flag="${RUNTMP:-/tmp}/.limit-$1" dog rc
  rm -f "$flag" "$flag.why"
  ( left="$SIFT_REVIEWER_LIMIT_SECS"
    poll="${SIFT_WATCHDOG_POLL_SECS:-5}"
    while [ "$left" -gt 0 ]; do
      step="$poll"; [ "$left" -lt "$poll" ] && step="$left"
      sleep "$step" || exit 0
      left=$((left - step))
      [ -n "$err" ] && sift_quota_line "$err" > "$flag.why" && break
      if [ -n "$jout" ] && [ -s "$jout" ]; then
        jq -Rr 'fromjson? | objects | select(.event == "result") | .result | objects | select(.status != "SUCCESS") | .error // empty' \
          "$jout" > "$flag.jerr" 2>/dev/null || true
        [ -s "$flag.jerr" ] && sift_quota_line "$flag.jerr" > "$flag.why" && break
      fi
    done
    rm -f "$flag.jerr"
    mv "$flag.why" "$flag" 2>/dev/null || : > "$flag"
    pids="$(sift_tree_pids "$pid")"
    for p in $pids; do kill -TERM "$p" 2>/dev/null; done
    n=0; while [ "$n" -lt 10 ] && kill -0 $pids 2>/dev/null; do sleep 1; n=$((n + 1)); done
    for p in $pids; do kill -KILL "$p" 2>/dev/null; done ) &
  dog=$!
  wait "$pid"; rc=$?
  if [ -e "$flag" ]; then wait "$dog"; else sift_kill_tree "$dog"; wait "$dog" 2>/dev/null; fi
  if [ "$rc" != 0 ] && [ -s "$flag" ]; then
    SIFT_P_ERRKIND=quota; SIFT_P_ERRMSG="out of usage: $(tr -s '[:space:]' ' ' < "$flag")"
    rm -f "$flag"
    return 125
  fi
  if [ "$rc" != 0 ] && [ -e "$flag" ]; then
    rm -f "$flag"
    SIFT_P_ERRKIND='timeout'; SIFT_P_ERRMSG="no answer after $(( SIFT_REVIEWER_LIMIT_SECS / 60 )) min, stopped"
    return 124
  fi
  rm -f "$flag" "$flag.why"
  return "$rc"
}

sift_max_review_secs() {
  local to=900
  command -v cfg_get >/dev/null 2>&1 && to="$(cfg_get '.timeoutSecs' 900)"
  printf '%s' "$(( ${to:-900} * 2 + 600 ))"
}

lock_acquire() {
  local dir="${1:-$LOCKDIR}" stale_mins="${2:-180}"
  if [ -d "$dir" ]; then
    if lock_is_stale "$dir" "$stale_mins"; then
      log "removing stale lock"
      rmdir "$dir" 2>/dev/null || rm -rf "$dir"
    else
      return 1
    fi
  fi
  mkdir "$dir" 2>/dev/null || return 1
  printf '%s\n' "$$" > "$dir/owner"
  return 0
}
lock_release() {
  rm -f "${1:-$LOCKDIR}/owner" 2>/dev/null
  rmdir "${1:-$LOCKDIR}" 2>/dev/null || true
}

lock_is_stale() {
  local dir="$1" mins="$2" owner
  owner="$(cat "$dir/owner" 2>/dev/null)"
  case "$owner" in
    ''|*[!0-9]*|0) ;;
    *) kill -0 "$owner" 2>/dev/null && return 1; return 0 ;;
  esac
  [ -n "$(find "$dir" -maxdepth 0 -mmin +"$mins" 2>/dev/null)" ]
}

PR_LOCKDIR=""
pr_lock_acquire() {
  local dir; dir="$PR_LOCKS_DIR/$(sift_hash "$1#$2")"
  lock_acquire "$dir" "$(( $(sift_max_review_secs) / 60 ))" || return 1
  PR_LOCKDIR="$dir"
}
pr_lock_release() {
  [ -n "${PR_LOCKDIR:-}" ] && lock_release "$PR_LOCKDIR"
  PR_LOCKDIR=""
  return 0
}

pr_lock_busy() {
  local dir stale_mins; dir="$PR_LOCKS_DIR/$(sift_hash "$1#$2")"
  [ -d "$dir" ] || return 1
  stale_mins="$(( $(sift_max_review_secs) / 60 ))"
  lock_is_stale "$dir" "$stale_mins" && return 1
  return 0
}

sift_hash() { printf '%s' "$1" | shasum -a 256 2>/dev/null | cut -c1-12; }
sift_sha256() { printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1; }

sift_state_lock() {
  local dir tries=0; dir="$STATE_LOCKS_DIR/$(sift_hash "$1")"
  mkdir -p "$STATE_LOCKS_DIR" 2>/dev/null
  while ! lock_acquire "$dir"; do
    tries=$((tries + 1))
    [ "$tries" -ge 100 ] && return 1
    sleep 0.1
  done
}
sift_state_unlock() { lock_release "$STATE_LOCKS_DIR/$(sift_hash "$1")"; }

json_ok() {
  local s; s="$(cat)"
  case "$s" in *[![:space:]]*) ;; *) return 1 ;; esac
  printf '%s' "$s" | jq -e . >/dev/null 2>&1
}

lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

trunc() { printf '%s' "$1" | cut -c "1-$2"; }

head_bytes_utf8() {
  if command -v iconv >/dev/null 2>&1; then
    head -c "$1" | iconv -f UTF-8 -t UTF-8 -c 2>/dev/null
    return 0
  fi
  if [ -z "${SIFT_NO_ICONV_WARNED:-}" ]; then
    SIFT_NO_ICONV_WARNED=1
    log "  WARNING: iconv not found — truncations can cut a UTF-8 character in half," >&2
    log "  which makes codex reject an entire prompt. Install iconv." >&2
  fi
  head -c "$1"
}
