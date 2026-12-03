# counts.jq — the priority summary line, e.g. "1 P0 · 2 P1".
#   --argjson imgs {"P0": "<img…>", …}   optional: a badge image in place of the text label
#
# NB: the helper is NOT called `label` — that is a reserved keyword in jq
# (`label $out | ... break $out`) and defining it is a syntax error.

($ARGS.named.imgs // {}) as $imgs
| [ .findings[]?.severity ] as $s
| [ "P0", "P1", "P2" ]
| map( . as $k
       | ($s | map(select(. == $k)) | length) as $n
       | if $n == 0 then empty
         elif $imgs[$k] != null then "\($imgs[$k]) \($n)"
         else "\($n) \($k)" end )
| if length == 0 then "no findings" else join(" · ") end
