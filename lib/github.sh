#!/usr/bin/env bash
# github.sh — all reads from GitHub. Writes live in post.sh.

# gh_prs <slug> <out.json>
# One core-API call (5000/hr) instead of the search API (30/min). Team review
# requests carry no `login` key, so entries are normalised to {kind,key}.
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

# gh_pr_is_open <slug> <pr> — 0 if still open, 1 if merged/closed or unknown.
#
# `gh pr list` is a snapshot taken at the top of a run. A busy repo merges
# inside that window: PR #1441 merged at 12:32:27 and the review landed at
# 12:38:14, six minutes into a closed PR, where all three findings went unread.
# One cheap call before the model runs (and again before posting) is worth more
# than the review it prevents.
gh_pr_is_open() {
  local state
  state="$(gh api "repos/$1/pulls/$2" --jq '.state + (if .merged then "/merged" else "" end)' 2>/dev/null)"
  # An API blip must not silently suppress a legitimate review, so treat an
  # empty answer as "still open" and let the post itself fail if it is not.
  [ -z "$state" ] && return 0
  case "$state" in open) return 0 ;; *) return 1 ;; esac
}

# gh_pr_meta <slug> <pr> <out.json> — body + head sha for the prompt.
gh_pr_meta() {
  gh api "repos/$1/pulls/$2" \
    --jq '{number, title, body, base: .base.ref, head: .head.sha, headRef: .head.ref, author: .user.login, url: .html_url}' \
    > "$3" 2>/dev/null
}

# Evidence used only to identify a coding-agent contributor. Commit trailers are
# strongest; PR text and branch names catch agents that disclose elsewhere.
gh_pr_agent_evidence() {
  local slug="$1" pr="$2" prjson="$3" out="$4"
  jq -r '.title // "", .body // "", .headRef // ""' "$prjson" 2>/dev/null > "$out"
  gh api --paginate "repos/$slug/pulls/$pr/commits?per_page=100" \
    --jq '.[].commit.message' >> "$out" 2>/dev/null || true
}

# gh_prior_review <slug> <pr> — the most recent review marker on this PR, or empty.
# Read from GitHub (not local state) so a fresh machine still knows what was posted.
# Matches the pre-rename prefix too, else a rename would make Sift forget
# every review it had already posted and duplicate all of them.
gh_prior_review() {
  gh api --paginate "repos/$1/pulls/$2/reviews?per_page=100" --jq '
    [ .[]
      | select(.body != null)
      | (.body | capture("<!-- (?<ns>'"$SIFT_MARKER_NS"'|'"$SIFT_MARKER_NS_LEGACY"'):review (?<j>\\{.*?\\}) -->") // empty) as $c
      | { submitted_at, commit_id, m: ($c.j | fromjson) } ]
    | sort_by(.submitted_at) | last // empty' 2>/dev/null
}

# gh_prior_findings <slug> <pr> — findings already posted inline, for dedupe, and
# which of them were declined (prior-findings.jq says how). One array: `--paginate
# --jq` ran the filter per page, so past 100 comments only page one was deduped.
# `.line` can be null on outdated comments (only the deprecated `position`
# survives), so fall back to original_line.
gh_prior_findings() {
  local all resolved notes
  all="$(gh api --paginate --slurp "repos/$1/pulls/$2/comments?per_page=100")" || return 1
  resolved="$(gh_resolved_thread_roots "$1" "$2")" || return 1
  # Findings only a review body lists (P2 notes, unanchored ones) have no comment to read
  # back: each review marker's `bodyOnly` names them. They are never fixed or declined.
  notes="$(gh api --paginate "repos/$1/pulls/$2/reviews?per_page=100" --jq '.[] | (.body // "")
    | capture("<!-- ('"$SIFT_MARKER_NS"'|'"$SIFT_MARKER_NS_LEGACY"'):review (?<j>\\{.*?\\}) -->") // empty | .j')" || return 1
  notes="$(printf '%s\n' "$notes" | jq -sc '[.[] | .bodyOnly // [] | .[]] | unique_by(.id)')" || return 1
  printf '%s' "$all" | jq -c 'add // []' | jq -c --arg ns "$SIFT_MARKER_NS" --arg legacy "$SIFT_MARKER_NS_LEGACY" \
    --argjson resolved "$resolved" -f "$SHARE_DIR/jq/prior-findings.jq" \
    | jq -c --argjson notes "$notes" '(map(.id)) as $ids
        | . + [$notes[] | select(.id as $i | $ids | index($i) | not) | . + {declined: false, fixed: false}]'
}

# Review threads, 100 per GraphQL page. `id` is the thread's node id (what the resolve
# mutation takes); the first comment's databaseId is the REST id of the thread's root.
GH_RESOLVED_QUERY='query($owner:String!,$name:String!,$number:Int!,$endCursor:String){repository(owner:$owner,name:$name){pullRequest(number:$number){reviewThreads(first:100,after:$endCursor){pageInfo{hasNextPage endCursor} nodes{id isResolved comments(first:1){nodes{databaseId}}}}}}}'
GH_RESOLVE_MUTATION='mutation($threadId:ID!){resolveReviewThread(input:{threadId:$threadId}){thread{isResolved}}}'

# gh_review_threads <slug> <pr> — every review thread, all pages, as one JSON array of nodes.
gh_review_threads() {
  gh api graphql --paginate --slurp -f query="$GH_RESOLVED_QUERY" \
    -f owner="${1%%/*}" -f name="${1#*/}" -F number="$2" |
    jq -c '[ .[].data.repository.pullRequest.reviewThreads.nodes[] ]'
}

# gh_resolved_thread_roots <slug> <pr> — REST ids of the first comment of every
# resolved review thread, as a JSON array.
gh_resolved_thread_roots() {
  gh_review_threads "$1" "$2" |
    jq -c '[ .[] | select(.isResolved) | .comments.nodes[0].databaseId ]'
}

# gh_thread_for_comment <slug> <pr> <root-comment-databaseId> — "<thread node id> <true|false>"
# (resolved?) for the thread that comment opens. Non-zero when gh fails or no thread matches.
gh_thread_for_comment() {
  local threads line
  threads="$(gh_review_threads "$1" "$2")" || return 1
  line="$(printf '%s' "$threads" | jq -r --argjson c "$3" \
    '[ .[] | select(.comments.nodes[0].databaseId == $c) | "\(.id) \(.isResolved)" ] | first // empty')" || return 1
  [ -n "$line" ] || return 1
  printf '%s\n' "$line"
}

# gh_resolve_thread <thread-node-id> — non-zero unless GitHub reports the thread resolved.
gh_resolve_thread() {
  gh api graphql -f query="$GH_RESOLVE_MUTATION" -f threadId="$1" |
    jq -e '.data.resolveReviewThread.thread.isResolved == true' >/dev/null
}

# gh_find_comment <slug> <pr> <marker-type> — id of an existing comment, for upsert.
gh_find_comment() {
  gh api --paginate "repos/$1/issues/$2/comments?per_page=100" --jq \
    "[.[] | select(.body != null and (.body | test(\"($SIFT_MARKER_NS|$SIFT_MARKER_NS_LEGACY):$3\"))) | .id] | first // empty" 2>/dev/null
}

# gh_ticket_context <slug> <pr> <pr.json> <out>
# Pull the linked issue's text so the intent check reviews against what was
# actually asked. No Linear API needed: the PR body carries the link, and the
# Linear GitHub app posts a linkback comment that embeds the full description.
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

# gh_status <slug> <sha> <state> <desc> [url] — SHA-scoped visible marker.
gh_status() {
  local slug="$1" sha="$2" state="$3" desc="$4" url="${5:-}"
  # GitHub refuses a 4-byte character in a status description (422) and the error is
  # swallowed below, so counts starting with 🔴/🟡 left the check pending forever
  # (#3429). Drop the emoji, and the BMP symbols that would look orphaned; keep the words.
  desc="$(printf '%s' "$desc" | jq -Rr 'explode
      | map(select(. < 65536 and (. < 9728 or . > 10175) and . != 65039))
      | implode | gsub(" {2,}"; " ") | ltrimstr(" ")')"
  set -- -f state="$state" -f context="$SIFT_SLUG/review" -f description="$(trunc "$desc" 138)"
  [ -n "$url" ] && set -- "$@" -f target_url="$url"
  gh api -X POST "repos/$slug/statuses/$sha" "$@" --silent >/dev/null 2>&1 || true
}

# Pin GH_TOKEN to OUR login rather than whatever account happens to be active.
# A second gh account becoming active silently makes `@me` resolve to the wrong
# user and every run finds nothing — this happened three times before the pin.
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

# Verify the pinned token really is who we think, so we never review as someone else.
#
# Three outcomes, not two. GitHub being briefly unreachable is not an answer about
# who the token belongs to, and reporting it as one is a lie that costs an
# afternoon: a blip in `gh api user` used to surface as
#   token identity mismatch: token is '', expected 'you' - abort
# plus a "github token is not you" push, which accuses the one thing that is
# definitely fine and sends you off rotating a perfectly good credential.
#   0 - confirmed: the token is $want
#   1 - confirmed otherwise: GitHub answered, and named somebody else. Abort.
#   2 - unknown: could not ask. Not a mismatch; the caller says so honestly.
# GH_IDENTITY_ACTUAL carries whatever GitHub said, so the caller reports the login
# we actually saw rather than re-asking (a second call that can fail the same way,
# which is why the old message printed an empty string).
gh_assert_identity() {
  local want="${1:-$SIFT_LOGIN}" i=0
  GH_IDENTITY_ACTUAL=""
  [ -z "$want" ] && return 0
  while [ "$i" -lt 3 ]; do
    GH_IDENTITY_ACTUAL="$(gh api user --jq .login 2>/dev/null)"
    if [ -n "$GH_IDENTITY_ACTUAL" ]; then
      # Logins are case-insensitive on GitHub, so `you` and `You` are one account.
      # Only a config typo ever makes the case differ, and aborting over that is a
      # mismatch we invented rather than one GitHub reported.
      [ "$(lc "$GH_IDENTITY_ACTUAL")" = "$(lc "$want")" ] && return 0
      return 1
    fi
    i=$((i + 1)); [ "$i" -lt 3 ] && sleep 1
  done
  return 2
}
