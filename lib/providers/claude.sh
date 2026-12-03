#!/usr/bin/env bash
# claude.sh — Anthropic Claude Code CLI adapter.
#
# The only provider that reports real dollar cost, and it enforces our schema
# natively via --json-schema, so output is structured rather than scraped.

provider_claude_bin() {
  local b; b="$(cfg_get '.providers.claude.bin' '')"
  [ -n "$b" ] && [ -x "$b" ] && { printf '%s' "$b"; return 0; }
  b="$(command -v claude 2>/dev/null)"
  [ -n "$b" ] && { printf '%s' "$b"; return 0; }
  # Known install locations — a moved binary broke this once already.
  for b in "$HOME/.local/bin/claude" "/opt/homebrew/bin/claude" "/usr/local/bin/claude" \
           "$HOME/Library/Application Support/com.conductor.app/bin/claude"; do
    [ -x "$b" ] && { printf '%s' "$b"; return 0; }
  done
  return 1
}

# A gateway that serves this reviewer's model in place of the machine's own Claude
# login, e.g. a txkn gateway (http://127.0.0.1:8770) in front of another machine's
# Claude. Empty: the CLI's own account. `model` is then the gateway's name for it.
provider_claude_gateway() { cfg_get '.providers.claude.baseUrl' ''; }

provider_claude_probe() {
  local bin ver auth logged method gateway
  bin="$(provider_claude_bin || true)"
  if [ -z "$bin" ]; then
    jq -nc '{name:"claude",available:false,authed:false,note:"claude CLI not found"}'; return 0
  fi
  ver="$("$bin" --version 2>/dev/null | head -1)"
  gateway="$(provider_claude_gateway)"
  if [ -n "$gateway" ]; then
    # The gateway holds the credential: whether this machine is signed in is not the question.
    jq -nc --arg bin "$bin" --arg ver "$ver" --arg m "gateway $gateway" \
      '{name:"claude", available:true, authed:true, authMode:$m, version:$ver,
        costKnown:true, schemaMode:"native", bin:$bin, note:""}'
    return 0
  fi
  # Retry an empty answer rather than reading it as "signed out". With no output
  # jq produces nothing, ${logged:-false} quietly becomes false, and claude drops
  # out of the reviewer plan for the whole run with no note explaining why — the
  # same failure the cursor probe had, arrived at through jq instead of a case.
  local i=0
  while [ "$i" -lt 3 ]; do
    auth="$("$bin" auth status 2>/dev/null)"
    [ -n "$auth" ] && break
    i=$((i + 1)); [ "$i" -lt 3 ] && sleep 1
  done
  logged="$(printf '%s' "$auth" | jq -r '.loggedIn // false' 2>/dev/null)"
  method="$(printf '%s' "$auth" | jq -r '(.subscriptionType // .authMethod) // ""' 2>/dev/null)"
  local note=""
  [ -z "$auth" ] && note="claude auth status said nothing three times — could not tell if it is signed in"
  jq -nc --arg bin "$bin" --arg ver "$ver" --arg m "$method" --arg note "$note" \
         --argjson logged "${logged:-false}" \
    '{name:"claude", available:true, authed:$logged, authMode:$m, version:$ver,
      costKnown:true, schemaMode:"native", bin:$bin, note:$note}'
}

# provider_claude_review <prompt_file> <repo_dir> <schema> <out_json> <raw_dir>
provider_claude_review() {
  local model
  model="${SIFT_MODEL_OVERRIDE:-$(cfg_get '.providers.claude.model' 'opus')}"
  # Empty effort means claude's own default (settings.json effortLevel), as before.
  provider_claude_run "$1" "$2" "$3" "$4" "$5" "$model" \
    "$(cfg_get '.providers.claude.reasoningEffort' '')" "Read,Grep,Glob"
}

# provider_claude_run <prompt_file> <dir> <schema> <out_json> <raw_dir> <model> <effort> <tools>
# The one place claude is invoked: reviewers and the verifier share it.
provider_claude_run() {
  local pf="$1" dir="$2" schema="$3" out="$4" raw="$5" model="$6" eff="$7" tools="$8"
  local bin t0 rc=0
  bin="$(provider_claude_bin)" || { SIFT_P_ERRKIND=other; SIFT_P_ERRMSG="claude not found"; return 1; }
  t0="$(now_epoch)"

  # The checkout is the PR author's: a bare `claude -p` there ran the PR's own
  # .claude hooks and .mcp.json servers (proven on the Pi). --restricted and
  # --strict-mcp-config block those, and the model gets read-only tools that
  # cannot leave the checkout. No bypassPermissions anywhere.
  #
  # The prompt goes in on STDIN, not as a positional arg: --tools is variadic and
  # would otherwise swallow the prompt as a tool name ("Input must be provided
  # either through stdin or as a prompt argument"). Redirecting from the prompt
  # file also keeps `claude -p`'s stdin drain away from the engine's PR loop.
  ( cd "$dir" 2>/dev/null || exit 1
    gateway="$(provider_claude_gateway)"
    if [ -n "$gateway" ]; then
      # In this subshell only. The token is whatever the gateway asks for; one that asks
      # for none still needs a value here, or the CLI looks for a login instead.
      ANTHROPIC_BASE_URL="$gateway"; ANTHROPIC_AUTH_TOKEN="$(sift_gateway_token)"
      export ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN
      unset ANTHROPIC_API_KEY
    fi
    "$bin" -p \
      --model "$model" \
      ${eff:+--effort "$eff"} \
      --output-format json \
      --json-schema "$(cat "$schema")" \
      --restricted \
      --strict-mcp-config \
      --tools "$tools" \
      --permission-mode dontAsk \
      --settings '{"permissions":{"blockReadsOutsideWorkingDirectories":true}}' \
      > "$raw/stdout.json" 2> "$raw/stderr.txt" < "$pf"
  ) & sift_wait_limited $! "$raw/stderr.txt" || rc=$?

  SIFT_P_DURATION_MS=$(( ($(now_epoch) - t0) * 1000 ))
  case "$rc" in 124|125) return "$rc" ;; esac   # the hour or a usage limit stopped it; sift_wait_limited set the reason
  SIFT_P_MODEL="$model"
  SIFT_P_COST_KNOWN=true
  SIFT_P_COST_USD="$(jq -r '.total_cost_usd // 0' "$raw/stdout.json" 2>/dev/null)"
  [ -z "$SIFT_P_COST_USD" ] || [ "$SIFT_P_COST_USD" = "null" ] && SIFT_P_COST_USD=0
  SIFT_P_TOKENS_IN="$(jq -r '.usage.input_tokens // 0'  "$raw/stdout.json" 2>/dev/null)"
  SIFT_P_TOKENS_OUT="$(jq -r '.usage.output_tokens // 0' "$raw/stdout.json" 2>/dev/null)"
  SIFT_P_TURNS="$(jq -r '.num_turns // 0' "$raw/stdout.json" 2>/dev/null)"

  if [ "$rc" != "0" ]; then
    SIFT_P_ERRKIND="$(provider_classify_error "$(cat "$raw/stderr.txt" 2>/dev/null)")"
    SIFT_P_ERRMSG="$(head -c 300 "$raw/stderr.txt" 2>/dev/null)"
    return 1
  fi
  if [ "$(jq -r '.is_error // false' "$raw/stdout.json" 2>/dev/null)" = "true" ]; then
    SIFT_P_ERRKIND=other
    SIFT_P_ERRMSG="$(jq -r '.result // "model reported an error"' "$raw/stdout.json" 2>/dev/null | head -c 300)"
    return 1
  fi

  # --json-schema gives a parsed object; fall back to the raw text if absent.
  if jq -e '.structured_output | type == "object"' "$raw/stdout.json" >/dev/null 2>&1; then
    jq '.structured_output' "$raw/stdout.json" > "$out"
    return 0
  fi
  jq -r '.result // ""' "$raw/stdout.json" > "$raw/last.txt" 2>/dev/null
  findings_extract "$raw/last.txt" "$out" && return 0
  SIFT_P_ERRKIND=bad_output; SIFT_P_ERRMSG="no JSON in response"
  return 2
}
