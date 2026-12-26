($ok[0]) as $set
| def has_anchor($p; $s; $l):
    ($p != null) and ($l != null) and (($set | index("\($p) \($s) \($l)")) != null);

  .findings
  | map(
      . as $f
      | ($f.side // "RIGHT") as $side
      | ($f.start_side // $side) as $sside
      | . + { _ok: (
            has_anchor($f.path; $side; $f.line)
            and (($f.start_line == null) or has_anchor($f.path; $sside; $f.start_line))
        )}
    )
  | { inline:  [ .[] | select(._ok and .severity != "P2")       | del(._ok) ],
      demoted: [ .[] | select((._ok | not) and .severity != "P2") | del(._ok) ],
      minor:   [ .[] | select(.severity == "P2")                  | del(._ok) ] }
