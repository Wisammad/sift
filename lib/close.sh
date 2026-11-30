#!/usr/bin/env bash
# close.sh — `sift close`: answer one finding on a PR and resolve its thread.
# The reply prefixes below are read by measuring tools and by prior-findings.jq.

# cmd_close <PR URL> <comment-id> fixed <sha> | false-positive <why> | not-fixing <why>
cmd_close() {
  local url="${1:-}" cid="${2:-}" kind="${3:-}" parsed slug pr arg body prefix
  shift 3 2>/dev/null || shift $#
  arg="$*"
  case "$kind" in
    fixed)          printf '%s' "$arg" | grep -qE '^[0-9a-fA-F]{7,40}$' \
                      || { echo "sift close: 'fixed' needs a 7-40 hex sha, got '$arg'" >&2; return 2; }
                    prefix="Fixed in "; body="Fixed in $arg." ;;
    false-positive) prefix="False positive:"; body="False positive: $arg" ;;
    not-fixing)     prefix="Not fixing:"; body="Not fixing: $arg" ;;
    *) echo "sift close: kind must be fixed, false-positive or not-fixing, got '$kind'" >&2; return 2 ;;
  esac
  [ "$kind" = fixed ] || [ -n "$(printf '%s' "$arg" | tr -d '[:space:]')" ] \
    || { echo "sift close: '$kind' needs a reason" >&2; return 2; }
  parsed="$(parse_pr_url "$url")"
  [ -n "$parsed" ] || { echo "sift close: not a GitHub pull request URL: $url" >&2; return 2; }
  slug="${parsed% *}"; pr="${parsed##* }"
  printf '%s' "$cid" | grep -qE '^[1-9][0-9]*$' \
    || { echo "sift close: comment id must be a number, got '$cid'" >&2; return 2; }

  engine_auth >&2 || { echo "sift close: could not authenticate" >&2; return 1; }

  local all comment thread th_id th_resolved latest
  all="$(gh api --paginate --slurp "repos/$slug/pulls/$pr/comments?per_page=100" | jq -c 'add // []')" \
    || { echo "sift close: could not read the comments of $slug#$pr" >&2; return 1; }
  comment="$(printf '%s' "$all" | jq -c --argjson c "$cid" '[ .[] | select(.id == $c) ] | first // empty')"
  [ -n "$comment" ] || { echo "sift close: comment $cid is not a review comment on $slug#$pr" >&2; return 1; }
  printf '%s' "$comment" | jq -e '.in_reply_to_id == null' >/dev/null \
    || { echo "sift close: comment $cid is a reply, not the root of a thread" >&2; return 1; }
  printf '%s' "$comment" | jq -e --arg re "<!-- ($SIFT_MARKER_NS|$SIFT_MARKER_NS_LEGACY):finding " \
    '(.body // "") | test($re)' >/dev/null \
    || { echo "sift close: comment $cid is not a $SIFT_NAME finding" >&2; return 1; }

  thread="$(gh_thread_for_comment "$slug" "$pr" "$cid")" \
    || { echo "sift close: no review thread found for comment $cid" >&2; return 1; }
  th_id="${thread%% *}"; th_resolved="${thread##* }"
  # Skip only when the latest decision on the thread is this exact one: an older reply
  # with the same prefix must not hide a later, different decision.
  latest="$(printf '%s' "$all" | jq -r --argjson c "$cid" \
    '[ .[] | select(.in_reply_to_id == $c and ((.body // "") | test("^(Fixed in |False positive:|Not fixing:)"))) ]
     | sort_by(.id) | last | .body // ""')"

  if [ "$latest" != "$body" ]; then
    gh api -X POST "repos/$slug/pulls/$pr/comments/$cid/replies" -f body="$body" --silent >/dev/null \
      || { echo "sift close: could not post the reply on comment $cid" >&2; return 1; }
  fi
  if [ "$th_resolved" != true ]; then
    gh_resolve_thread "$th_id" \
      || { echo "sift close: could not resolve the thread of comment $cid" >&2; return 1; }
  fi
  echo "closed comment $cid on $slug#$pr ($kind)"
}
