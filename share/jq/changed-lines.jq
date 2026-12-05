# changed-lines.jq — the NEW-file lines a PR touches, as ranges.
# Input: the /pulls/{n}/files payload as an array. Output: [{p, s, e}] (path, first, last line).
#
# An added (+) line counts. A run of removed (-) lines counts once, at the new-file line
# where the deletion happened, so a deletion-only hunk still lands in its enclosing symbol.
# Context lines are not changes.

[ .[]
  | select(.patch != null)
  | .filename as $p
  | ( .patch | split("\n")
      | reduce .[] as $l ({r:0, del:false, out:[]};
          if ($l | startswith("@@")) then
            ( $l | capture("^@@ -[0-9]+(,[0-9]+)? \\+(?<rs>[0-9]+)(,[0-9]+)? @@") ) as $h
            | .r = ($h.rs | tonumber) | .del = false
          elif ($l | startswith("\\")) then .
          elif ($l | startswith("+")) then .out += [.r] | .r += 1 | .del = false
          elif ($l | startswith("-")) then (if .del then . else .out += [.r] | .del = true end)
          else .r += 1 | .del = false
          end)
      | .out | map(if . < 1 then 1 else . end) | unique ) as $lines
  | reduce $lines[] as $n ([];
      if length > 0 and .[length - 1].e + 1 >= $n then .[length - 1].e = $n
      else . + [{p: $p, s: $n, e: $n}] end)
]
| flatten
