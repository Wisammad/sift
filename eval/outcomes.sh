#!/usr/bin/env bash
# outcomes.sh — what happened to every finding Sift posted on merged PRs.
#
#   eval/outcomes.sh <owner/repo> <merged-since YYYY-MM-DD> [merged-until YYYY-MM-DD] <out-dir>
#
# Reads GitHub only (PR list, review comments, review threads); posts nothing.
# Raw JSON is cached in <out-dir>/raw/, so a re-run only fetches what is missing.
# Writes <out-dir>/findings.csv and <out-dir>/summary.txt (also printed).
# The classification rules live in outcomes.jq.

set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die() { echo "outcomes: $*" >&2; exit 1; }

# internal worker: fetch + cache one PR (run in parallel through xargs)
if [ "${1:-}" = "--fetch-one" ]; then
  repo="$2"; n="$3"; raw="$4"
  owner="${repo%%/*}"; name="${repo##*/}"
  if [ ! -s "$raw/$n.comments.json" ]; then
    gh api --paginate "repos/$repo/pulls/$n/comments?per_page=100" | jq -s 'add // []' > "$raw/$n.comments.tmp" \
      && mv "$raw/$n.comments.tmp" "$raw/$n.comments.json" || { echo "outcomes: comments of #$n failed" >&2; exit 1; }
  fi
  if [ ! -s "$raw/$n.threads.json" ]; then
    : > "$raw/$n.threads.tmp"; cursor=""
    while :; do
      page="$(gh api graphql -F n="$n" -f owner="$owner" -f name="$name" -f cursor="$cursor" -f query='
        query($owner:String!,$name:String!,$n:Int!,$cursor:String){repository(owner:$owner,name:$name){pullRequest(number:$n){
          reviewThreads(first:100, after:$cursor){pageInfo{hasNextPage endCursor} nodes{isResolved isOutdated comments(first:1){nodes{databaseId}}}}}}}')" \
        || { echo "outcomes: threads of #$n failed" >&2; exit 1; }
      printf '%s\n' "$page" | jq -c '.data.repository.pullRequest.reviewThreads.nodes' >> "$raw/$n.threads.tmp"
      [ "$(printf '%s' "$page" | jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.hasNextPage')" = "true" ] || break
      cursor="$(printf '%s' "$page" | jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.endCursor')"
    done
    jq -s 'add // []' "$raw/$n.threads.tmp" > "$raw/$n.threads.json" && rm "$raw/$n.threads.tmp" \
      || { rm -f "$raw/$n.threads.json"; echo "outcomes: merging the threads of #$n failed" >&2; exit 1; }
  fi
  exit 0
fi

usage="usage: outcomes.sh <owner/repo> <since YYYY-MM-DD> [until YYYY-MM-DD] <out-dir>"
case $# in
  3) repo="$1"; since="$2"; until="$(date -u +%F)"; out="$3" ;;
  4) repo="$1"; since="$2"; until="$3"; out="$4" ;;
  *) die "$usage" ;;
esac
case "$repo" in */*) ;; *) die "$usage" ;; esac
command -v gh >/dev/null && command -v jq >/dev/null || die "gh and jq are required"
# The cache is per repository: PR numbers and date windows mean nothing across repos.
raw_rel="raw/$(printf '%s' "$repo" | tr '/' '_')"
mkdir -p "$out/$raw_rel"; out="$(cd "$out" && pwd)"; raw="$out/$raw_rel"

addday() { jq -nr --arg d "$1" --argjson n "$2" '($d + "T00:00:00Z" | fromdate) + $n * 86400 | todate | .[0:10]'; }

# PR list, one search per 7-day window (a search returns at most 1000)
today="$(date -u +%F)"; echo "[]" > "$out/prs.all"
a="$since"
while [ "$a" \< "$until" ] || [ "$a" = "$until" ]; do
  b="$(addday "$a" 6)"; [ "$b" \> "$until" ] && b="$until"
  f="$raw/prs-$a-$b.json"
  if [ ! -s "$f" ] || [ "$b" \> "$today" ] || [ "$b" = "$today" ]; then
    gh pr list -R "$repo" --state merged --search "merged:$a..$b" --limit 1000 \
      --json number,additions,deletions,mergedAt > "$f.tmp" || die "PR list $a..$b failed"
    mv "$f.tmp" "$f"
  fi
  [ "$(jq length "$f")" -lt 1000 ] || die "window $a..$b hit the 1000-result cap; use shorter windows"
  jq -s 'add' "$out/prs.all" "$f" > "$out/prs.tmp" && mv "$out/prs.tmp" "$out/prs.all"
  a="$(addday "$b" 1)"
done
jq 'unique_by(.number)' "$out/prs.all" > "$out/prs.json"; rm "$out/prs.all"
total_prs="$(jq length "$out/prs.json")"
echo "outcomes: $total_prs PRs merged $since..$until in $repo" >&2

# raw comments + threads, 4 PRs at a time
jq -r '.[].number' "$out/prs.json" | xargs -P 4 -I{} "$here/outcomes.sh" --fetch-one "$repo" {} "$raw" \
  || die "fetching failed; re-run to resume from the cache"

# classify
: > "$out/findings.jsonl"
for n in $(jq -r '.[].number' "$out/prs.json"); do
  jq -c --argjson pr "$n" --slurpfile threads "$raw/$n.threads.json" -f "$here/outcomes.jq" "$raw/$n.comments.json" \
    >> "$out/findings.jsonl" || die "classifying PR #$n failed"
done
missing="$(jq -s '[.[] | select(.missing) | "#\(.pr) comment \(.comment_id)"] | join(", ")' -r "$out/findings.jsonl")"
[ -z "$missing" ] || die "no review thread found for: $missing (stale cache? delete $raw and re-run)"
{ echo "pr,comment_id,created_at,path,line,severity,kind,model,verified,code_changed,status,how,title"
  jq -r '[.pr,.comment_id,.created_at,.path,.line,.severity,.kind,.model,.verified,.code_changed,.status,.how,.title] | @csv' "$out/findings.jsonl"
} > "$out/findings.csv"

# summary
jq -rs --slurpfile prs "$out/prs.json" --arg repo "$repo" --arg since "$since" --arg until "$until" '
def pct(n; d): if d == 0 then "n/a" else "\(((n * 1000 / d) | round) / 10)%" end;
def cnt(s): map(select(.status == s)) | length;
def decided: map(select(.status | test("^(OPEN|RESOLVED_SILENT|REPLIED_UNCLEAR)") | not)) | length;
def prec: (cnt("FIXED") + cnt("NOT_FIXING")) as $f | ($f + cnt("FALSE_POSITIVE")) as $d | pct($f; $d);
def statuses: ["FIXED","FALSE_POSITIVE","NOT_FIXING","REPLIED_UNCLEAR","RESOLVED_SILENT","OPEN"];
def pad(n): tostring | . + (" " * (n - length));
def row($name; $g): "\($name | pad(34)) n=\($g | length | pad(5)) " + ([statuses[] as $s | ($g | cnt($s)) as $c | select($c > 0) | "\($s)=\($c)"] | join(" ")) + "  precision=\($g | prec) decided=\(pct($g | decided; $g | length))";
def by(f): . as $all | ([.[] | f] | unique) | map(. as $k | row($k; $all | map(select(f == $k))));
. as $f | $prs[0] as $p
| ($p | map(.additions + .deletions) | add // 0) as $lines
| "Sift outcomes  \($repo)  merged \($since)..\($until)",
  "PRs merged: \($p | length)   findings: \($f | length)   PRs with a finding: \($f | map(.pr) | unique | length)",
  "findings per PR: \(if ($p|length) == 0 then "n/a" else (($f | length) * 100 / ($p | length) | round) / 100 end)   per 1000 changed lines: \(if $lines == 0 then "n/a" else (($f | length) * 10000 / $lines | round) / 10 end)   (\($lines) lines)",
  "",
  "STATUS (count, share)",
  (statuses[] as $s | "  \($s | pad(28)) \($f | cnt($s) | pad(5)) \(pct($f | cnt($s); $f | length))"),
  "  how: " + ($f | group_by(.how) | map("\(.[0].how)=\(length)") | join(" ")),
  "",
  "precision proxy = (FIXED + NOT_FIXING) / (FIXED + NOT_FIXING + FALSE_POSITIVE) = \($f | prec)",
  "decided share   = all but OPEN*, REPLIED_UNCLEAR, RESOLVED_SILENT* / total = \(pct($f | decided; $f | length))",
  "",
  "BY SEVERITY", ($f | by(.severity))[],
  "",
  "BY KIND (markers from before kinds existed count as bug)", ($f | by(.kind))[],
  "",
  "BY REVIEWER MODEL (a finding found by two models counts for each)",
  ([$f[] | . as $r | (if .model == "" then ["(unknown)"] else (.model | split("+")) end)[] | {m: ., r: $r}] | group_by(.m)
    | map(row(.[0].m; map(.r)))[]),
  "",
  "BY VERIFIER", ($f | by(.verified))[],
  "",
  "Method limits:",
  "- code_changed is GitHub'"'"'s outdated flag (the commented lines changed after the comment): a proxy for \"fixed\", it also fires on unrelated edits and refactors.",
  "- Only replies starting Fixed in <sha> / False positive: / Not fixing: are exact; older replies are matched by regexes (how=legacy) and can be wrong.",
  "- Old free-text replies (how=legacy): FIXED audited 16/16, but FALSE_POSITIVE vs NOT_FIXING swapped in 5 of 12 (both open with \"not changing\"). Replies written by sift close (how=explicit) have no such ambiguity.",
  "- Findings Sift could only put in a review body (no line to anchor) have no thread, so they carry no outcome and are not counted.",
  "- OPEN has no reply: audited, most with code_changed were fixed silently and most without it were ignored, but the flag misfires both ways, so OPEN is never counted as either.",
  "- Only PRs merged in the window count; findings on closed or open PRs are not seen. Findings carry no ground truth, so precision is a proxy."
' "$out/findings.jsonl" | tee "$out/summary.txt"
