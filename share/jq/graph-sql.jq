# graph-sql.jq — the INSERTs that hand the PR's data to sqlite as escaped string literals.
# Input: the /pulls/{n}/files payload. Arg: $chg, changed-lines.jq's output.
# A path comes from GitHub and may hold a quote or a newline: '' for ', and char() for the
# newline so no line of the script can start a sqlite dot-command.

def q: "'" + (gsub("'"; "''") | gsub("\n"; "'||char(10)||'") | gsub("\r"; "'||char(13)||'")) + "'";

(.[] | "INSERT INTO prf VALUES(\(.filename | q));"),
($chg[] | "INSERT INTO chg VALUES(\(.p | q), \(.s), \(.e));")
