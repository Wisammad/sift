# outcomes.jq: what happened to every finding Sift posted on one PR.
#   jq -c --argjson pr N --slurpfile threads T.json -f outcomes.jq comments.json
# comments.json: all REST review comments of the PR; T.json: its review threads
# ({isResolved,isOutdated,comments:{nodes:[{databaseId}]}}). One object per finding.
# jq 1.6 compatible: no `label` shorthand, no 1.7-only builtins.

# Legacy replies (no standard prefix), matched on the lowercased text. Keep these small.
def fp_re: "\\b(intentional(ly)?|intended|by design|won'?t fix|will not fix|(not|isn'?t|wasn'?t) (a bug|an issue)|false positive|deliberate(ly)?|working as intended|expected behaviou?r|won'?t change|as designed)\\b|^(not a bug|false positive|not real|this is how|by design)";
def fp_not_re: "\\b(not|isn'?t|wasn'?t|un) ?(intentional|intended|deliberate|by design)|\\bnot (a )?false positive";
def nf_re: "out of scope|not changing this here|not (changing|fixing|taking) (this|it)|tracked in|follow-?up|known limit|same known";
def fixed_re: "\\b(fixed|addressed|taken|done in|good catch|you'?re right)\\b";

def norm: gsub("[‘’ʼ]"; "'") | ascii_downcase;
def ours: test("<!-- (sift|goblin|bob):");
def botlike: (((.user.type // "") | ascii_downcase) == "bot") or ((.user.login // "") | test("\\[bot\\]$"));
def siftfix: test("no longer flagged as of");
def std: (.body // "") | gsub("^\\s+"; "") | ascii_downcase
  | if test("^fixed in `?[0-9a-f]{7,}") then "FIXED"
    elif test("^false positive:") then "FALSE_POSITIVE"
    elif test("^not fixing:") then "NOT_FIXING"
    else null end;

$threads[0] as $th
| ($pr | tonumber) as $prn
| . as $all
| [ $all[] | select(.in_reply_to_id != null) ] as $replies
| [ $all[] | . as $c | select(.body != null and .in_reply_to_id == null)
  | (.body | capture("<!-- (sift|goblin|bob):finding (?<j>\\{.*?\\}) -->") // empty) as $mk
  | (try ($mk.j | fromjson) catch empty) as $pf | select(($pf | type) == "object")
  | ([ $th[] | select(any(.comments.nodes[]; .databaseId == $c.id)) ] | first) as $t
  | (if $t == null then error("no review thread for comment \($c.id) on PR \($prn)") else $t end) as $thread
  | $thread.isOutdated as $changed
  | [ $replies[] | select(.in_reply_to_id == $c.id) ] as $rs
  | [ $rs[] | select(botlike | not) | select((.body // "") | ours | not) | select((.body // "") | siftfix | not) ] as $hum
  | ($hum | sort_by(.created_at, .id)) as $humsorted
  | ([ $humsorted[] | select(std != null) ] | last) as $explicit
  | ($humsorted | last) as $lastrep
  | (if $lastrep == null then "" else ($lastrep.body | norm | gsub("\\s+"; " ")) end) as $lt
  | (any($rs[]; (.body // "") | siftfix)) as $sf
  | (if $explicit != null then { status: ($explicit | std), how: "explicit" }
     elif $sf and $changed then { status: "FIXED", how: "sift-recheck" }
     elif $sf then { status: "DISMISSED", how: "sift-recheck" }
     elif $lastrep != null and ($lt | test(fp_re)) and ($lt | test(fp_not_re) | not) then { status: "FALSE_POSITIVE", how: "legacy" }
     elif $lastrep != null and ($lt | test(nf_re)) then { status: "NOT_FIXING", how: "legacy" }
     elif $lastrep != null and ($lt | test(fixed_re)) and $changed then { status: "FIXED", how: "legacy" }
     elif $lastrep != null then { status: "REPLIED_UNCLEAR", how: "legacy" }
     elif $thread.isResolved then { status: (if $changed then "RESOLVED_SILENT_CHANGED" else "RESOLVED_SILENT_UNCHANGED" end), how: "none" }
     else { status: (if $changed then "OPEN_CHANGED" else "OPEN_UNCHANGED" end), how: "none" } end) as $r
  | ($c.body | split("\n") | map(select(test("^<sub>"))) | (last // "") | [scan("`([a-z0-9-]+/[^`]+)`") | .[0]]) as $mods
  | { pr: $prn, comment_id: $c.id, created_at: $c.created_at, path: $c.path,
      line: ($c.line // $c.original_line), severity: $pf.severity, model: ($mods | join("+")),
      verified: (if ($c.body | test("\\*\\*Checked:\\*\\*")) then "confirmed"
                 elif ($c.body | test("\\*\\*Not confirmed:\\*\\*")) then "unsure" else "none" end),
      code_changed: $changed, status: $r.status, how: $r.how,
      title: (($c.body | capture("\\*\\*(?<t>[^*\\n]{1,200})\\*\\*") | .t) // "") } ]
| .[]
