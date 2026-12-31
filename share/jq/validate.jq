def bad($m): ("VALIDATE: " + $m) | halt_error(3);

if type != "object" then bad("root is not an object") else . end
| if (.schema_version // 1) != 1 then bad("unsupported schema_version \(.schema_version)") else . end
| if (.summary | type) != "string" then bad("summary is not a string") else . end
| if (.findings | type) != "array" then bad("findings is not an array") else . end
| if (.suggested_verdict != null) and ((.suggested_verdict | type) != "string")
  then bad("suggested_verdict is not a string") else . end
| if (.intent_note != null) and ((.intent_note | type) != "object")
  then bad("intent_note is neither object nor null") else . end
| if (.idea_note != null) and ((.idea_note | type) != "object")
  then bad("idea_note is neither object nor null") else . end
| if (.lint_note != null) and ((.lint_note | type) != "object")
  then bad("lint_note is neither object nor null") else . end
| ( [ .findings[]
    | if (.severity | IN("P0","P1","P2")) | not
        then bad("finding.severity=\(.severity)") else . end
    | if (.kind | IN("bug","security","cost","rule","question","yap","cant-fail","flaky","stale-doc","idea","reuse")) | not
        then bad("finding.kind=\(.kind)") else . end
    | if (.body | type) != "string" or ((.body | length) == 0)
        then bad("finding.body is empty") else . end
    | if (.title != null) and ((.title | type) != "string")
        then bad("finding.title is not a string") else . end
    | if (.path != null) and ((.path | type) != "string")
        then bad("finding.path is not a string") else . end
    | if (.line != null) and ((.line | type) != "number")
        then bad("finding.line is not a number") else . end
    | if (.start_line != null) and ((.start_line | type) != "number")
        then bad("finding.start_line is not a number") else . end
  ] ) as $_
| .
