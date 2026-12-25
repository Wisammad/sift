#!/usr/bin/env bash

SIFT_PROVIDERS="claude codex cursor opencode agy"

provider_find_bin() {
  local prov="$1" cmd="$2" b; shift 2
  b="$(cfg_get ".providers.$prov.bin" '')"
  if [ -n "$b" ] && [ -x "$b" ]; then
    case "$b" in /*) printf '%s' "$b" ;; *) printf '%s/%s' "$PWD" "$b" ;; esac
    return 0
  fi
  b="$(command -v "$cmd" 2>/dev/null)"
  if [ -n "$b" ]; then
    case "$b" in /*) printf '%s' "$b" ;; *) printf '%s/%s' "$PWD" "$b" ;; esac
    return 0
  fi
  for b in "$@"; do
    [ -x "$b" ] && { printf '%s' "$b"; return 0; }
  done
  return 1
}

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

SIFT_QUOTA_WORDS='usage limit|rate limit|quota|too many requests|out of usage|spend cap|spending limit|credit balance|insufficient (account )?funds|resource_exhausted|weekly limit|5-hour limit'

sift_quota_line() { grep -Eio -m1 ".{0,60}($SIFT_QUOTA_WORDS).{0,140}" "$1" 2>/dev/null; }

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
  providers_load
  providers_probe_all | jq -r '.[] |
    "  " +
    (.name | . + (" " * (9 - length))) +
    (if .available then (if .authed then "ready  " else "no auth" end) else "missing" end) +
    "  " + ((.authMode // "") | .[0:14] | . + (" " * (16 - length))) +
    (if .costKnown then "cost: yes" else "cost: n/a" end) +
    (if (.note // "") != "" then "   " + .note else "" end)'
  local p; for p in ${SIFT_PROVIDERS_OFF:-}; do printf '  %-9soff      (providers.%s.enabled)\n' "$p" "$p"; done
}
