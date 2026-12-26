[ .[]
  | select(.patch != null)
  | .filename as $p
  | ( .patch | split("\n")
      | reduce .[] as $l ({r:0, l:0, out:[]};
          if ($l | startswith("@@")) then
            ( $l | capture("^@@ -(?<ls>[0-9]+)(,[0-9]+)? \\+(?<rs>[0-9]+)(,[0-9]+)? @@") ) as $h
            | .l = ($h.ls | tonumber) | .r = ($h.rs | tonumber)
          elif ($l | startswith("\\")) then .
          elif ($l | startswith("+")) then .out += [{p:$p, s:"RIGHT", n:.r}] | .r += 1
          elif ($l | startswith("-")) then .out += [{p:$p, s:"LEFT",  n:.l}] | .l += 1
          else .out += [{p:$p, s:"RIGHT", n:.r}, {p:$p, s:"LEFT", n:.l}] | .r += 1 | .l += 1
          end)
      | .out )
]
| flatten
| map("\(.p) \(.s) \(.n)")
| unique
