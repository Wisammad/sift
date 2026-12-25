#!/usr/bin/env bash

provider_cursor_bin() {
  local b; b="$(cfg_get '.providers.cursor.bin' '')"
  [ -n "$b" ] && [ -x "$b" ] && { printf '%s' "$b"; return 0; }
  b="$(command -v cursor-agent 2>/dev/null)"
  [ -n "$b" ] && { printf '%s' "$b"; return 0; }
  for b in "$HOME/.local/bin/cursor-agent" "/opt/homebrew/bin/cursor-agent" "$HOME/.cursor/bin/cursor-agent"; do
    [ -x "$b" ] && { printf '%s' "$b"; return 0; }
  done
  return 1
}

provider_cursor_probe() {
  local bin ver authed=false
  bin="$(provider_cursor_bin || true)"
  if [ -z "$bin" ]; then
    jq -nc '{name:"cursor",available:false,authed:false,
             note:"not installed — curl https://cursor.com/install -fsS | bash"}'
    return 0
  fi
  ver="$("$bin" --version 2>/dev/null | head -1)"
  local st="" i=0 unknown=false
  while [ "$i" -lt 3 ]; do
    st="$("$bin" status 2>/dev/null)"
    [ -n "$st" ] && break
    i=$((i + 1)); [ "$i" -lt 3 ] && sleep 1
  done
  case "$(lc "$st")" in
    *"not logged in"*|*"not authenticated"*|*"no active"*) authed=false ;;
    "") authed=false; unknown=true ;;
    *) authed=true ;;
  esac
  jq -nc --arg bin "$bin" --arg ver "$ver" --argjson authed "$authed" --argjson unknown "$unknown" \
    '{name:"cursor", available:true, authed:$authed, authMode:"cursor", version:$ver,
      costKnown:false, schemaMode:"prompt-only", bin:$bin,
      note:(if $authed then ""
            elif $unknown then "cursor-agent status said nothing three times — could not tell if it is signed in"
            else "run: cursor-agent login" end)}'
}

provider_cursor_newest() {
  local list rc=0
  list="$(mktemp)"
  "$1" models </dev/null > "$list" 2>/dev/null & sift_wait_limited $! || rc=$?
  [ "$rc" = 0 ] && sed -n "s/^\\(\\(cursor-\\)\\{0,1\\}$2-\\([0-9][0-9.]*\\)$3\\) - .*/\\3 \\1/p" "$list" \
    | sort -t ' ' -k1,1V | tail -1 | cut -d' ' -f2
  rm -f "$list"
  return "$rc"
}

provider_cursor_errtext() {
  local m
  m="$(head -c 300 "$1/stderr.txt" 2>/dev/null)"
  [ -z "$m" ] && m="$(jq -rs '[.[]? | (.error.message // .message // empty)] | last // empty' "$1/stdout.json" 2>/dev/null)"
  printf '%s' "${m:-cursor-agent exited $2 with no output on stdout or stderr}"
}

provider_cursor_invoke() {
  local bin="$1" dir="$2" pf="$3" raw="$4" model="${5:-}" rc=0
  set -- -p --output-format json --mode ask --trust
  [ -n "$model" ] && set -- "$@" --model "$model"

  ( cd "$dir" 2>/dev/null || exit 1
    "$bin" "$@" \
      > "$raw/stdout.json" 2> "$raw/stderr.txt" < "$pf"
  ) & sift_wait_limited $! "$raw/stderr.txt" || rc=$?
  return "$rc"
}

provider_cursor_review() {
  local pf="$1" dir="$2" schema="$3" out="$4" raw="$5"
  local bin model t0 rc=0 picked="" fallback
  bin="$(provider_cursor_bin)" || { SIFT_P_ERRKIND=other; SIFT_P_ERRMSG="cursor-agent not found"; return 1; }
  model="${SIFT_MODEL_OVERRIDE:-$(cfg_get '.providers.cursor.model' '')}"
  if [ -z "$model" ]; then
    model="$(provider_cursor_newest "$bin" grok -high-fast)" \
      || { rc=$?; SIFT_P_ERRKIND=other; SIFT_P_ERRMSG="could not list cursor-agent models (exit $rc)"; return 1; }
    picked="$model"
    [ -n "$model" ] || log "  cursor-agent lists no Grok fast model — reviewing with its own default"
  fi
  t0="$(now_epoch)"

  provider_cursor_invoke "$bin" "$dir" "$pf" "$raw" "$model" || rc=$?

  if [ "$rc" != "0" ] && [ -n "$model" ] \
     && grep -qi 'cannot use this model' "$raw/stderr.txt" 2>/dev/null; then
    log "  cursor-agent does not know '$model' — retrying with its own default model"
    model=""; rc=0
    provider_cursor_invoke "$bin" "$dir" "$pf" "$raw" "" || rc=$?
  fi

  if [ -n "$picked" ] && [ "$model" = "$picked" ] && [ "$rc" != 0 ] \
     && { [ "$rc" = 125 ] || provider_cursor_errtext "$raw" "$rc" | grep -Eqi "$SIFT_QUOTA_WORDS"; }; then
    fallback="$(provider_cursor_newest "$bin" composer '')" || fallback=""
    if [ -n "$fallback" ]; then
      log "  cursor: $model is out of usage — reviewing with $fallback"
      model="$fallback"; rc=0
      provider_cursor_invoke "$bin" "$dir" "$pf" "$raw" "$model" || rc=$?
    fi
  fi

  SIFT_P_DURATION_MS=$(( ($(now_epoch) - t0) * 1000 ))
  case "$rc" in 124|125) return "$rc" ;; esac
  SIFT_P_MODEL="${model:-cursor-auto}"
  SIFT_P_COST_KNOWN=false; SIFT_P_COST_USD=0
  SIFT_P_TOKENS_IN=0; SIFT_P_TOKENS_OUT=0; SIFT_P_TURNS=0

  if [ "$rc" != "0" ]; then
    local cu_msg; cu_msg="$(provider_cursor_errtext "$raw" "$rc")"
    SIFT_P_ERRKIND="$(provider_classify_error "$cu_msg")"
    SIFT_P_ERRMSG="$(printf '%s' "$cu_msg" | head -c 300)"
    return 1
  fi

  jq -r '(.result // .response // .text // .message // empty)' "$raw/stdout.json" \
    > "$raw/last.txt" 2>/dev/null
  [ -s "$raw/last.txt" ] || cp "$raw/stdout.json" "$raw/last.txt" 2>/dev/null

  findings_extract "$raw/last.txt" "$out" && return 0
  SIFT_P_ERRKIND=bad_output; SIFT_P_ERRMSG="no JSON in response"
  return 2
}
