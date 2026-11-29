#!/usr/bin/env bash
# providers.sh — the provider registry. The engine talks only to this file, so
# adding a new AI CLI means dropping one adapter into lib/providers/.

SIFT_PROVIDERS="claude codex cursor opencode"

providers_load() {
  local p
  for p in $SIFT_PROVIDERS; do
    # shellcheck source=/dev/null
    [ -f "$PROVIDER_DIR/$p.sh" ] && . "$PROVIDER_DIR/$p.sh"
  done
}

# Map a CLI's error text onto a stable kind so the engine can react (a quota
# error should fall back to another provider; a transient one should retry).
provider_classify_error() {
  local t; t="$(lc "${1:-}")"
  case "$t" in
    *"rate limit"*|*"quota"*|*"usage limit"*|*"too many requests"*|*429*) echo quota ;;
    *"out of usage"*|*"actionrequired"*|*"increase limits"*|*"increase your limit"*) echo quota ;;
    # A spend cap is a quota. Codex words it "You hit your spend cap set by the
    # owner of your workspace. Ask an owner to increase your spend cap", which
    # matched none of the above and landed in `other`.
    *"spend cap"*|*"spending limit"*|*"billing"*|*"credit balance"*|*"insufficient funds"*|*"insufficient account funds"*) echo quota ;;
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
  providers_probe_all | jq -r '.[] |
    "  " +
    (.name | . + (" " * (9 - length))) +
    (if .available then (if .authed then "ready  " else "no auth" end) else "missing" end) +
    "  " + ((.authMode // "") | .[0:14] | . + (" " * (16 - length))) +
    (if .costKnown then "cost: yes" else "cost: n/a" end) +
    (if (.note // "") != "" then "   " + .note else "" end)'
}
