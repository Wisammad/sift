# growth.jq — code lines a PR adds now, against its first review. Input: the /pulls/{n}/files payload.
# "A lot" is 1.4 times as many and 50 more: small PRs double on one fix, big ones gain 50 lines for good reasons.
([.[] | select(.filename | test("(^|/)(__tests__|tests?|specs?|fixtures|generated|_generated|node_modules|vendor|dist)/|[._-](test|spec|generated|gen|min)\\.|(^|/)test_|[.-]lock|lock\\.|\\.(md|mdx|txt|json|jsonl|ya?ml|svg|csv|snap|sum)$"; "i") | not)
  | .additions] | add // 0) as $now
| (if $first == "" then $now else ($first | tonumber) end) as $first
| {first: $first, now: $now, grew: ($now * 10 >= $first * 14 and $now - $first >= 50)}
