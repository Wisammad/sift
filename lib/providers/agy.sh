#!/usr/bin/env bash

provider_agy_bin() {
  provider_find_bin agy agy "$HOME/.local/bin/agy" "/opt/homebrew/bin/agy" "/usr/local/bin/agy"
}

_agy_run_bounded() {
  local secs="$1" out="$2" tmpdir; shift 2
  tmpdir="${RUNTMP:-/tmp}"
  [ -d "$tmpdir" ] || tmpdir="${TMPDIR:-/tmp}"
  ( unset $SIFT_SCRUB_VARS; "$@" ) > "$out" 2>&1 &
  RUNTMP="$tmpdir" SIFT_REVIEWER_LIMIT_SECS="$secs" sift_wait_limited $!
}

provider_agy_probe() {
  local bin ver="" st="" rc=1 i=0 authed=false note="" tmp tmpdir to="${SIFT_AGY_PROBE_TIMEOUT_SECS:-10}"
  bin="$(provider_agy_bin || true)"
  if [ -z "$bin" ]; then
    jq -nc '{name:"agy",available:false,authed:false,
             note:"not installed — curl -fsSL https://antigravity.google/cli/install.sh | bash"}'
    return 0
  fi
  tmpdir="${RUNTMP:-/tmp}"
  [ -d "$tmpdir" ] || tmpdir="${TMPDIR:-/tmp}"
  tmp="$(mktemp "$tmpdir/sift-agy-probe.XXXXXX" 2>/dev/null || true)"
  if [ -z "$tmp" ]; then
    jq -nc --arg bin "$bin" \
      '{name:"agy",available:true,authed:false,authMode:"google",version:"",
        costKnown:false,schemaMode:"native",bin:$bin,note:"could not create temp file for agy probe"}'
    return 0
  fi
  if _agy_run_bounded "$to" "$tmp" "$bin" --version; then
    ver="$(head -1 "$tmp" 2>/dev/null)"
  fi
  while [ "$i" -lt 3 ]; do
    rc=0
    _agy_run_bounded "$to" "$tmp" "$bin" login --status || rc=$?
    st="$(cat "$tmp" 2>/dev/null)"
    [ "$rc" = 0 ] || [ "$rc" = 124 ] || [ -n "$st" ] && break
    i=$((i + 1)); [ "$i" -lt 3 ] && sleep 1
  done
  rm -f "$tmp"
  if [ "$rc" = 0 ]; then
    authed=true
  elif [ "$rc" = 124 ]; then
    note="agy login --status timed out after ${to}s"
  elif [ -z "$st" ]; then
    note="agy login --status said nothing three times — could not tell if it is signed in"
  elif printf '%s' "$st" | grep -Eiq 'not signed in|not logged in|run .*agy login'; then
    note="run: agy login --no-browser"
  else
    note="$(printf '%s' "$st" | tr '\r\n' '  ' | head -c 200)"
  fi
  jq -nc --arg bin "$bin" --arg ver "$ver" --argjson authed "$authed" --arg note "$note" \
    '{name:"agy", available:true, authed:$authed, authMode:"google", version:$ver,
      costKnown:false, schemaMode:"native", bin:$bin, note:$note}'
}

provider_agy_review() {
  local pf="$1" dir="$2" schema="$3" out="$4" raw="$5"
  local bin model t0 rc=0 deny
  bin="$(provider_agy_bin)" || { SIFT_P_ERRKIND=other; SIFT_P_ERRMSG="agy not found"; return 1; }
  model="${SIFT_MODEL_OVERRIDE:-$(cfg_get '.providers.agy.model' '')}"
  model="${model:-$SIFT_AGY_DEFAULT_MODEL}"
  # Override global turbo settings so reads stay inside the workspace and mutations stay blocked.
  deny='{"toolPermission":"request-review","allowNonWorkspaceAccess":false,"agentMode":"accept-edits","permissions":{"deny":["write_file(*)","command(*)","mcp(*)","read_url(*)","execute_url(*)"]}}'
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
      --print-timeout "${SIFT_REVIEWER_LIMIT_SECS}s"
  ) > "$raw/stdout.jsonl" 2> "$raw/stderr.txt" < "$raw/input.jsonl" &
  sift_wait_limited $! "$raw/stderr.txt" "$raw/stdout.jsonl" || rc=$?

  SIFT_P_DURATION_MS=$(( ($(now_epoch) - t0) * 1000 ))
  case "$rc" in 124|125) return "$rc" ;; esac
  SIFT_P_MODEL="$model"
  SIFT_P_COST_KNOWN=false
  SIFT_P_COST_USD=0

  jq -Rsc 'split("\n") | map(fromjson? | select(type == "object")) | ([.[] | select(.event == "result") | .result | select(type == "object")] | last) // (last // {})' \
    "$raw/stdout.jsonl" > "$raw/result.json" 2>/dev/null || printf '{}' > "$raw/result.json"

  SIFT_P_TOKENS_IN="$(jq -r '.usage.input_tokens // 0' "$raw/result.json" 2>/dev/null)"
  SIFT_P_TOKENS_OUT="$(jq -r '.usage.output_tokens // 0' "$raw/result.json" 2>/dev/null)"
  SIFT_P_TURNS="$(jq -r '.num_turns // 0' "$raw/result.json" 2>/dev/null)"

  local status agy_msg
  status="$(jq -r '.status // ""' "$raw/result.json" 2>/dev/null)"
  if [ "$rc" = "0" ] && [ -z "$status" ]; then
    SIFT_P_ERRKIND=bad_output; SIFT_P_ERRMSG="malformed JSON from agy"
    return 2
  fi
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
