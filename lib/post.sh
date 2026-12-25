#!/usr/bin/env bash

post_build_review() {
  local split="$1" bodyfile="$2" head="$3" event="$4" provider="$5" model="$6" pr="$7" out="$8"

  local comments="[]" i n f rendered
  n="$(jq '.inline | length' "$split" 2>/dev/null || echo 0)"
  i=0
  while [ "$i" -lt "${n:-0}" ]; do
    f="$(jq -c --argjson i "$i" '.inline[$i]' "$split")"
    rendered="$(render_inline_body "$f" "$provider" "$model" "$pr" "$head")"
    comments="$(printf '%s' "$comments" | jq \
      --argjson f "$f" --arg body "$rendered" '
      . + [ ({ path: $f.path, line: $f.line, side: ($f.side // "RIGHT"), body: $body })
            + ( if ($f.start_line != null) and ($f.start_line != $f.line)
                then { start_line: $f.start_line, start_side: ($f.start_side // $f.side // "RIGHT") }
                else {} end ) ]')"
    i=$((i + 1))
  done

  local got
  got="$(printf '%s' "$comments" | jq 'length' 2>/dev/null)"
  if [ "${got:-x}" != "${n:-0}" ]; then
    log "  BUG: rendered ${got:-0} of ${n:-0} inline comment(s) — refusing to post a review that under-reports"
    return 1
  fi

  jq -n --arg commit "$head" --rawfile body "$bodyfile" --arg event "$event" \
        --argjson comments "$comments" \
    '{commit_id:$commit, body:$body, event:$event, comments:$comments}' > "$out"
}

post_fold_into_body() {
  local payload="$1" out="$2" which="${3:-}"
  jq --argjson which "${which:-null}" '
    ( if $which == null then [ range(0; (.comments // []) | length) ] else $which end ) as $idx
    | ( [ (.comments // []) | to_entries[] | select(.key as $i | $idx | index($i)) | .value ] ) as $moved
    | if ($moved | length) == 0 then .
      else
        .body += (
          "\n\n<details><summary><b>" + (($moved | length) | tostring) +
          " finding(s) GitHub would not anchor to a diff line</b></summary>\n\n" +
          ( [ $moved[]
              | "- `" + (.path // "repo") + (if .line then ":" + (.line | tostring) else "" end) + "`\n\n"
                + ( (.body // "")
                    | gsub("<!--[^>]*-->"; "")
                    | sub("^\\s+"; "")
                    | gsub("\n"; "\n  ") )
                + "\n" ] | join("\n") ) +
          "\n</details>\n" )
        | .comments |= [ to_entries[] | select(.key as $i | ($idx | index($i)) | not) | .value ]
      end' "$payload" > "$out" 2>/dev/null
}

post_review() {
  local slug="$1" pr="$2" payload="$3" errf="$4" resp
  if resp="$(gh api -X POST "repos/$slug/pulls/$pr/reviews" --input "$payload" 2>"$errf")"; then
    printf '%s' "$resp" | jq -r '.html_url // ""'; return 0
  fi

  local bad
  bad="$(jq -r '[.errors[]? | .index // empty] | @json' "$errf" 2>/dev/null)"
  if [ -n "$bad" ] && [ "$bad" != "[]" ] && [ "$bad" != "null" ]; then
    log "  review rejected; demoting $(printf '%s' "$bad" | jq 'length') unmappable comment(s) into the body" >&2
    if post_fold_into_body "$payload" "$payload.2" "$bad" && [ -s "$payload.2" ]; then
      if resp="$(gh api -X POST "repos/$slug/pulls/$pr/reviews" --input "$payload.2" 2>"$errf")"; then
        printf '%s' "$resp" | jq -r '.html_url // ""'; return 0
      fi
    fi
  fi

  log "  inline comments rejected entirely — demoting all findings into the body" >&2
  if ! post_fold_into_body "$payload" "$payload.3" || [ ! -s "$payload.3" ]; then
    log "  could not demote findings into the body — refusing to post a review that would lose them" >&2
    return 1
  fi
  if resp="$(gh api -X POST "repos/$slug/pulls/$pr/reviews" --input "$payload.3" 2>"$errf")"; then
    printf '%s' "$resp" | jq -r '.html_url // ""'; return 0
  fi
  return 1
}

post_fixed_replies() {
  local slug="$1" pr="$2" prior="$3" fixedids="$4" head="$5"
  local gone i n cid th
  gone="$(jq -c --slurpfile fx "$fixedids" \
    '[ .[] | select(.id != null and .commentId != null and .declined != true and .fixed != true)
       | select(.id as $i | ($fx[0] | index($i)) != null) ] | .[0:10]' \
    "$prior")"
  n="$(printf '%s' "$gone" | jq 'length' 2>/dev/null || echo 0)"
  i=0
  while [ "$i" -lt "${n:-0}" ]; do
    cid="$(printf '%s' "$gone" | jq -r --argjson i "$i" '.[$i].commentId')"
    if [ -n "$cid" ] && [ "$cid" != "null" ]; then
      if ! gh api -X POST "repos/$slug/pulls/$pr/comments/$cid/replies" \
          -f body="no longer flagged as of \`$(trunc "$head" 7)\` — $SIFT_NAME" \
          --silent >/dev/null 2>&1; then
        log "  could not post the fixed reply on comment $cid; thread left open" >&2
      elif th="$(gh_thread_for_comment "$slug" "$pr" "$cid" 2>/dev/null)"; then
        gh_resolve_thread "${th%% *}" >/dev/null 2>&1 || log "  could not resolve thread of comment $cid" >&2
      else
        log "  could not find thread of comment $cid to resolve" >&2
      fi
    fi
    i=$((i + 1))
  done
}
