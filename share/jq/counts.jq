($ARGS.named.imgs // {}) as $imgs
| [ .findings[]?.severity ] as $s
| [ "P0", "P1", "P2" ]
| map( . as $k
       | ($s | map(select(. == $k)) | length) as $n
       | if $n == 0 then empty
         elif $imgs[$k] != null then "\($imgs[$k]) \($n)"
         else "\($n) \($k)" end )
| if length == 0 then "no findings" else join(" · ") end
