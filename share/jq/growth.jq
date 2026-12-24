([.[] | select(.filename | test("(^|/)(docs?|__tests__|tests?|specs?|fixtures|generated|_generated|node_modules|vendor|dist)/|[._-](test|spec|generated|gen|min|g|freezed)\\.|(^|/)test_|[._]pb2?\\.|\\.(md|mdx|rst|txt|json|jsonl|ya?ml|svg|csv|snap|sum|lockb?)$"; "i") or test("Tests?\\.") | not)
  | .additions] | add // 0) as $now
| (if $first == "" then $now else ($first | tonumber) end) as $first
| {first: $first, now: $now, grew: ($now * 10 >= $first * 14 and $now - $first >= 50)}
