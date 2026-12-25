#!/usr/bin/env bash

sift_default_config() {
  cat <<JSON
{
  "identity": { "githubLogin": "" },
  "providers": {
    "claude": { "model": "opus", "bin": "", "baseUrl": "" },
    "codex":  { "model": "", "reasoningEffort": "medium", "bin": "", "baseUrl": "" },
    "cursor": { "model": "", "bin": "" },
    "opencode": { "model": "$SIFT_OPENCODE_DEFAULT_MODEL", "bin": "" },
    "agy": { "model": "", "bin": "" }
  },
  "providerFallback": [],
  "verifier": { "model": "" },
  "timeoutSecs": 900,
  "maxFindings": 25,
  "maxDiffBytes": 400000,
  "maxPassesPerPr": 5,
  "fanoutWorkers": 3,
  "tmpRetentionDays": 2,
  "graph": { "enabled": false, "maxBytes": 20000 }
}
JSON
}

cfg_read() { cat "$CONFIG" 2>/dev/null; }

cfg_ensure() {
  sift_ensure_dirs
  if ! cfg_read | json_ok; then
    sift_default_config > "$CONFIG"
  fi
}

cfg_get() {
  local filter="$1" default="${2:-}" v
  v="$(cfg_read | jq -r "$filter" 2>/dev/null)"
  if [ -z "$v" ] || [ "$v" = "null" ]; then printf '%s' "$default"; else printf '%s' "$v"; fi
}

cfg_lens_on() { [ "$(cfg_get ".lenses[\"$1\"].enabled" true)" != false ]; }

cfg_set() {
  cfg_ensure
  local out
  if out="$(cfg_read | jq "$@" 2>/dev/null)" && [ -n "$out" ]; then
    printf '%s\n' "$out" > "$CONFIG.tmp" && mv "$CONFIG.tmp" "$CONFIG"
  else
    rm -f "$CONFIG.tmp" 2>/dev/null
    return 1
  fi
}

cfg_backfill_defaults() {
  cfg_ensure
  local merged
  merged="$(jq -s '.[0] * .[1]' <(sift_default_config) "$CONFIG" 2>/dev/null)"
  [ -n "$merged" ] && printf '%s\n' "$merged" > "$CONFIG.tmp" && mv "$CONFIG.tmp" "$CONFIG"
}

sift_login() {
  local l; l="$(cfg_get '.identity.githubLogin' '')"
  if [ -z "$l" ]; then l="$(gh api user --jq .login 2>/dev/null)"; fi
  printf '%s' "$l"
}
