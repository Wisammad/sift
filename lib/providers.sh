#!/usr/bin/env bash
# providers.sh — the provider registry. The engine talks only to this file, so
# adding a new AI CLI means dropping one adapter into lib/providers/.

SIFT_PROVIDERS="claude codex cursor opencode agy"

# provider_find_bin <provider> <cmd> [fallback-path ...] — resolve to an absolute path
# so invoking the binary after `cd "$dir"` never looks inside the PR checkout.
provider_find_bin() {
  local prov="$1" cmd="$2" b dir; shift 2
  b="$(cfg_get ".providers.$prov.bin" '')"
  if [ -n "$b" ] && [ -x "$b" ]; then
    case "$b" in
      /*) printf '%s' "$b" ;;
      *)  dir="$(CDPATH= cd -- "$(dirname "$b")" >/dev/null 2>&1 && pwd)" && printf '%s/%s' "$dir" "$(basename "$b")" ;;
    esac
    return 0
  fi
  b="$(command -v "$cmd" 2>/dev/null)"
  if [ -n "$b" ]; then
    case "$b" in
      /*) printf '%s' "$b" ;;
      *)  dir="$(CDPATH= cd -- "$(dirname "$b")" >/dev/null 2>&1 && pwd)" && printf '%s/%s' "$dir" "$(basename "$b")" ;;
    esac
    return 0
  fi
  for b in "$@"; do
    [ -x "$b" ] && { printf '%s' "$b"; return 0; }
  done
  return 1
}

# A reviewer set to `providers.<name>.enabled: false` leaves the list, so nothing plans,
# probes or falls back to it; doctor still names it as off. Its adapter stays loaded:
# the verifier runs on claude whether or not claude reviews.
providers_load() {
  local p on=""
  for p in $SIFT_PROVIDERS; do
    # shellcheck source=/dev/null
    [ -f "$PROVIDER_DIR/$p.sh" ] && . "$PROVIDER_DIR/$p.sh"
    if [ "$(cfg_get ".providers.$p.enabled" true)" = false ]; then
      SIFT_PROVIDERS_OFF="${SIFT_PROVIDERS_OFF:+$SIFT_PROVIDERS_OFF }$p"; continue
    fi
    on="${on:+$on }$p"
  done
  SIFT_PROVIDERS="$on"
}

# What a CLI says when the account's plan or credit has run out. Also read while a
# reviewer runs (sift_wait_limited), so only phrases that mean exactly that: a bare
# "429" or "billing" can sit in an unrelated log line, and stays in the post-mortem below.
# A spend cap is a quota too: Codex words it "You hit your spend cap set by the owner of
# your workspace. Ask an owner to increase your spend cap".
SIFT_QUOTA_WORDS='usage limit|rate limit|quota|too many requests|out of usage|spend cap|spending limit|credit balance|insufficient (account )?funds|resource_exhausted|weekly limit|5-hour limit'

# sift_quota_line <file> — the first out-of-usage message in a CLI's error output, trimmed.
sift_quota_line() { grep -Eio -m1 ".{0,60}($SIFT_QUOTA_WORDS).{0,140}" "$1" 2>/dev/null; }

# Map a CLI's error text onto a stable kind so the engine can react (a quota
# error should fall back to another provider; a transient one should retry).
provider_classify_error() {
  local t; t="$(lc "${1:-}")"
  if printf '%s' "$t" | grep -Eq "$SIFT_QUOTA_WORDS"; then echo quota; return; fi
  case "$t" in
    *429*|*"actionrequired"*|*"increase limits"*|*"increase your limit"*|*"billing"*) echo quota ;;
    *"not logged in"*|*"unauthorized"*|*"authentication"*|*"invalid api key"*|*401*) echo auth ;;
    *"hastrustdialogaccepted"*|*"workspace has not been trusted"*|*"not been trusted"*) echo setup ;;
    *"timeout"*|*"timed out"*|*"econnreset"*|*"network"*|*"socket"*|*5[0-9][0-9]*) echo transient ;;
    "") echo other ;;
    *) echo other ;;
  esac
}

providers_probe_all() {
  providers_load
  local p out=""
  for p in $SIFT_PROVIDERS; do
    out="$out$("provider_${p}_probe" 2>/dev/null)
"
  done
  printf '%s' "$out" | jq -s '.'
}

providers_report() {
  providers_load   # here, not only inside the pipe below, so the off list reaches this shell
  providers_probe_all | jq -r '.[] |
    "  " +
    (.name | . + (" " * (9 - length))) +
    (if .available then (if .authed then "ready  " else "no auth" end) else "missing" end) +
    "  " + ((.authMode // "") | .[0:14] | . + (" " * (16 - length))) +
    (if .costKnown then "cost: yes" else "cost: n/a" end) +
    (if (.note // "") != "" then "   " + .note else "" end)'
  local p; for p in ${SIFT_PROVIDERS_OFF:-}; do printf '  %-9soff      (providers.%s.enabled)\n' "$p" "$p"; done
}
