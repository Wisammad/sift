def sevrank:
  { "P0": 0, "P1": 1, "P2": 2 }[.] // 9;

def canon_intent:
  (. // "unknown" | ascii_downcase) as $v
  | if   ($v | test("no.?ticket|none|n/?a"))                 then "no_ticket"
    elif ($v | test("diverg|deviat|mismatch|unmet|\\bnot\\b|\\bno\\b|does ?not|fail")) then "diverges"
    elif ($v | test("partial|incomplete|mostly"))            then "partial"
    elif ($v | test("fulfil|match|satisf|\\byes\\b|\\bmet\\b|complete|deliver")) then "fulfils"
    else "unknown" end;
def canon_suggested:
  (. // "comment" | ascii_downcase) as $s
  | if   ($s | test("approv"))               then "approve"
    elif ($s | test("request|change|block")) then "request_changes"
    else "comment" end;

{
  schema_version: 1,
  summary: (.summary // ""),
  suggested_verdict: (.suggested_verdict | canon_suggested),
  fixed_prior: ([ .fixed_prior[]? | strings | select(test("^[0-9a-f]{6,64}$")) ] | unique | .[0:50]),
  intent_note: (
    if (.intent_note | type) == "object" then
      { issue:   (.intent_note.issue // ""),
        verdict: (.intent_note.verdict | canon_intent),
        body:    (.intent_note.body // "") }
    else null end
  ),
  idea_note: (
    if (.idea_note | type) == "object" and ((.idea_note.verdict // "") | IN("aligned","drifting","against"))
       and ((.idea_note.body // "") | type) == "string" then
      { verdict: .idea_note.verdict, body: (.idea_note.body // "") }
    else null end
  ),
  lint_note: (
    if (.lint_note | type) == "object"
       and ([.lint_note.rule, .lint_note.example, .lint_note.checked] | all(type == "string" and test("\\S")))
       and (.lint_note.example | test("\\S:[0-9]")) then
      (.lint_note | {rule, example, checked})
    else null end
  ),
  findings: (
    [ .findings[]?
      | select((.body // "") != "")
      | {
          path:       (.path // null),
          line:       (if (.line | type) == "number" and .line > 0 then (.line | floor) else null end),
          start_line: (if (.start_line | type) == "number" and .start_line > 0 then (.start_line | floor) else null end),
          side:       (if (.side // "RIGHT") == "LEFT" then "LEFT" else "RIGHT" end),
          start_side: (if (.start_side // null) == "LEFT" then "LEFT" else null end),
          severity:   .severity,
          kind:       .kind,
          title:      ((.title // (.body | split("\n")[0])) | .[0:120]),
          body:       (.body | ltrimstr("\n") | rtrimstr("\n")),
          suggestion: (if (.suggestion // "") == "" then null else .suggestion end)
        }
      | if (.start_line != null and .line != null and .start_line >= .line)
        then .start_line = null | .start_side = null else . end
      | if (.start_line != null and .start_side == null) then .start_side = .side else . end
      | . + { idRaw: ((.path // "repo") + "\n" + (.title | ascii_downcase)) }
    ]
    | unique_by(.idRaw)
    | sort_by([ (.severity | sevrank), (.kind == "yap"), (.path // ""), (.line // 0) ])
  )
}
