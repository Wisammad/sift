#!/usr/bin/env bash
# cursor.sh — Cursor CLI adapter (Cursor subscription auth).
#
# Best-effort: cursor-agent has no schema flag, so the output contract is
# enforced by the prompt and repaired by findings_extract. Install with:
#   curl https://cursor.com/install -fsS | bash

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
  # `cursor-agent status` exits 0 even when signed out, so the exit code says
  # nothing — read what it actually printed.
  #
  # But empty output is NOT "signed out". It used to share a branch with the real
  # signed-out strings, so a single status call that printed nothing refused the
  # review with "run: cursor-agent login" while the account was signed in the
  # whole time — which is what took down #1875 and #1910 on 2026-09-10, and it
  # named the one thing that was not wrong. Retry first; if it still says nothing,
  # report that we could not tell instead of prescribing a login.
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

# provider_cursor_newest <bin> <family> <suffix> — the highest version this cursor-agent lists
# (`cursor-agent models`) of [cursor-]<family>-<version><suffix>, e.g. `grok -high-fast` gives
# grok-4.7-high-fast; empty when it lists none. With no model in the config the review uses
# the newest Grok fast, and the newest Composer only once that is out of usage (owner,
# 2026-12-03). Cursor's own default, `auto`, picks for cost rather than for reading code,
# and a model id written into Sift went stale (cursor-grok-4.6-high).
# Listing is a CLI run like a review: under the same hour limit, and a failed listing is
# its exit code, never read as "none listed".
provider_cursor_newest() {
  local list rc=0
  list="$(mktemp)"
  "$1" models </dev/null > "$list" 2>/dev/null & sift_wait_limited $! || rc=$?
  [ "$rc" = 0 ] && sed -n "s/^\\(\\(cursor-\\)\\{0,1\\}$2-\\([0-9][0-9.]*\\)$3\\) - .*/\\3 \\1/p" "$list" \
    | sort -t. -k1,1n -k2,2n | tail -1 | cut -d' ' -f2
  rm -f "$list"
  return "$rc"
}

# provider_cursor_errtext <raw> <rc> — why a run failed: stderr, else the JSON error on stdout.
provider_cursor_errtext() {
  local m
  m="$(head -c 300 "$1/stderr.txt" 2>/dev/null)"
  [ -z "$m" ] && m="$(jq -rs '[.[]? | (.error.message // .message // empty)] | last // empty' "$1/stdout.json" 2>/dev/null)"
  # Both streams empty is itself the finding. It used to classify as "other"
  # with an empty message, which the caller rendered as the placeholder
  # "review failed" -- a reviewer that vanished, described as nothing at all.
  printf '%s' "${m:-cursor-agent exited $2 with no output on stdout or stderr}"
}

# provider_cursor_invoke <bin> <dir> <prompt> <raw> [model]
# One `cursor-agent -p` call. Split out so the caller can make it twice — see
# the model fallback below.
provider_cursor_invoke() {
  local bin="$1" dir="$2" pf="$3" raw="$4" model="${5:-}" rc=0
  # cursor-agent refuses to run in an untrusted directory and asks interactively,
  # which never completes under launchd, so --trust trusts the scratch clone.
  # --mode ask is its read-only mode: it reads the checkout but cannot edit it or run
  # commands. --force ("allow commands") handed a model reading the PR a shell.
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

  # A model id this cursor-agent build does not know is a hard, immediate refusal
  # ("Cannot use this model: X. Available models: ..."), not a review that failed.
  # Sift names a model by default now, so an older CLI than the one that
  # default was chosen against would otherwise fail every review it is asked for
  # with an opaque provider error. Fall back to the CLI's own pick and say so,
  # rather than reviewing nothing at all.
  if [ "$rc" != "0" ] && [ -n "$model" ] \
     && grep -qi 'cannot use this model' "$raw/stderr.txt" 2>/dev/null; then
    log "  cursor-agent does not know '$model' — retrying with its own default model"
    model=""; rc=0
    provider_cursor_invoke "$bin" "$dir" "$pf" "$raw" "" || rc=$?
  fi

  # The Grok it picked is out of usage: once more on the newest Composer. A model set in the
  # config is left as set. Only the out-of-usage words count: a bare 429 can be a timestamp.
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
  case "$rc" in 124|125) return "$rc" ;; esac   # the hour or a usage limit stopped it; sift_wait_limited set the reason
  SIFT_P_MODEL="${model:-cursor-auto}"
  SIFT_P_COST_KNOWN=false; SIFT_P_COST_USD=0
  SIFT_P_TOKENS_IN=0; SIFT_P_TOKENS_OUT=0; SIFT_P_TURNS=0

  if [ "$rc" != "0" ]; then
    local cu_msg; cu_msg="$(provider_cursor_errtext "$raw" "$rc")"
    SIFT_P_ERRKIND="$(provider_classify_error "$cu_msg")"
    SIFT_P_ERRMSG="$(printf '%s' "$cu_msg" | head -c 300)"
    return 1
  fi

  # Unknown envelope shape: try the common text fields, then the raw stdout.
  jq -r '(.result // .response // .text // .message // empty)' "$raw/stdout.json" \
    > "$raw/last.txt" 2>/dev/null
  [ -s "$raw/last.txt" ] || cp "$raw/stdout.json" "$raw/last.txt" 2>/dev/null

  findings_extract "$raw/last.txt" "$out" && return 0
  SIFT_P_ERRKIND=bad_output; SIFT_P_ERRMSG="no JSON in response"
  return 2
}
