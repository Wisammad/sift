# outcomes.jq: what happened to every finding Sift posted on one PR.
#   jq -c --argjson pr N --slurpfile threads T.json -f outcomes.jq comments.json
# comments.json: all REST review comments of the PR; T.json: its review threads
# ({isResolved,isOutdated,comments:{nodes:[{databaseId}]}}). One object per finding.
# jq 1.6 compatible: no `label` shorthand, no 1.7-only builtins.

# Legacy replies (no standard prefix), matched on the lowercased text. Keep these small.
def fp_re: "\\b(intentional(ly)?|intended|by design|(not|isn'?t|wasn'?t) (a bug|an issue)|false positive|deliberate(ly)?|working as intended|expected behaviou?r|as designed)\\b|^(not a bug|false positive|not real|this is how|by design)";
# Says the finding itself is wrong; checked before the not-fixing words, which such replies often also use.
def fp_strong_re: "(don'?t|doesn'?t|does not) apply|is not (the|a) rule|\\b(not|isn'?t|wasn'?t) (a bug|an issue)\\b|false positive|^not real";
def fp_not_re: "\\b(not|isn'?t|wasn'?t|un) ?(intentional|intended|deliberate|by design)|\\bnot (a )?false positive";
def nf_re: "out of scope|not changing this here|not (changing|fixing|taking) (this|it)|^not changing|tracked in|follow-?up|known limit|same known|not biting|leaving it|no tests added|owner explicitly|not worth it|keeping (the|it)|pre-existing|not this pr|its own issue|not (scoping|narrowing)|won'?t (fix|change)|will not fix";
def fixed_re: "\\b(fixed|addressed|taken|done in|good catch|you'?re right)\\b";
# A reply that names the fixing commit or PR, or opens with "real", is a fix wherever it landed.
def fixed_cited_re: "\\bfixed (in )?\\(?(#[0-9]+|`?[0-9a-f]{7,})";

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
  # jq 1.6 drops an error() raised after a try in the same pipeline, so a missing thread
  # is a marked row instead; outcomes.sh fails on it.
  | ($t // {missing: true, isOutdated: false, isResolved: false}) as $thread
  | $thread.isOutdated as $changed
  | [ $replies[] | select(.in_reply_to_id == $c.id) ] as $rs
  | [ $rs[] | select(botlike | not) | select((.body // "") | ours | not) | select((.body // "") | siftfix | not) ] as $hum
  | ($hum | sort_by(.created_at, .id)) as $humsorted
  | ([ $humsorted[] | select(std != null) ] | last) as $explicit
  | ($humsorted | last) as $lastrep
  | (if $lastrep == null then "" else ($lastrep.body | norm | gsub("\\s+"; " ")) end) as $lt
  | (any($rs[]; (.body // "") | siftfix)) as $sf
  | (if $explicit != null then { status: ($explicit | std), how: "explicit" }
     # Sift's own re-check: audited 5/5 real fixes, often on other lines or files, so the
     # outdated flag is not required (it misses those and fires on mere line shifts).
     elif $sf then { status: "FIXED", how: "sift-recheck" }
     elif $lastrep != null and ($lt | test(fixed_cited_re)) then { status: "FIXED", how: "legacy" }
     elif $lastrep != null and ($lt | test(fp_strong_re)) and ($lt | test(fp_not_re) | not) then { status: "FALSE_POSITIVE", how: "legacy" }
     elif $lastrep != null and ($lt | test(nf_re)) then { status: "NOT_FIXING", how: "legacy" }
     elif $lastrep != null and ($lt | test(fp_re)) and ($lt | test(fp_not_re) | not) then { status: "FALSE_POSITIVE", how: "legacy" }
     # "real: ..." after the not-fixing checks, so "real, but not fixing" is not a fix.
     elif $lastrep != null and ($lt | test("^real\\b")) then { status: "FIXED", how: "legacy" }
     elif $lastrep != null and ($lt | test(fixed_re)) and $changed then { status: "FIXED", how: "legacy" }
     elif $lastrep != null then { status: "REPLIED_UNCLEAR", how: "legacy" }
     elif $thread.isResolved then { status: "RESOLVED_SILENT", how: "none" }
     else { status: "OPEN", how: "none" } end) as $r
  | ($c.body | split("\n") | map(select(test("^<sub>"))) | (last // "") | [scan("`([a-z0-9-]+/[^`]+)`") | .[0]]) as $mods
  | { pr: $prn, comment_id: $c.id, created_at: $c.created_at, path: $c.path,
      line: ($c.line // $c.original_line), severity: $pf.severity, kind: ($pf.kind // "bug"), model: ($mods | join("+")),
      verified: (if ($c.body | test("\\*\\*Checked:\\*\\*")) then "confirmed"
                 elif ($c.body | test("\\*\\*Not confirmed:\\*\\*")) then "unsure" else "none" end),
      code_changed: $changed, status: $r.status, how: $r.how, missing: ($thread.missing // false),
      title: (($c.body | capture("\\*\\*(?<t>[^*\\n]{1,200})\\*\\*") | .t) // "") } ]
| .[]
