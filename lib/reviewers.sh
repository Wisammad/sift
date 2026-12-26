#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/providers.sh"

reviewer_label() {
  case "$1" in claude) printf 'Claude' ;; codex) printf 'OpenAI Codex' ;;
    cursor) printf 'Cursor' ;; opencode) printf 'OpenCode' ;; agy) printf 'Gemini' ;; *) printf '%s' "$1" ;; esac
}

reviewers_plan() {
  local evidence="$1" out="$2" p pattern n one
  local best="" best_n=0 signal="" sigs='[]'

  for p in $SIFT_PROVIDERS; do
    case "$p" in
      claude) pattern='co-authored-by:.*(claude|anthropic)|noreply@anthropic\.com|generated (with|by).*claude|claude code' ;;
      codex)  pattern='co-authored-by:.*(codex|openai)|noreply@openai\.com|generated (with|by).*codex|written by codex' ;;
      cursor) pattern='co-authored-by:.*cursor|cursor(agent)?@|generated (with|by).*cursor|made with cursor' ;;
      opencode) pattern='co-authored-by:.*opencode|generated (with|by).*opencode|opencode\.ai' ;;
      agy)      pattern='co-authored-by:.*((^|[^[:alpha:]])(agy|gemini)([^[:alpha:]]|$)|antigravity|antigravity\.google)|generated (with|by).*((^|[^[:alpha:]])(agy|gemini)([^[:alpha:]]|$)|antigravity)' ;;
    esac
    n="$(grep -Eic "$pattern" "$evidence" 2>/dev/null || true)"; n="${n:-0}"
    if [ "$n" -gt 0 ]; then
      one="$(grep -Ei "$pattern" "$evidence" 2>/dev/null | head -1 | tr -d '\000-\037`' | cut -c 1-180)"
      sigs="$(printf '%s' "$sigs" | jq -c --arg p "$p" --arg l "$(reviewer_label "$p")" \
        --argjson n "$n" --arg s "$one" '. + [{provider:$p,label:$l,matches:$n,signal:$s}]')"
      if [ "$n" -gt "$best_n" ]; then best="$p"; best_n="$n"; signal="$one"; fi
    fi
  done

  local only="${SIFT_ONLY_REVIEWER:-}" reviewers
  reviewers="${only:-$(reviewers_available)}"

  local list='[]' override label
  for p in $reviewers; do
    override=""
    [ "$p" = claude ] && [ "$sigs" = '[]' ] && override=opus
    label="$(reviewer_label "$p")"
    [ "$p" = claude ] && [ "$override" = opus ] && label='Claude Opus'
    list="$(printf '%s' "$list" | jq -c --arg p "$p" --arg l "$label" --arg o "$override" \
      '. + [{provider:$p,label:$l,modelOverride:$o}]')"
  done

  jq -n --arg p "$best" --arg l "$(reviewer_label "$best")" --arg s "$signal" \
    --argjson n "$best_n" --argjson reviewers "$list" \
    --argjson contributors "$sigs" --arg note "${only:+$(reviewer_label "$only") was asked to review alone.}" \
    '{contributor:{detected:($p != ""),provider:$p,label:$l,matches:$n,signal:$s},
      contributors:$contributors, note:$note, reviewers:$reviewers}' > "$out"
}

reviewer_run_one() {
  local provider="$1" override="$2" prompt="$3" dir="$4" work="$5"
  local raw="$work/raw-$provider" out="$work/norm-$provider.json" meta="$work/meta-$provider.json"
  mkdir -p "$raw"

  local probe; probe="$("provider_${provider}_probe" 2>/dev/null)"
  if [ "$(printf '%s' "$probe" | jq -r '.available and .authed')" != true ]; then
    jq -n --arg p "$provider" --arg e "$(printf '%s' "$probe" | jq -r '.note // "provider unavailable"')" \
      '{provider:$p,ok:false,error:$e}' > "$meta"
    return 1
  fi

  if [ -n "$override" ]; then export SIFT_MODEL_OVERRIDE="$override"
  else unset SIFT_MODEL_OVERRIDE
  fi
  local t0; t0="$(now_epoch)"
  if findings_run "$provider" "$prompt" "$dir" "$out" "$raw"; then
    jq -n --arg p "$provider" --arg m "${SIFT_P_MODEL:-$provider}" \
      --argjson cost "${SIFT_P_COST_USD:-0}" --argjson ms "$(( ($(now_epoch) - t0) * 1000 ))" \
      '{provider:$p,ok:true,model:$m,costUsd:$cost,durationMs:$ms}' > "$meta"
    return 0
  fi
  jq -n --arg p "$provider" --arg e "${SIFT_P_ERRMSG:-review failed}" \
    --arg k "${SIFT_P_ERRKIND:-other}" --argjson ms "$(( ($(now_epoch) - t0) * 1000 ))" \
    '{provider:$p,ok:false,kind:$k,error:$e,durationMs:$ms}' > "$meta"
  return 1
}

reviewers_timings() {
  jq -rs 'def why: (.error // "" | gsub("\\s+"; " ") | if length > 80 then .[0:80] + "…" else . end);
    map("\(.provider) \(if .durationMs then "\(.durationMs / 1000 | floor)s" else "not run" end) \(if .ok then "ok" else "\(if .kind == "quota" then "skipped" else "failed" end)\(why | if . == "" then "" else " (" + . + ")" end)" end)") | join(", ")' "$1"/meta-*.json
}

reviewer_scrub() {
  local f d
  for f in .mcp.json .claude .cursor .codex .opencode opencode.json opencode.jsonc .gemini; do
    rm -rf "${1:?}/$f" || return 1
  done
  for d in .agents .agent _agents _agent; do
    if [ -L "${1:?}/$d" ]; then rm -f "${1:?}/$d" || return 1; continue; fi
    [ -d "${1:?}/$d" ] || continue
    rm -rf "${1:?}/$d/hooks.json" "${1:?}/$d/mcp_config.json" "${1:?}/$d/agents" "${1:?}/$d/agents.json" "${1:?}/$d"/[Pp][Ll][Uu][Gg][Ii][Nn][Ss]* || return 1
  done
}

reviewer_checkout() {
  local source="$1" dest="$2" sha="${3:-}"
  mkdir -p "$dest"
  if git -C "$source" rev-parse --git-dir >/dev/null 2>&1; then
    [ -n "$sha" ] || sha="$(git -C "$source" rev-parse HEAD 2>/dev/null)"
    rmdir "$dest" 2>/dev/null || true
    git clone --quiet --shared --no-checkout "$source" "$dest" >/dev/null 2>&1 \
      && git -C "$dest" checkout --quiet --detach "$sha" >/dev/null 2>&1 \
      && reviewer_scrub "$dest" && return 0
    return 1
  fi
  mkdir -p "$dest"
}

reviewer_stage() {
  reviewer_checkout "$2" "$3/repo-$1" && return 0
  jq -n --arg p "$1" '{provider:$p,ok:false,kind:"checkout",error:"could not stage a working copy"}' > "$3/meta-$1.json"
  return 1
}

reviewers_available() {
  local p probe avail=""
  for p in $SIFT_PROVIDERS; do
    command -v "provider_${p}_probe" >/dev/null 2>&1 || continue
    probe="$("provider_${p}_probe" 2>/dev/null)"
    [ "$(printf '%s' "$probe" | jq -r '.available and .authed' 2>/dev/null)" = true ] \
      && avail="${avail:+$avail }$p"
  done
  printf '%s' "$avail"
}

reviewers_run() {
  local plan="$1" prompt="$2" dir="$3" work="$4" p override pid
  local jobs="$work/reviewer-jobs"
  if [ "$(jq '.reviewers | length' "$plan")" = 0 ]; then
    echo '{"provider":"sift","ok":false,"error":"no reviewer is ready on this machine"}' > "$work/meta-none.json"
    return 1
  fi
  : > "$jobs"
  while IFS="$(printf '\t')" read -r p override; do
    [ -n "$p" ] || continue
    local reviewer_dir="$work/repo-$p"
    if ! reviewer_stage "$p" "$dir" "$work"; then
      continue
    fi
    reviewer_run_one "$p" "$override" "$prompt" "$reviewer_dir" "$work" &
    pid=$!
    printf '%s\t%s\n' "$p" "$pid" >> "$jobs"
  done <<EOF
$(jq -r '.reviewers[] | [.provider,.modelOverride] | @tsv' "$plan")
EOF

  local ok=0 failed=0
  while IFS="$(printf '\t')" read -r p pid; do
    if wait "$pid"; then ok=$((ok + 1)); else failed=$((failed + 1)); fi
  done < "$jobs"

  [ "$ok" -gt 0 ] && [ "$failed" -gt 0 ] \
    && log "  $failed reviewer(s) failed; continuing with the $ok that finished"
  [ "$ok" -gt 0 ]
}

reviewers_merge() {
  local plan="$1" work="$2" out="$3" final="$4" p ok_any=false
  local merged="$work/merged-stage.json"
  jq '. + {results:[]}' "$plan" > "$final"
  printf '{"schema_version":1,"summary":"","suggested_verdict":"comment","intent_notes":[],"idea_notes":[],"lint_note":null,"findings":[],"fixed_prior":[]}' > "$merged"

  local meta norm ok
  for p in $(jq -r '.reviewers[].provider' "$plan"); do
    meta="$work/meta-$p.json"; norm="$work/norm-$p.json"; ok=false
    [ -s "$meta" ] || jq -n --arg p "$p" \
      '{provider:$p,ok:false,error:"reviewer never reported"}' > "$meta"
    [ "$(jq -r '.ok // false' "$meta" 2>/dev/null)" = true ] && [ -s "$norm" ] && ok=true

    jq --slurpfile m "$meta" --arg p "$p" '
      .reviewers |= map(if .provider == $p then . + {
        model:($m[0].model // $p), costUsd:($m[0].costUsd // 0), durationMs:($m[0].durationMs // 0),
        ok:($m[0].ok // false), error:($m[0].error // "")
      } else . end)
      | .results += [$m[0]]' "$final" > "$final.next" && mv "$final.next" "$final"

    [ "$ok" = true ] || continue
    ok_any=true
    jq --slurpfile r "$norm" --slurpfile m "$meta" --slurpfile pl "$plan" --arg p "$p" '
      .summary += (if .summary == "" then "" else "\n\n" end)
        + "#### " + ($p | ascii_upcase)
        + (if any($pl[0].contributors[]?; .provider == $p) then " — review" else " — independent review" end)
        + "\n\n" + ($r[0].summary // "")
      | .findings += [ $r[0].findings[]? + {reviewer:$p, reviewerModel:($m[0].model // $p)} ]
      | .intent_notes += [($r[0].intent_note // empty) + {reviewer:$p}]
      | .idea_notes += [($r[0].idea_note // empty) + {reviewer:$p}]
      | .lint_note = (.lint_note // $r[0].lint_note)
      | .fixed_prior = (.fixed_prior + ($r[0].fixed_prior // []) | unique)
    ' "$merged" > "$merged.next" && mv "$merged.next" "$merged"
  done

  [ "$ok_any" = true ] || { log "  no reviewer produced a usable review"; return 1; }
  jq --arg only "${SIFT_ONLY_REVIEWER:-}" '
    [.reviewers[] | select(.ok) | .provider] as $ran
    | [.contributors[]? | select(.provider as $p | $ran | index($p)) | .label] as $own
    | .alone = ($only == "" and ($ran | length) < 2)
    | .note = ([.note // "",
        if $own == [] then "" else ($own | join(" and ")) + " helped write this PR and reviewed it in a new session." end,
        if .alone then "Only one reviewer answered and two are needed, so this review is not finished." else "" end]
      | map(select(. != "")) | join(" "))' "$final" > "$final.next" && mv "$final.next" "$final" || return 1

  jq '
    def rank: {P0:0,P1:1,P2:2}[.] // 9;
    def posn:
      [ (.path // "repo"),
        (.side // "RIGHT"),
        (if (.line // 0) > 0 then (.line | tostring)
         else "t/" + (.title | ascii_downcase) end) ];
    def key: if .kind == "yap" then [(.path // "repo"), "yap"] else posn + ["-"] end;
    ( [ .findings
        | group_by([.reviewer] + key)
        | .[]
        | to_entries[] | .value + {_slot: .key} ]
    ) as $slotted
    | .findings = (
      $slotted | group_by(key + (if .kind == "yap" then [] else [._slot] end)) | map(
        sort_by([(.severity | rank), ((.line // 0) == 0), (.line // 0)])
        | (.[0].line // 0) as $at
        | map(if .kind == "yap" and (.line // 0) > 0 and .line != $at then .body = "`\(.path):\(if (.start_line // .line) < .line then "\(.start_line)-" else "" end)\(.line)` " + .body else . end) as $g
        | ($g | map(.reviewer) | unique) as $who
        | $g[0] + {
            reviewers: ($g | map({provider:.reviewer,model:.reviewerModel}) | unique_by(.provider)),
            body: (if ($who | length) <= 1 then ($g | map(.body) | join("\n\n"))
                   else ($g | map("**" + (.reviewer|ascii_upcase) + ":** " + .body) | join("\n\n")) end)
          }
        | del(.reviewer,.reviewerModel,._slot)
      ) | sort_by([(.severity | rank), (.kind == "yap")])
    )
    | .intent_note = (
        if (.intent_notes|length) == 0 then null else
          .intent_notes as $notes
          | {issue: ($notes | map(.issue // "") | map(select(. != "")) | first // ""),
             verdict: ($notes | map(.verdict // "unknown")
               | sort_by({diverges:0,partial:1,unknown:2,fulfils:3,no_ticket:4}[.] // 5) | first),
             body: ($notes | map("**" + (.reviewer|ascii_upcase) + ":** " + (.body // "")) | join("\n\n"))}
        end)
    | .idea_note = (
        if (.idea_notes|length) == 0 then null else
          .idea_notes as $notes
          | {verdict: ($notes | map(.verdict) | sort_by({against:0,drifting:1,aligned:2}[.] // 3) | first),
             body: ($notes | map("**" + (.reviewer|ascii_upcase) + ":** " + (.body // "")) | join("\n\n"))}
        end)
    | del(.intent_notes, .idea_notes)
  ' "$merged" > "$out"
}
