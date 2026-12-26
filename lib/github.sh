#!/usr/bin/env bash

gh_prs() {
  local slug="$1" out="$2"
  gh pr list --repo "$slug" --state open --limit 100 \
    --json number,headRefOid,isDraft,title,url,baseRefName,author,reviewRequests,updatedAt,createdAt \
    2>/dev/null \
  | jq '[ .[] | {
      number, head: .headRefOid, draft: .isDraft, title, url,
      base: .baseRefName, author: (.author.login // ""),
      updatedAt: (.updatedAt | fromdateiso8601? // 0),
      createdAt: (.createdAt | fromdateiso8601? // 0),
      requested: [ .reviewRequests[]?
        | if .__typename == "Team"
          then {kind:"team", key: ((.organization.login // "") + "/" + (.slug // .name // ""))}
          else {kind:"user", key: (.login // "")} end
        | select(.key != "" and .key != "/") ]
    } ]' > "$out" 2>/dev/null
  jq -e 'type == "array"' "$out" >/dev/null 2>&1 || { echo '[]' > "$out"; return 1; }
}

gh_pr_is_open() {
  local state
  state="$(gh api "repos/$1/pulls/$2" --jq '.state + (if .merged then "/merged" else "" end)' 2>/dev/null)"
  [ -z "$state" ] && return 0
  case "$state" in open) return 0 ;; *) return 1 ;; esac
}

gh_pr_meta() {
  gh api "repos/$1/pulls/$2" \
    --jq '{number, title, body, base: .base.ref, head: .head.sha, headRef: .head.ref, author: .user.login, url: .html_url}' \
    > "$3" 2>/dev/null
}

gh_pr_agent_evidence() {
  local slug="$1" pr="$2" prjson="$3" out="$4"
  jq -r '.title // "", .body // "", .headRef // ""' "$prjson" 2>/dev/null > "$out"
  gh api --paginate "repos/$slug/pulls/$pr/commits?per_page=100" \
    --jq '.[].commit.message' >> "$out" 2>/dev/null || true
}

gh_prior_review() {
  local all
  all="$(gh api --paginate --slurp "repos/$1/pulls/$2/reviews?per_page=100")" || return 1
  jq -c '
    [ .[][]
      | select(.body != null)
      | (.body | capture("<!-- (?<ns>'"$SIFT_MARKER_NS"'|'"$SIFT_MARKER_NS_LEGACY"'):review (?<j>\\{.*?\\}) -->") // empty) as $c
      | { submitted_at, commit_id, m: ($c.j | fromjson? // empty) } ]
    | sort_by(.submitted_at) | last // empty' <<<"$all"
}

gh_prior_findings() {
  local all resolved notes
  all="$(gh api --paginate --slurp "repos/$1/pulls/$2/comments?per_page=100")" || return 1
  resolved="$(gh_resolved_thread_roots "$1" "$2")" || return 1
  notes="$(gh api --paginate "repos/$1/pulls/$2/reviews?per_page=100" --jq '.[] | (.body // "")
    | capture("<!-- ('"$SIFT_MARKER_NS"'|'"$SIFT_MARKER_NS_LEGACY"'):review (?<j>\\{.*?\\}) -->") // empty | .j')" || return 1
  notes="$(printf '%s\n' "$notes" | jq -sc '[.[] | .bodyOnly // [] | .[]] | unique_by(.id)')" || return 1
  printf '%s' "$all" | jq -c 'add // []' | jq -c --arg ns "$SIFT_MARKER_NS" --arg legacy "$SIFT_MARKER_NS_LEGACY" \
    --argjson resolved "$resolved" -f "$SHARE_DIR/jq/prior-findings.jq" \
    | jq -c --argjson notes "$notes" '(map(.id)) as $ids
        | . + [$notes[] | select(.id as $i | $ids | index($i) | not) | . + {declined: false, fixed: false}]'
}

GH_RESOLVED_QUERY='query($owner:String!,$name:String!,$number:Int!,$endCursor:String){repository(owner:$owner,name:$name){pullRequest(number:$number){reviewThreads(first:100,after:$endCursor){pageInfo{hasNextPage endCursor} nodes{id isResolved comments(first:1){nodes{databaseId}}}}}}}'
GH_RESOLVE_MUTATION='mutation($threadId:ID!){resolveReviewThread(input:{threadId:$threadId}){thread{isResolved}}}'

gh_review_threads() {
  gh api graphql --paginate --slurp -f query="$GH_RESOLVED_QUERY" \
    -f owner="${1%%/*}" -f name="${1#*/}" -F number="$2" |
    jq -c '[ .[].data.repository.pullRequest.reviewThreads.nodes[] ]'
}

gh_resolved_thread_roots() {
  gh_review_threads "$1" "$2" |
    jq -c '[ .[] | select(.isResolved) | .comments.nodes[0].databaseId ]'
}

gh_thread_for_comment() {
  local threads line
  threads="$(gh_review_threads "$1" "$2")" || return 1
  line="$(printf '%s' "$threads" | jq -r --argjson c "$3" \
    '[ .[] | select(.comments.nodes[0].databaseId == $c) | "\(.id) \(.isResolved)" ] | first // empty')" || return 1
  [ -n "$line" ] || return 1
  printf '%s\n' "$line"
}

gh_resolve_thread() {
  gh api graphql -f query="$GH_RESOLVE_MUTATION" -f threadId="$1" |
    jq -e '.data.resolveReviewThread.thread.isResolved == true' >/dev/null
}

gh_ticket_context() {
  local slug="$1" pr="$2" prjson="$3" out="$4"
  : > "$out"
  local body key url
  body="$(jq -r '.body // ""' "$prjson" 2>/dev/null)"
  key="$(printf '%s' "$body" | grep -oE '[A-Z][A-Z0-9]+-[0-9]+' | head -1)"
  url="$(printf '%s' "$body" | grep -oE 'https://linear\.app/[^) ]+' | head -1)"

  local linkback
  linkback="$(gh api --paginate "repos/$slug/issues/$pr/comments?per_page=100" \
    --jq '[.[] | select(.body != null and (.body | test("linear-linkback|linear\\.app")))
           | .body] | first // empty' 2>/dev/null)"

  if [ -n "$key" ] || [ -n "$linkback" ]; then
    { [ -n "$key" ] && printf 'Issue: %s\n' "$key"
      [ -n "$url" ] && printf 'Link: %s\n' "$url"
      if [ -n "$linkback" ]; then
        printf '\nIssue description (from the tracker):\n\n'
        printf '%s\n' "$linkback" | sed 's/<[^>]*>//g' | head_bytes_utf8 6000
      fi
    } > "$out"
  fi
  printf '%s' "$key"
}

gh_status() {
  local slug="$1" sha="$2" state="$3" desc="$4" url="${5:-}"
  desc="$(printf '%s' "$desc" | jq -Rr 'explode
      | map(select(. < 65536 and (. < 9728 or . > 10175) and . != 65039))
      | implode | gsub(" {2,}"; " ") | ltrimstr(" ")')"
  set -- -f state="$state" -f context="$SIFT_SLUG/review" -f description="$(trunc "$desc" 138)"
  [ -n "$url" ] && set -- "$@" -f target_url="$url"
  gh api -X POST "repos/$slug/statuses/$sha" "$@" --silent >/dev/null 2>&1 || true
}

gh_pin_token() {
  local want="${1:-}"
  [ -z "$want" ] && want="$(sift_login)"
  local tok
  tok="$(gh auth token --user "$want" 2>/dev/null)"
  [ -z "$tok" ] && tok="$(gh auth token 2>/dev/null)"
  [ -z "$tok" ] && return 1
  export GH_TOKEN="$tok"
  SIFT_LOGIN="$want"
  return 0
}

gh_assert_identity() {
  local want="${1:-$SIFT_LOGIN}" i=0
  GH_IDENTITY_ACTUAL=""
  [ -z "$want" ] && return 0
  while [ "$i" -lt 3 ]; do
    GH_IDENTITY_ACTUAL="$(gh api user --jq .login 2>/dev/null)"
    if [ -n "$GH_IDENTITY_ACTUAL" ]; then
      [ "$(lc "$GH_IDENTITY_ACTUAL")" = "$(lc "$want")" ] && return 0
      return 1
    fi
    i=$((i + 1)); [ "$i" -lt 3 ] && sleep 1
  done
  return 2
}
