#!/usr/bin/env bash
# codex.sh — OpenAI Codex CLI adapter (ChatGPT subscription auth).
#
# Enforces our schema natively via --output-schema. Subscription auth means no
# dollar figure is reported; the engine falls back to counting reviews.

provider_codex_bin() {
  local b; b="$(cfg_get '.providers.codex.bin' '')"
  [ -n "$b" ] && [ -x "$b" ] && { printf '%s' "$b"; return 0; }
  b="$(command -v codex 2>/dev/null)"
  [ -n "$b" ] && { printf '%s' "$b"; return 0; }
  for b in "/opt/homebrew/bin/codex" "/usr/local/bin/codex" "$HOME/.local/bin/codex"; do
    [ -x "$b" ] && { printf '%s' "$b"; return 0; }
  done
  return 1
}

provider_codex_probe() {
  local bin ver authed=false mode="" model
  bin="$(provider_codex_bin || true)"
  if [ -z "$bin" ]; then
    jq -nc '{name:"codex",available:false,authed:false,note:"codex CLI not found"}'; return 0
  fi
  ver="$("$bin" --version 2>/dev/null | head -1)"
  # A gateway (providers.codex.baseUrl, e.g. a txkn gateway) holds the credential:
  # whether this machine is signed in is not the question then.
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

  # OpenAI's structured-output dialect is stricter than JSON Schema: every
  # property must be listed in `required` (optional fields become nullable
  # unions), else the API rejects the request with invalid_json_schema.
  local strict="$SHARE_DIR/schema/findings.strict.schema.json"
  [ -f "$strict" ] && schema="$strict"

  set -- exec --cd "$dir" --sandbox read-only --skip-git-repo-check \
        --output-schema "$schema" --output-last-message "$raw/last.txt" --json
  [ -n "$model" ] && set -- "$@" --model "$model"
  [ -n "$eff" ]   && set -- "$@" -c "model_reasoning_effort=\"$eff\""
  # The user's own config.toml can load plugins, MCP servers and hooks that are
  # slow or interactive — unsuitable under launchd. --ignore-user-config drops
  # those, but it ALSO drops cli_auth_credentials_store="file", which would send
  # codex to the keychain (unreachable from a background agent), so put it back.
  set -- "$@" --ignore-user-config -c 'cli_auth_credentials_store="file"'

  # Through a gateway instead of this machine's own account: the model is asked for
  # at that address, in the Responses format. Web search runs on OpenAI's servers, and
  # the multi-agent tools and the account's ChatGPT app connectors (Slack, GitHub and
  # the like, over 300 tools on one real login) come as tool groups a gateway such as
  # txkn does not carry, so all three are off there. A reviewer uses none of them.
  local gateway; gateway="$(cfg_get '.providers.codex.baseUrl' '')"
  if [ -n "$gateway" ]; then
    set -- "$@" -c 'model_provider="sift_gateway"' -c 'model_providers.sift_gateway.name="gateway"' \
          -c "model_providers.sift_gateway.base_url=\"${gateway%/}/v1\"" \
          -c 'model_providers.sift_gateway.env_key="SIFT_GATEWAY_TOKEN"' \
          -c 'model_providers.sift_gateway.wire_api="responses"' \
          -c 'web_search="disabled"' -c 'features.multi_agent=false' -c 'features.apps=false'
  fi

  # `codex exec -` reads the prompt from stdin, which avoids both argv length
  # limits on large diffs and any flag/positional ambiguity.
  if [ -n "$gateway" ]; then      # the gateway's token goes to this process only
    SIFT_GATEWAY_TOKEN="$(sift_gateway_token)" "$bin" "$@" - \
      > "$raw/stdout.jsonl" 2> "$raw/stderr.txt" < "$pf" &
  else
    "$bin" "$@" - \
      > "$raw/stdout.jsonl" 2> "$raw/stderr.txt" < "$pf" &
  fi
  sift_wait_limited $! "$raw/stderr.txt" || rc=$?

  SIFT_P_DURATION_MS=$(( ($(now_epoch) - t0) * 1000 ))
  case "$rc" in 124|125) return "$rc" ;; esac   # the hour or a usage limit stopped it; sift_wait_limited set the reason
  SIFT_P_MODEL="${model:-codex-default}"
  SIFT_P_COST_KNOWN=false
  SIFT_P_COST_USD=0
  # Token usage does come through the event stream even though cost doesn't.
  SIFT_P_TOKENS_IN="$(jq -rs '[.[]? | .. | objects | .input_tokens? // empty] | last // 0' "$raw/stdout.jsonl" 2>/dev/null)"
  SIFT_P_TOKENS_OUT="$(jq -rs '[.[]? | .. | objects | .output_tokens? // empty] | last // 0' "$raw/stdout.jsonl" 2>/dev/null)"
  SIFT_P_TURNS=0

  if [ "$rc" != "0" ]; then
    # Codex reports the real failure as a JSON event on STDOUT; stderr carries
    # unrelated noise. Reading stderr alone told the operator "failed to refresh
    # available models: timeout waiting for child process to exit" when what had
    # actually happened was "You hit your spend cap set by the owner of your
    # workspace" -- a different problem with a different fix, and the actionable
    # sentence was on disk the whole time. Prefer stdout, fall back to stderr.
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
