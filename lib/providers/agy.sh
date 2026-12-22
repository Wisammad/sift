#!/usr/bin/env bash

provider_agy_bin() {
  local b; b="$(cfg_get '.providers.agy.bin' '')"
  [ -n "$b" ] && [ -x "$b" ] && { printf '%s' "$b"; return 0; }
  b="$(command -v agy 2>/dev/null)"
  [ -n "$b" ] && { printf '%s' "$b"; return 0; }
  for b in "$HOME/.local/bin/agy" "/opt/homebrew/bin/agy" "/usr/local/bin/agy"; do
    [ -x "$b" ] && { printf '%s' "$b"; return 0; }
  done
  return 1
}

provider_agy_probe() {
  local bin ver st="" rc=1 i=0 authed=false unknown=false
  bin="$(provider_agy_bin || true)"
  if [ -z "$bin" ]; then
    jq -nc '{name:"agy",available:false,authed:false,
             note:"not installed — curl -fsSL https://antigravity.google/cli/install.sh | bash"}'
    return 0
  fi
  ver="$("$bin" --version 2>/dev/null | head -1)"
  while [ "$i" -lt 3 ]; do
    st="$("$bin" login --status 2>&1)"; rc=$?
    [ "$rc" = 0 ] || [ -n "$st" ] && break
    i=$((i + 1)); [ "$i" -lt 3 ] && sleep 1
  done
  if [ "$rc" = 0 ]; then
    authed=true
  elif [ -z "$st" ]; then
    unknown=true
  fi
  jq -nc --arg bin "$bin" --arg ver "$ver" --argjson authed "$authed" --argjson unknown "$unknown" \
    '{name:"agy", available:true, authed:$authed, authMode:"google", version:$ver,
      costKnown:false, schemaMode:"native", bin:$bin,
      note:(if $authed then ""
            elif $unknown then "agy login --status said nothing three times — could not tell if it is signed in"
            else "run: agy login --no-browser" end)}'
}

provider_agy_review() {
  local pf="$1" dir="$2" schema="$3" out="$4" raw="$5"
  local bin model t0 rc=0 deny
  bin="$(provider_agy_bin)" || { SIFT_P_ERRKIND=other; SIFT_P_ERRMSG="agy not found"; return 1; }
  model="${SIFT_MODEL_OVERRIDE:-$(cfg_get '.providers.agy.model' 'gemini-4-neon-high')}"
  # Print mode is not read-only by default; deny everything except workspace reads.
  deny='{"permissions":{"deny":["write_file(*)","command(*)","mcp(*)","read_url(*)","execute_url(*)"]}}'
  t0="$(now_epoch)"

  # -p takes the prompt as a flag value (128 KiB argv cap on Linux); stream-json reads stdin.
  jq -Rsc '{event:"user",message:{content:.}}' "$pf" > "$raw/input.jsonl" \
    || { SIFT_P_ERRKIND=other; SIFT_P_ERRMSG="could not encode prompt for agy"; return 1; }

  ( cd "$dir" 2>/dev/null || exit 1
    "$bin" --no-server \
      --input-format stream-json \
      --output-format stream-json \
      --json-schema "$schema" \
      --disable-slash-commands \
      --model "$model" \
      --settings "$deny" \
      --print-timeout "${SIFT_REVIEWER_LIMIT_SECS}s" \
      > "$raw/stdout.jsonl" 2> "$raw/stderr.txt" < "$raw/input.jsonl"
  ) & sift_wait_limited $! "$raw/stderr.txt" || rc=$?

  SIFT_P_DURATION_MS=$(( ($(now_epoch) - t0) * 1000 ))
  case "$rc" in 124|125) return "$rc" ;; esac
  SIFT_P_MODEL="$model"
  SIFT_P_COST_KNOWN=false
  SIFT_P_COST_USD=0

  jq -cs '([.[]? | select(.event == "result") | .result] | last) // (last // {})' \
    "$raw/stdout.jsonl" > "$raw/result.json" 2>/dev/null || printf '{}' > "$raw/result.json"

  SIFT_P_TOKENS_IN="$(jq -r '.usage.input_tokens // 0' "$raw/result.json" 2>/dev/null)"
  SIFT_P_TOKENS_OUT="$(jq -r '.usage.output_tokens // 0' "$raw/result.json" 2>/dev/null)"
  SIFT_P_TURNS="$(jq -r '.num_turns // 0' "$raw/result.json" 2>/dev/null)"

  local status agy_msg
  status="$(jq -r '.status // ""' "$raw/result.json" 2>/dev/null)"
  if [ "$rc" != "0" ] || [ "$status" != "SUCCESS" ]; then
    agy_msg="$(jq -r '.error // empty' "$raw/result.json" 2>/dev/null)"
    [ -z "$agy_msg" ] && agy_msg="$(head -c 300 "$raw/stderr.txt" 2>/dev/null)"
    [ -z "$agy_msg" ] && agy_msg="agy exited $rc (status: ${status:-none})"
    SIFT_P_ERRKIND="$(provider_classify_error "$agy_msg")"
    SIFT_P_ERRMSG="$(printf '%s' "$agy_msg" | head -c 300)"
    return 1
  fi

  if jq -e '.structured_output | type == "object"' "$raw/result.json" >/dev/null 2>&1; then
    jq '.structured_output' "$raw/result.json" > "$out"
    return 0
  fi
  jq -r '.response // ""' "$raw/result.json" > "$raw/last.txt" 2>/dev/null
  findings_extract "$raw/last.txt" "$out" && return 0
  SIFT_P_ERRKIND=bad_output; SIFT_P_ERRMSG="no JSON in response"
  return 2
}
