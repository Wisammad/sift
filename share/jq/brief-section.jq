# The project brief as a prompt section. Input: the brief. --slurpfile files: files.json.
# A scope is one or more globs joined by commas; `**` crosses directories, a glob with no `/` matches at any depth.
def globs: split(",(?![^{}]*\\})"; null) | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""));
def toregex:
  (if contains("/") then . else "**/" + . end)
  | gsub("(?<c>[\\\\.+()\\[\\]^$|])"; "\\\(.c)")
  | gsub("\\*\\*/"; "\u0001") | gsub("\\*\\*"; "\u0002") | gsub("\\*"; "[^/]*") | gsub("\\?"; "[^/]")
  | gsub("\u0001"; "(.*/)?") | gsub("\u0002"; ".*")
  | gsub("\\{"; "(") | gsub("\\}"; ")") | gsub(","; "|")
  | "^" + . + "$";
def covers($s): ($s | globs | map(toregex)) as $r
  | ([$r[] | . as $x | "" | test($x)] | length) as $compiled   # every glob compiles, not only up to a match
  | any($files[0][].filename; . as $f | any($r[]; . as $x | $f | test($x)));
# The docs that describe a changed file and are not themselves changed: the ones that may now be stale.
def staledocs: (.docs // []) | map(select(covers(.covers | join(","))
  and (.path as $p | any($files[0][].filename; . == $p) | not)));
def cite: " (`" + . + "`)";
def scoped: (.scope // "") != "";
(.rules // []) as $rules
| ($rules | map(select(scoped | not))) as $general
| ($rules | map(select(scoped and covers(.scope)))) as $here
| [
    "## What this project says about itself",
    "",
    "Learned from the project's own written rules on its base branch, which this pull request cannot change. Open a cited file to read the rule in full.",
    "",
    .about,
    "",
    (if (.core | length) > 0 then
      "### The core: what does not change", "",
      (.core[] | "- " + .text + (.source | cite)), ""
    else empty end),
    (if ($general | length) > 0 then
      "### Rules for every file", "",
      ($general[] | "- [" + .topic + "] " + .text + (.source | cite)), ""
    else empty end),
    (if ($here | length) > 0 then
      "### Rules for the files this pull request changes", "",
      ($here[] | "- [" + .topic + "] " + .text + (.source | cite) + " (applies to `" + .scope + "`)"), ""
    else empty end),
    (if $staledoc and (staledocs | length) > 0 then
      "### Docs that describe the changed code and are not in this PR", "",
      (staledocs[] | "- `" + .path + "`"), ""
    else empty end),
    (if (.observed | length) > 0 then
      "### Seen in the code, not written down", "",
      "These are habits of the code, not rules the project wrote. A finding against one can only be P2.", "",
      (.observed[] | "- " + .text + (.evidence | cite)), ""
    else empty end)
  ] | join("\n")
