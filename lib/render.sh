#!/usr/bin/env bash

sift_badge() {
  printf '%s %s <sub>%s</sub>' "$SIFT_ICON_IMG" "$SIFT_WORDMARK_IMG" "${1:-automated review}"
}

sift_footer() {
  local login="$1" extra="${2:-}"
  printf '<sub>posted automatically by **%s** running on @%s'"'"'s machine — this is **not** a human review from @%s. advisory only: it neither approves nor blocks. re-runs on every push.%s</sub>' \
    "$SIFT_SHORT" "$login" "$login" "${extra:+ $extra}"
}

render_marker() { printf '<!-- %s:%s %s -->' "$SIFT_MARKER_NS" "$1" "$(printf '%s' "$2" | jq -c .)"; }

render_counts() {
  local out imgs='{}'
  [ "${2:-}" = badges ] && imgs="$(jq -nc --arg a "$(sift_priority_img P0)" --arg b "$(sift_priority_img P1)" \
    --arg c "$(sift_priority_img P2)" '{P0:$a,P1:$b,P2:$c}')"
  out="$(jq -r --argjson imgs "$imgs" -f "$SHARE_DIR/jq/counts.jq" "$1" 2>/dev/null)"
  if [ -n "$out" ]; then printf '%s' "$out"; else printf 'findings below'; fi
}

render_what() {
  local img=sift_priority_img bimgs pimgs kbadge SIFT_IMG_H=32; [ "${2:-}" = names ] && img=sift_priority_badge
  pimgs="$(jq -nc --arg a "$($img P0)" --arg b "$($img P1)" --arg c "$($img P2)" '{P0:$a,P1:$b,P2:$c}')"
  kbadge="$(sift_kind_imgs names)"
  if [ "${2:-}" = names ]; then bimgs="$(jq -c 'with_entries({key: .value, value})' <<<"$kbadge")"; else bimgs="$(sift_kind_imgs badges)"; fi
  jq -r --arg kinds "$SIFT_KINDS" --argjson kbadge "$kbadge" --argjson bimgs "$bimgs" --argjson pimgs "$pimgs" '
    def times($n): if $n > 1 then " ×\($n)" else "" end;
    [.findings[]?] as $f
    | [ (("P0","P1","P2") as $s | ([$f[] | select(.severity == $s and ($s == "P0" or (.kind // "bug") == "bug"))] | length) as $n
          | select($n > 0) | $pimgs[$s] + times($n)),
        (($kinds | split(" ") | map($kbadge[.]) | reduce .[] as $b ([]; if index([$b]) then . else . + [$b] end))[] as $b
          | ([$f[] | select($kbadge[.kind // "bug"] == $b)] | length) as $n
          | select($n > 0) | $bimgs[$b] + times($n)) ]
    | join(" ")' "$1"
}

render_inline_body() {
  local f="$1" provider="$2" model="$3" pr="$4" head="$5"
  local sev kind tag="" kbadge="" title body sug marker agents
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

  tag="$(sift_kind_tag "$kind")"
  [ -n "$tag" ] && { kbadge=" $(sift_kind_img "$kind")"; tag=" · $tag"; }
  printf '%s\n%s%s **%s**%s\n\n%s\n' "$marker" "$(sift_priority_img "$sev")" "$kbadge" "$title" "$tag" "$body"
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

render_lint_note() {
  jq -r '.lint_note | map_values(gsub("\\s+"; " ")) | "**Could be a lint rule:** \(.rule | sub("[. ]+$"; "")). An engineer decides.\n\n**Example:** \(.example)\n\n**Already checked:** \(.checked)"' "$1"
}

render_graph_line() {
  local deps at_least=""
  deps="$(sed -n 's/^- \(.*\):[0-9][0-9, ]*$/\1/p' "$1" 2>/dev/null | sort -u | wc -l | tr -d ' ')"
  [ "$deps" -gt 0 ] || return 0
  grep -qE '^- … and [0-9]+ more files$|left out \(graph\.maxBytes\)\.$' "$1" && at_least="At least "
  if [ "$deps" = 1 ]; then deps="1 other file depends on this change.** The reviewers know which one."
  else deps="$deps other files depend on this change.** The reviewers know which ones."; fi
  printf '**%s%s\n\n' "$at_least" "$deps"
}

render_review_body() {
  local norm="$1" split="$2" pr="$3" head="$4" base="$5" provider="$6" model="$7" login="$8" files="$9"
  local event="${10:-COMMENT}" plan="${11:-}" dropped="${12:-}" slug="${13:-}"
  local ids body_only counts adds dels blockers total idea=""
  cfg_lens_on idea && idea="$(jq -r '.idea_note.verdict // empty' "$norm" 2>/dev/null)"

  ids="$(jq -c '[.findings[].id]' "$norm" 2>/dev/null)"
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
    --arg idea "$idea" --argjson firstCode "$(jq '.first' "$(dirname "$norm")/growth.json" 2>/dev/null || echo null)" \
    '{v:1,type:"review",bot:$bot,provider:$p,model:$m,pr:$pr,headSha:$head,by:$by,at:$at,counts:$counts,findingIds:$ids,bodyOnly:$bodyOnly}
     + (if $firstCode == null then {} else {firstCode:$firstCode} end)
     + (if $idea == "" then {} else {idea:$idea} end)')"
  printf '\n%s\n\n' "$(sift_badge "$SIFT_TAGLINE")"
  printf '### %s\n\n' "$(sift_verdict_line "${blockers:-0}" "${total:-0}" "$event" "$(render_what "$norm")")"

  if [ -n "$plan" ] && jq -e '.reviewers | length > 0' "$plan" >/dev/null 2>&1; then
    local who sat checked note independent p m
    who="$(jq -r '.reviewers[] | select((has("ok") | not) or .ok) | [.provider, (.model // .provider | gsub("[[:cntrl:]]"; ""))] | join("\u001f")' "$plan" \
      | while IFS=$'\037' read -r p m; do printf '%s ' "$(sift_reviewer_img "$p" "$m")"; done)"
    sat="$(jq -r '[.reviewers[] | select((has("ok") | not) or .ok) | .provider] as $ran
           | [(.contributors // [])[] | select(.provider as $p | $ran | index($p) | not) | .label]
           | if length == 0 then "" else "written with " + join(" and ") + ", so "
               + (if length > 1 then "they" else "it" end) + " did not review" end' "$plan")"
    checked=""
    if [ "${total:-0}" -gt 0 ] || { [ -s "$dropped" ] && [ "$(jq 'length' "$dropped")" -gt 0 ]; }; then
      checked="**Checked by** $(sift_reviewer_img claude "$(cfg_get '.verifier.model' "$SIFT_VERIFIER_DEFAULT_MODEL")")"
    fi
    note="$(jq -r '.note // ""' "$plan" | tr -d '\000-\037')"
    independent="$(jq -r 'if has("independent") then .independent else true end' "$plan")"
    printf '> **Reviewers:** %s' "$who"
    if [ -n "$checked" ] && [ -n "$sat" ]; then printf '<br>\n> %s · %s' "$checked" "$sat"
    elif [ -n "$checked" ]; then printf '<br>\n> %s' "$checked"
    elif [ -n "$sat" ]; then printf '<br>\n> W%s' "${sat#w}"
    fi
    printf '\n'
    if [ "$independent" = false ]; then
      printf '>\n> **Not an independent review.** %s\n' "$note"
    elif [ -n "$note" ]; then
      printf '>\n> **Note:** %s\n' "$note"
    fi
    printf '\n'
  fi

  printf '`%s` · %s files, +%s −%s against `%s`\n\n' \
    "$(trunc "$head" 7)" \
    "$(jq 'length' "$files" 2>/dev/null)" "$adds" "$dels" "$base"
  [ "${total:-0}" -gt 0 ] 2>/dev/null && printf '%s\n\n' "$(render_counts "$norm" badges)"
  if [ -n "$idea" ]; then
    local ilabel
    case "$idea" in aligned) ilabel="in line with it" ;; drifting) ilabel="drifting from it" ;; against) ilabel="goes against it" ;; esac
    printf '%s **Core idea:** %s\n\n' "$(sift_kind_img "idea-$idea")" "$ilabel"
    printf '<details><summary>Why</summary>\n\n%s\n\n</details>\n\n' "$(jq -r '.idea_note.body // ""' "$norm")"
  fi
  [ ! -s "$(dirname "$norm")/growth.md" ] || jq -r '"**Grew during review:** from \(.first) to \(.now) lines of code since the first review.\n"' "$(dirname "$norm")/growth.json"
  local deps; deps="$(render_graph_line "$(dirname "$norm")/graph.md")"
  [ -z "$deps" ] || printf '%s %s\n\n' "$(sift_kind_img graph)" "$deps"

  if cfg_lens_on lint-rule && jq -e '.lint_note' "$norm" >/dev/null; then
    printf '%s %s\n\n<details><summary>Why</summary>\n\n%s\n\n</details>\n\n' "$(sift_kind_img lint-rule)" \
      "$(render_lint_note "$norm" | head -1)" "$(render_lint_note "$norm" | tail -n +3)"
  fi

  local sev path line side kbadge ptitle ptag anchor kimgs ktags; kimgs="$(sift_kind_imgs)"; ktags="$(sift_kind_tags)"
  if [ -n "$slug" ] && jq -e '(.inline // []) | length > 0' "$split" >/dev/null 2>&1; then
    printf '**Findings**\n\n'
    jq -r --argjson kimgs "$kimgs" --argjson ktags "$ktags" '(.inline // []) | sort_by([.severity, .path, .line])[]
      | [.severity, .path, .line, (.side // "RIGHT"), ($kimgs[.kind // "bug"] // ""), ($ktags[.kind // "bug"] // ""),
         (.title | gsub("[\n\r]+"; " ") | gsub("\\[|\\]"; ""))]
      | map(tostring) | join("\u001f")' "$split" |
    while IFS=$'\037' read -r sev path line side kbadge ptag ptitle; do
      anchor="#diff-$(sift_sha256 "$path")$([ "$side" = LEFT ] && echo L || echo R)$line"
      printf -- '- %s%s [%s](https://github.com/%s/pull/%s/files%s)%s · `%s:%s`\n' \
        "$(sift_priority_img "$sev")" "${kbadge:+ $kbadge}" "$ptitle" "$slug" "$pr" "$anchor" "${ptag:+ · $ptag}" "$path" "$line"
    done
    printf '\n'
  fi

  local nmin; nmin="$(jq '.minor | length' "$split" 2>/dev/null || echo 0)"
  if [ "${nmin:-0}" -gt 0 ]; then
    printf '<details><summary>%s minor note(s) (P2), not posted as line comments</summary>\n\n' "$nmin"
    jq -r --argjson kimgs "$kimgs" --argjson ktags "$ktags" '.minor[] | "- \($kimgs[.kind // "bug"] // "" | if . == "" then "" else . + " " end)`\(.path // "repo")\(if .line then ":\(.line)" else "" end)` — **\(.title)**\($ktags[.kind // "bug"] // "" | if . == "" then "" else " · " + . end)\n\n  \(.body | gsub("\n"; "\n  "))\n"' \
      "$split" 2>/dev/null
    printf '\n</details>\n\n'
  fi

  local ndem; ndem="$(jq '.demoted | length' "$split" 2>/dev/null || echo 0)"
  if [ "${ndem:-0}" -gt 0 ]; then
    printf '<details><summary><b>%s finding(s) Sift could not pin to a diff line</b></summary>\n\n' "$ndem"
    jq -r '.demoted[] | "- `\(.path // "repo")\(if .line then ":\(.line)" else "" end)` — **\(.title)**\n\n  \(.body | gsub("\n"; "\n  "))\n"' \
      "$split" 2>/dev/null
    printf '\n</details>\n\n'
  fi

  if [ -s "$dropped" ] && [ "$(jq 'length' "$dropped")" -gt 0 ]; then
    printf '<details><summary>%s candidate(s) the verifier dropped</summary>\n\n' "$(jq 'length' "$dropped")"
    jq -r --argjson max "$(cfg_get '.maxFindings' 25)" '(.[0:$max][] | "- **\(.title | gsub("[\n\r]+"; " "))** — \(.verdict): \(.evidence | gsub("[\n\r]+"; " "))"),
      (if length > $max then "- and \(length - $max) more, not listed" else empty end)' "$dropped"
    printf '\n</details>\n\n'
  fi

  local summary; summary="$(jq -r '.summary // ""' "$norm")"
  [ -n "$summary" ] && printf '<details><summary>What each reviewer said</summary>\n\n%s\n\n</details>\n\n' "$summary"

  printf -- '---\n%s\n' "$(sift_footer "$login")"
}
