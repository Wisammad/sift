#!/usr/bin/env bash
# render.sh — Sift's voice.
#
# These reviews post from a HUMAN's GitHub account (subscription CLIs have no bot
# identity), so every artifact has to work hard to not be mistaken for that
# person's own review:
#   1. it opens as Sift, naming the model that wrote it
#   2. it closes by naming the account and explicitly disclaiming it
#   3. it never uses first person about the code
# The hidden marker on each artifact is what makes re-runs idempotent.

# The icon (served from this public repo) and a badge act as the avatar: shields.io is
# already how the other bots on these PRs identify.
sift_badge() {
  printf '%s ![%s](https://img.shields.io/badge/%s-%s-3b6fb6?style=flat-square&labelColor=1c2b4a)' \
    "$SIFT_ICON_IMG" "$SIFT_SHORT" \
    "$(printf '%s' "$SIFT_SHORT" | sed 's/ /%20/g')" \
    "$(printf '%s' "${1:-automated review}" | sed 's/ /%20/g')"
}

sift_footer() {
  local login="$1" extra="${2:-}"
  printf '<sub>posted automatically by **%s** running on @%s'"'"'s machine — this is **not** a human review from @%s. advisory only: it neither approves nor blocks. re-runs on every push.%s</sub>' \
    "$SIFT_SHORT" "$login" "$login" "${extra:+ $extra}"
}

# render_marker <type> <json-object>
render_marker() { printf '<!-- %s:%s %s -->' "$SIFT_MARKER_NS" "$1" "$(printf '%s' "$2" | jq -c .)"; }

# render_counts <findings.json> [badges] — "1 P0 · 2 P1", or with `badges` the badge images.
render_counts() {
  local out imgs='{}'
  [ "${2:-}" = badges ] && imgs="$(jq -nc --arg a "$(sift_priority_img P0)" --arg b "$(sift_priority_img P1)" \
    --arg c "$(sift_priority_img P2)" '{P0:$a,P1:$b,P2:$c}')"
  out="$(jq -r --argjson imgs "$imgs" -f "$SHARE_DIR/jq/counts.jq" "$1" 2>/dev/null)"
  # Never return empty: this goes straight into the review body, and a silent
  # failure here once shipped a literal "****" to a real pull request.
  if [ -n "$out" ]; then printf '%s' "$out"; else printf 'findings below'; fi
}

# render_inline_body <finding-json> <provider> <model> <pr> <head>
render_inline_body() {
  local f="$1" provider="$2" model="$3" pr="$4" head="$5"
  local sev kind tag="" title body sug marker agents
  sev="$(printf '%s'   "$f" | jq -r '.severity')"
  kind="$(printf '%s'  "$f" | jq -r '.kind')"
  title="$(printf '%s' "$f" | jq -r '.title')"
  body="$(printf '%s'  "$f" | jq -r '.body')"
  sug="$(printf '%s'   "$f" | jq -r '.suggestion // ""')"

  agents="$(printf '%s' "$f" | jq -c '.reviewers // []' 2>/dev/null)"
  marker="$(render_marker finding "$(jq -nc \
    --arg id "$(printf '%s' "$f" | jq -r '.id')" --arg sev "$sev" --arg kind "$kind" --arg m "$model" \
    --argjson pr "$pr" --arg head "$head" --argjson reviewers "${agents:-[]}" \
    '{v:1,id:$id,pr:$pr,headSha:$head,severity:$sev,kind:$kind,model:$m,reviewers:$reviewers}')")"

  case "$kind" in rule) tag=" · repo rule" ;; question) tag=" · question" ;; esac
  printf '%s\n%s **%s**%s\n\n%s\n' "$marker" "$(sift_priority_img "$sev")" "$title" "$tag" "$body"
  # A suggestion block only renders as applyable if it replaces exactly the
  # commented range, so only emit one when the model gave a clean replacement.
  if [ -n "$sug" ] && [ "$sug" != "null" ]; then
    printf '\n```suggestion\n%s\n```\n' "$sug"
  fi
  if [ "$(printf '%s' "${agents:-[]}" | jq 'length' 2>/dev/null)" -gt 0 ] 2>/dev/null; then
    printf '\n<sub>%s · independently reported by %s</sub>' "$SIFT_SHORT" \
      "$(printf '%s' "$agents" | jq -r 'map("`" + .provider + "/" + .model + "`") | join(" + ")')"
  else
    printf '\n<sub>%s · `%s/%s`</sub>' "$SIFT_SHORT" "$provider" "$model"
  fi
}

# render_review_body <norm.json> <split.json> <pr> <head> <base> <provider> <model> <login> <files.json> <event> [plan] [dropped.json] [slug]
render_review_body() {
  local norm="$1" split="$2" pr="$3" head="$4" base="$5" provider="$6" model="$7" login="$8" files="$9"
  local event="${10:-COMMENT}" plan="${11:-}" dropped="${12:-}" slug="${13:-}"
  local ids body_only counts adds dels blockers total

  ids="$(jq -c '[.findings[].id]' "$norm" 2>/dev/null)"
  # Findings this body lists but no line comment holds (P2 notes, unanchored ones): the
  # marker names them, so the next pass reads them back as posted (gh_prior_findings).
  body_only="$(jq -c '[(.minor // [])[], (.demoted // [])[] | {id, severity, path, line, title}]' "$split" 2>/dev/null)"
  counts="$(jq -c '[.findings[]?.severity] | group_by(.) | map({key: .[0], value: length}) | from_entries' "$norm" 2>/dev/null)"
  adds="$(jq '[.[].additions] | add // 0' "$files" 2>/dev/null)"
  dels="$(jq '[.[].deletions] | add // 0' "$files" 2>/dev/null)"
  blockers="$(jq '[.findings[]? | select(.severity=="P0")] | length' "$norm" 2>/dev/null)"
  total="$(jq '.findings | length' "$norm" 2>/dev/null)"

  render_marker review "$(jq -nc \
    --arg bot "$SIFT_SHORT" --arg p "$provider" --arg m "$model" --argjson pr "$pr" \
    --arg head "$head" --arg by "$login" --argjson at "$(now_epoch)" \
    --argjson counts "${counts:-{\}}" --argjson ids "${ids:-[]}" --argjson bodyOnly "${body_only:-[]}" \
    '{v:1,type:"review",bot:$bot,provider:$p,model:$m,pr:$pr,headSha:$head,by:$by,at:$at,counts:$counts,findingIds:$ids,bodyOnly:$bodyOnly}')"
  printf '\n%s\n\n' "$(sift_badge "$SIFT_TAGLINE")"

  if [ -n "$plan" ] && jq -e '.reviewers | length > 0' "$plan" >/dev/null 2>&1; then
    local detected contributor signal routed opus_used
    detected="$(jq -r '.contributor.detected' "$plan")"
    contributor="$(jq -r '.contributor.label // ""' "$plan")"
    # "No contributor detected" no longer always means the Claude+Opus
    # fallback: reviewers_plan also falls through that branch to whatever is
    # actually installed when Opus's companion is not available, and this
    # banner used to keep naming Opus regardless — false attribution on a
    # posted review. An opus override with no note is that branch; `sift
    # claude` also forces opus, but always explains itself in .note.
    opus_used="$(jq -r '([.reviewers[]? | select(.modelOverride == "opus")] | length > 0)
      and ((.note // "") == "")' "$plan")"
    signal="$(jq -r '.contributor.signal // ""' "$plan" | tr -d '\000-\037' | cut -c 1-180)"
    routed="$(jq -r '[.reviewers[] | "**" + .label + "** (`" + (.model // .provider) + "`)"] | join(" and ")' "$plan")"
    local contributors note independent failed
    # Name every contributor. Printing only the top scorer hid the reason a
    # reviewer was excluded whenever more than one agent had touched the branch.
    contributors="$(jq -r '[(.contributors // [])[] | .label + " (" + (.matches|tostring) + ")"] | join(", ")' "$plan")"
    note="$(jq -r '.note // ""' "$plan" | tr -d '\000-\037')"
    independent="$(jq -r 'if has("independent") then .independent else true end' "$plan")"
    failed="$(jq -r '[.reviewers[]? | select(has("ok") and .ok == false)
                      | .label + " (" + ((.error // "failed") | tostring) + ")"] | join(", ")' "$plan" \
              | tr -d '\000-\037' | cut -c 1-300)"

    if [ "$detected" = true ]; then
      printf '> **Coding-agent contributor(s) detected:** **%s**' "${contributors:-$contributor}"
      [ -n "$signal" ] && printf ' — first signal: `%s`' "$signal"
      printf '.\n>\n'
    elif [ "$opus_used" = true ]; then
      printf '> **Coding-agent contributor:** no recognized signature; using the Claude Opus 5 fallback route.\n>\n'
    else
      printf '> **Coding-agent contributor:** no recognized signature.\n>\n'
    fi
    if [ "$independent" = false ]; then
      printf '> ⚠️ **Not an independent review.** %s\n>\n' "$note"
    elif [ -n "$note" ]; then
      printf '> **Note:** %s\n>\n' "$note"
    fi
    printf '> **Reviewers asked in parallel:** %s.\n' "$routed"
    # A review that silently lost half its reviewers reads exactly like a clean
    # one. Say which reviewer dropped out and why, in the review itself.
    [ -n "$failed" ] && printf '>\n> ⚠️ **Did not report:** %s. The findings below come only from the reviewer(s) that finished.\n' "$failed"
    printf '\n'
  fi

  # The verdict line first — it tells a reader how bad this is before they read
  # a single finding.
  printf '### %s\n\n' "$(sift_verdict_line "${blockers:-0}" "${total:-0}" "$event")"
  printf '`%s/%s` · inspected `%s` — %s files, +%s −%s against `%s`\n\n' \
    "$provider" "$model" "$(trunc "$head" 7)" \
    "$(jq 'length' "$files" 2>/dev/null)" "$adds" "$dels" "$base"
  printf '%s\n\n' "$(render_counts "$norm" badges)"

  # The list a reader scans first: the line comments, P0 then P1, each linking to its line in
  # the PR's diff (GitHub names a file's diff anchor by the sha256 of its path). Findings with
  # no line have their own section below, so none is listed twice.
  local sev path line side ptitle anchor
  if [ -n "$slug" ] && jq -e '(.inline // []) | length > 0' "$split" >/dev/null 2>&1; then
    printf '**Findings**\n\n'
    jq -r '(.inline // []) | sort_by([.severity, .path, .line])[]
      | [.severity, .path, .line, (.side // "RIGHT"),
         (.title | gsub("[\n\r]+"; " ") | gsub("\\[|\\]"; ""))] | map(tostring) | join("\u001f")' "$split" |
    while IFS=$'\037' read -r sev path line side ptitle; do
      anchor="#diff-$(sift_sha256 "$path")$([ "$side" = LEFT ] && echo L || echo R)$line"
      printf -- '- %s [%s](https://github.com/%s/pull/%s/files%s) · `%s:%s`\n' \
        "$(sift_priority_img "$sev")" "$ptitle" "$slug" "$pr" "$anchor" "$path" "$line"
    done
    printf '\n'
  fi

  # P2 is never an inline comment: listed here, so it is read and not forgotten.
  local nmin; nmin="$(jq '.minor | length' "$split" 2>/dev/null || echo 0)"
  if [ "${nmin:-0}" -gt 0 ]; then
    printf '<details><summary>%s minor note(s) (P2), not posted as line comments</summary>\n\n' "$nmin"
    jq -r '.minor[] | "- `\(.path // "repo")\(if .line then ":\(.line)" else "" end)` — **\(.title)**\n\n  \(.body | gsub("\n"; "\n  "))\n"' \
      "$split" 2>/dev/null
    printf '\n</details>\n\n'
  fi

  # Findings that couldn't be anchored to a diff line are reported here rather
  # than silently dropped.
  local ndem; ndem="$(jq '.demoted | length' "$split" 2>/dev/null || echo 0)"
  if [ "${ndem:-0}" -gt 0 ]; then
    printf '<details><summary><b>%s finding(s) Sift could not pin to a diff line</b></summary>\n\n' "$ndem"
    jq -r '.demoted[] | "- `\(.path // "repo")\(if .line then ":\(.line)" else "" end)` — **\(.title)**\n\n  \(.body | gsub("\n"; "\n  "))\n"' \
      "$split" 2>/dev/null
    printf '\n</details>\n\n'
  fi

  # What the verifier refuted or could not confirm: disclosed, never posted as a finding.
  if [ -s "$dropped" ] && [ "$(jq 'length' "$dropped")" -gt 0 ]; then
    printf '<details><summary>%s candidate(s) the verifier dropped</summary>\n\n' "$(jq 'length' "$dropped")"
    jq -r '.[] | "- **\(.title | gsub("[\n\r]+"; " "))** — \(.verdict): \(.evidence | gsub("[\n\r]+"; " "))"' "$dropped"
    printf '\n</details>\n\n'
  fi

  local summary; summary="$(jq -r '.summary // ""' "$norm")"
  [ -n "$summary" ] && printf '<details><summary>What each reviewer said</summary>\n\n%s\n\n</details>\n\n' "$summary"

  printf -- '---\n%s\n' "$(sift_footer "$login")"
}

# render_intent_body <intent-json> <pr> <head> <provider> <model> <login>
render_intent_body() {
  local intent="$1" pr="$2" head="$3" provider="$4" model="$5" login="$6"
  local issue verdict body vlabel
  issue="$(printf '%s'   "$intent" | jq -r '.issue // ""')"
  verdict="$(printf '%s' "$intent" | jq -r '.verdict // "unknown"')"
  body="$(printf '%s'    "$intent" | jq -r '.body // ""')"

  case "$verdict" in
    fulfils)  vlabel="✅ the change matches what was asked" ;;
    partial)  vlabel="🟡 the change is incomplete" ;;
    diverges) vlabel="🔴 this is not what was asked for" ;;
    *)        vlabel="❔ Sift could not tell" ;;
  esac

  render_marker intent "$(jq -nc --argjson pr "$pr" --arg head "$head" --arg i "$issue" \
    --arg v "$verdict" --arg m "$model" --arg by "$login" --argjson at "$(now_epoch)" \
    '{v:1,type:"intent",pr:$pr,headSha:$head,issue:$i,verdict:$v,model:$m,by:$by,at:$at}')"
  printf '\n%s\n\n' "$(sift_badge "intent check")"
  printf '### %s\n\n' "$vlabel"
  printf 'does this pull request do what its issue asked? · `%s/%s`\n' "$provider" "$model"
  [ -n "$issue" ] && printf '\nissue: **%s**\n' "$issue"
  printf '\n%s\n\n' "$body"
  printf -- '---\n%s\n' "$(sift_footer "$login" 'updated in place on each push.')"
}
