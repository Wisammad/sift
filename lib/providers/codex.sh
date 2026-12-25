#!/usr/bin/env bash

provider_codex_bin() {
  provider_find_bin codex codex "/opt/homebrew/bin/codex" "/usr/local/bin/codex" "$HOME/.local/bin/codex"
}

provider_codex_probe() {
  local bin ver authed=false mode="" model
  bin="$(provider_codex_bin || true)"
  if [ -z "$bin" ]; then
    jq -nc '{name:"codex",available:false,authed:false,note:"codex CLI not found"}'; return 0
  fi
  ver="$("$bin" --version 2>/dev/null | head -1)"
  if [ -n "$(cfg_get '.providers.codex.baseUrl' '')" ]; then
    authed=true; mode="gateway $(cfg_get '.providers.codex.baseUrl' '')"
  elif [ -f "$HOME/.codex/auth.json" ]; then
    mode="$(jq -r '.auth_mode // ""' "$HOME/.codex/auth.json" 2>/dev/null)"
    if jq -e '(.tokens != null) or (.OPENAI_API_KEY != null and .OPENAI_API_KEY != "")' \
         "$HOME/.codex/auth.json" >/dev/null 2>&1; then authed=true; fi
  fi
  model="$(cfg_get '.providers.codex.model' '')"
  [ -z "$model" ] && model="$(grep -E '^model *=' "$HOME/.codex/config.toml" 2>/dev/null | head -1 | sed 's/.*= *//; s/"//g')"
  jq -nc --arg bin "$bin" --arg ver "$ver" --arg m "${mode:-unknown}" --arg model "$model" \
     --argjson authed "$authed" \
    '{name:"codex", available:true, authed:$authed, authMode:$m, version:$ver, model:$model,
      costKnown:false, schemaMode:"native-file", bin:$bin,
      note:(if $authed then "" else "run: codex login" end)}'
}

provider_codex_review() {
  local pf="$1" dir="$2" schema="$3" out="$4" raw="$5"
  local bin model eff t0 rc=0
  bin="$(provider_codex_bin)" || { SIFT_P_ERRKIND=other; SIFT_P_ERRMSG="codex not found"; return 1; }
  model="$(cfg_get '.providers.codex.model' '')"
  eff="$(cfg_get '.providers.codex.reasoningEffort' 'medium')"
  t0="$(now_epoch)"

  local strict="$SHARE_DIR/schema/findings.strict.schema.json"
  [ -f "$strict" ] && schema="$strict"

  set -- exec --cd "$dir" --sandbox read-only --skip-git-repo-check \
        --output-schema "$schema" --output-last-message "$raw/last.txt" --json
  [ -n "$model" ] && set -- "$@" --model "$model"
  [ -n "$eff" ]   && set -- "$@" -c "model_reasoning_effort=\"$eff\""
  set -- "$@" --ignore-user-config -c 'cli_auth_credentials_store="file"'

  local gateway; gateway="$(cfg_get '.providers.codex.baseUrl' '')"
  if [ -n "$gateway" ]; then
    set -- "$@" -c 'model_provider="sift_gateway"' -c 'model_providers.sift_gateway.name="gateway"' \
          -c "model_providers.sift_gateway.base_url=\"${gateway%/}/v1\"" \
          -c 'model_providers.sift_gateway.env_key="SIFT_GATEWAY_TOKEN"' \
          -c 'model_providers.sift_gateway.wire_api="responses"' \
          -c 'web_search="disabled"' -c 'features.multi_agent=false' -c 'features.apps=false'
  fi

  if [ -n "$gateway" ]; then
    SIFT_GATEWAY_TOKEN="$(sift_gateway_token)" "$bin" "$@" - \
      > "$raw/stdout.jsonl" 2> "$raw/stderr.txt" < "$pf" &
  else
    "$bin" "$@" - \
      > "$raw/stdout.jsonl" 2> "$raw/stderr.txt" < "$pf" &
  fi
  sift_wait_limited $! "$raw/stderr.txt" || rc=$?

  SIFT_P_DURATION_MS=$(( ($(now_epoch) - t0) * 1000 ))
  case "$rc" in 124|125) return "$rc" ;; esac
  SIFT_P_MODEL="${model:-codex-default}"
  SIFT_P_COST_KNOWN=false
  SIFT_P_COST_USD=0
  SIFT_P_TOKENS_IN="$(jq -rs '[.[]? | .. | objects | .input_tokens? // empty] | last // 0' "$raw/stdout.jsonl" 2>/dev/null)"
  SIFT_P_TOKENS_OUT="$(jq -rs '[.[]? | .. | objects | .output_tokens? // empty] | last // 0' "$raw/stdout.jsonl" 2>/dev/null)"
  SIFT_P_TURNS=0

  if [ "$rc" != "0" ]; then
    local cx_msg
    cx_msg="$(jq -rs '[.[]? | select(.type=="error" or .type=="turn.failed")
                        | (.message // .error.message // empty)] | last // empty' \
                "$raw/stdout.jsonl" 2>/dev/null)"
    [ -z "$cx_msg" ] && cx_msg="$(head -c 300 "$raw/stderr.txt" 2>/dev/null)"
    [ -z "$cx_msg" ] && cx_msg="codex exited $rc with no output"
    SIFT_P_ERRKIND="$(provider_classify_error "$cx_msg")"
    SIFT_P_ERRMSG="$(printf '%s' "$cx_msg" | head -c 300)"
    return 1
  fi

  findings_extract "$raw/last.txt" "$out" && return 0
  SIFT_P_ERRKIND=bad_output; SIFT_P_ERRMSG="no JSON in final message"
  return 2
}
