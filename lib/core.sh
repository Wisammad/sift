#!/usr/bin/env bash
# core.sh — logging, time, notifications, and process locks.
# Written for bash 3.2 (what /bin/bash on macOS actually is): no associative
# arrays, no mapfile, no ${var,,}.

# launchd hands us a minimal PATH. Include the usual homes for user-installed
# CLIs (claude lives in ~/.local/bin, codex in /opt/homebrew/bin).
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$HOME/.local/bin:$HOME/bin:$PATH"

now_epoch()      { date +%s; }
# BSD date first (macOS), then GNU date (Linux): the flags share no syntax, and
# GNU `date -r` means "a file's mtime", so an epoch there is an error, not a time.
midnight_epoch() { date -v0H -v0M -v0S +%s 2>/dev/null || date -d 'today 00:00' +%s; }
tomorrow_epoch() { date -v+1d -v0H -v0M -v0S +%s 2>/dev/null || date -d 'tomorrow 00:00' +%s; }
# fmt_epoch <epoch> <format> — a local time for display.
fmt_epoch() { date -r "$1" "$2" 2>/dev/null || date -d "@$1" "$2"; }
week_ago_epoch() { echo $(( $(date +%s) - 604800 )); }

log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }

# Send all further output to the log file, rotating first.
log_open() {
  if [ -f "$LOG" ] && [ "$(wc -l < "$LOG" 2>/dev/null || echo 0)" -gt 4000 ]; then
    tail -n 1500 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG"
  fi
  exec >> "$LOG" 2>&1
}

die() { log "FATAL: $*"; exit 1; }

# notify <type> <title> <message> — gated on config notify.<type>.
notify() {
  local type="$1" title="$2" message="$3" sound="true"
  if command -v cfg_get >/dev/null 2>&1; then
    [ "$(cfg_get ".notify.${type}" true)" = "true" ] || return 0
    sound="$(cfg_get '.notify.sound' true)"
  fi
  # The message carries attacker-controlled text — a PR title, from anyone who can
  # open a PR on a watched repo. It is passed as argv and read with `item of argv`,
  # never interpolated into the script source. Escaping only `"` (as this used to)
  # leaves a backslash free to close the string literal, so a title ending in `\`
  # turned the whole thing into an AppleScript syntax error and silently dropped
  # the notification — `|| true` meant nobody ever found out.
  local script='on run argv
  display notification (item 2 of argv) with title (item 1 of argv)'
  [ "$sound" = "true" ] && script="$script sound name \"Glass\""
  script="$script
end run"
  printf '%s' "$script" | osascript - "$title" "$message" >/dev/null 2>&1 || true
}

# Compatibility window for old locks/reservations with no recorded owner.
# Current reviews have no deadline; their owner's lifetime protects them.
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
# lock was taken (a failed auth check, a closed gate). Under `set -u` an unset
# PR_LOCKDIR aborts the trap *mid-list*, so the reservation_release and
# lock_release that follow it never run: the safety net silently stops catching.
PR_LOCKDIR=""
pr_lock_acquire() {
  local dir="$PR_LOCKS_DIR/$(sift_hash "$1#$2")"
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
  local dir="$PR_LOCKS_DIR/$(sift_hash "$1#$2")" stale_mins
  [ -d "$dir" ] || return 1
  stale_mins="$(( $(sift_max_review_secs) / 60 ))"
  lock_is_stale "$dir" "$stale_mins" && return 1
  return 0
}

# Stable short hash of a string (used for finding ids and fleet assignment).
sift_hash() { printf '%s' "$1" | shasum -a 256 2>/dev/null | cut -c1-12; }

# sift_state_lock <name> / sift_state_unlock <name> — a brief mutual-exclusion
# lock around one shared state file's read-modify-write cycle.
#
# Exact-PR audits deliberately run concurrently now (see pr_lock_acquire above),
# but every audit still reads-then-writes process-wide files — attempts.json,
# status.json, update.json — through a fixed temp path. An atomic rename alone
# does not protect a read-modify-write: two audits can both read the file before
# either writes, and whichever renames last wins with a snapshot that never saw
# the other's update, silently dropping it (e.g. one PR's failure backoff).
# Held only around the write itself, never around a whole review.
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
  local dir="$STATE_LOCKS_DIR/$(sift_hash "$1")" tries=0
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

# atomic_write <dest> — write stdin to dest via a temp file in the same directory.
#
# The menu bar app watches these files and re-reads on every change, so a reader
# can arrive mid-write. A plain redirect truncates first, which means the app
# reliably sees a zero-byte or half-written JSON file and renders an empty panel.
# The empty check matters as much as the rename: a jq program that failed leaves
# nothing on stdout, and replacing good state with an empty file is worse than
# keeping the stale copy.
atomic_write() {
  local dest="$1" tmp rc
  tmp="$(mktemp "${dest}.XXXXXX")" || return 1
  cat > "$tmp"; rc=$?
  if [ "$rc" -eq 0 ] && [ -s "$tmp" ]; then
    mv -f "$tmp" "$dest" && return 0
  fi
  rm -f "$tmp" 2>/dev/null
  return 1
}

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
