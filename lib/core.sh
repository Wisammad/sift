#!/usr/bin/env bash

# The token for a reviewer's gateway (providers.<name>.baseUrl): the user's
# SIFT_GATEWAY_TOKEN, also while findings_scrub_env has taken it out of the
# environment. A gateway that asks for none still needs some value, or the CLI
# looks for a login of its own instead.
sift_gateway_token() { printf '%s' "${SIFT_SAVED_SIFT_GATEWAY_TOKEN:-${SIFT_GATEWAY_TOKEN:-sift}}"; }
# core.sh — logging, time, and process locks.
# Written for bash 3.2 (what /bin/bash on macOS actually is): no associative
# arrays, no mapfile, no ${var,,}.

# Include the usual homes for user-installed CLIs (claude lives in ~/.local/bin,
# codex in /opt/homebrew/bin).
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$HOME/.local/bin:$HOME/bin:$PATH"

now_epoch() { date +%s; }

log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }

# One model CLI run gets an hour, then it and everything it started are stopped: a
# hung reviewer froze a whole sweep for 7 hours (the longest real pass seen was 24 min).
SIFT_REVIEWER_LIMIT_SECS="${SIFT_REVIEWER_LIMIT_SECS:-3600}"

sift_kill_tree() {   # sift_kill_tree <pid>; children first, so none is re-parented out of reach
  local c
  for c in $(pgrep -P "$1" 2>/dev/null); do sift_kill_tree "$c"; done
  kill -TERM "$1" 2>/dev/null
}

sift_tree_pids() {   # <pid> and every process under it
  local c
  for c in $(pgrep -P "$1" 2>/dev/null); do sift_tree_pids "$c"; done
  echo "$1"
}

SIFT_SCRUB_VARS="GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 SIFT_GATEWAY_TOKEN"

# sift_wait_limited <pid> [stderr-file] [stdout-jsonl] — wait for a backgrounded CLI run; 124 when it hit
# the hour limit, 125 when it said it is out of usage.
# At the limit the whole tree, collected once, gets TERM, and KILL if still alive ten seconds later: a
# CLI that ignores TERM outlives the subshell that started it, so it cannot be found
# by walking from that subshell afterwards. A finished run cancels the watchdog by
# killing its sleep before the flag is written.
#
# A CLI can also run out of its plan and then hang instead of exiting: opencode 1.18 logs
# "Free usage limit reached" and waits. Given the run's stderr (and optionally a JSONL stdout
# stream for error result events), the watchdog polls every 5 s and stops the run at the first
# out-of-usage line: 125, with that line as the reason, so the reviewer is skipped in seconds
# instead of after the hour.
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
    # The flag says why: empty is the hour limit, a line is the usage limit.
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

# Compatibility window for old locks/reservations with no recorded owner. A live
# review's owner protects its lock; the hour limit above bounds the review itself.
sift_max_review_secs() {
  local to=900
  command -v cfg_get >/dev/null 2>&1 && to="$(cfg_get '.timeoutSecs' 900)"
  printf '%s' "$(( ${to:-900} * 2 + 600 ))"
}

# Single-instance lock. stale_after_mins defaults to 3h — generous for a
# whole scheduled sweep, which is what the global run lock actually guards;
# callers protecting one review's worth of work (pr_lock_acquire) pass a
# tighter, duration-derived value instead.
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
    ''|*[!0-9]*|0) ;; # Legacy lock, or interrupted before writing its owner.
    *) kill -0 "$owner" 2>/dev/null && return 1; return 0 ;;
  esac
  [ -n "$(find "$dir" -maxdepth 0 -mmin +"$mins" 2>/dev/null)" ]
}

# Exact-PR audits can run together, but never twice for the same PR. The global
# run lock still serializes scheduled and repo-wide scans.
#
# Owner liveness protects a review for as long as Sift process runs.
# The age window applies only to locks left by older installations.
#
# Initialised here, and read with a default below, because pr_lock_release runs
# from the engine's EXIT trap — including on the paths that return before any PR
# lock was taken (a failed auth check). Under `set -u` an unset PR_LOCKDIR aborts
# the trap *mid-list*, so the cleanup that follows it never runs.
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

# True when another process on this machine currently holds the PR lock.
# Does not acquire it — fanout uses this to skip a PR another Sift (or
# another local worker) is already auditing, then pick a free one.
pr_lock_busy() {
  local dir stale_mins; dir="$PR_LOCKS_DIR/$(sift_hash "$1#$2")"
  [ -d "$dir" ] || return 1
  stale_mins="$(( $(sift_max_review_secs) / 60 ))"
  lock_is_stale "$dir" "$stale_mins" && return 1
  return 0
}

# Stable short hash of a string (used for finding ids and lock names).
sift_hash() { printf '%s' "$1" | shasum -a 256 2>/dev/null | cut -c1-12; }
# The full digest: GitHub's diff anchors are the sha256 of the file path.
sift_sha256() { printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1; }

# sift_state_lock <name> / sift_state_unlock <name> — a brief mutual-exclusion
# lock around one shared state file's read-modify-write cycle.
#
# Fanout workers run concurrently and share the queue file and the repo base, so
# their read-modify-write cycles take this lock. Held only around the write
# itself, never around a whole review.
#
# CONTRACT: sift_state_lock returns 1 after ~10s of contention without ever
# acquiring the directory. Every caller MUST check that return value and only
# call sift_state_unlock when it was true — unlock is an unconditional
# rmdir, so unlocking after a failed acquire releases the OTHER process's
# lock while it is still mid-write, letting a third process in behind it. The
# idiom every call site here uses:
#   local locked=false; sift_state_lock NAME && locked=true
#   ...
#   [ "$locked" = true ] && sift_state_unlock NAME
sift_state_lock() {
  local dir tries=0; dir="$STATE_LOCKS_DIR/$(sift_hash "$1")"
  mkdir -p "$STATE_LOCKS_DIR" 2>/dev/null
  while ! lock_acquire "$dir"; do
    tries=$((tries + 1))
    # ~10s of real contention is not a healthy lock; proceed unlocked rather
    # than hang a review forever over a state file.
    [ "$tries" -ge 100 ] && return 1
    sleep 0.1
  done
}
sift_state_unlock() { lock_release "$STATE_LOCKS_DIR/$(sift_hash "$1")"; }

# json_ok — stdin is one JSON value. Not bare `jq -e .`: on input with no value
# in it (empty, or only whitespace) Debian's jq 1.6 exits 0, so a missing or
# blank file passed as valid JSON there.
json_ok() {
  local s; s="$(cat)"
  case "$s" in *[![:space:]]*) ;; *) return 1 ;; esac
  printf '%s' "$s" | jq -e . >/dev/null 2>&1
}

# Portable lowercase (bash 3.2 has no ${x,,}).
lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# Truncate a string to N chars.
trunc() { printf '%s' "$1" | cut -c "1-$2"; }

# `head -c` cuts on a BYTE boundary, so it can slice a multi-byte character in
# half and leave a dangling lead byte behind. codex then refuses the entire
# prompt — "input is not valid UTF-8 (invalid byte at offset N)" — so one `§` in
# a rules file fails the review, deterministically, every retry (2026-09-11,
# #1883, offset 19739). Anything whose bytes end up in a prompt has to be cut
# with this instead. iconv -c drops the incomplete tail; with no iconv, fall back
# to the old behaviour rather than emitting nothing at all.
head_bytes_utf8() {   # <max-bytes>   stdin -> stdout
  if command -v iconv >/dev/null 2>&1; then
    head -c "$1" | iconv -f UTF-8 -t UTF-8 -c 2>/dev/null
    return 0
  fi
  # No iconv: this is the OLD, broken behaviour, so do not let it pass for the
  # safe one. Once per process is enough to be heard without drowning the log.
  if [ -z "${SIFT_NO_ICONV_WARNED:-}" ]; then
    SIFT_NO_ICONV_WARNED=1
    log "  WARNING: iconv not found — truncations can cut a UTF-8 character in half," >&2
    log "  which makes codex reject an entire prompt. Install iconv." >&2
  fi
  head -c "$1"
}
