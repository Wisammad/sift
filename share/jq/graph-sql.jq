def q: "'" + (gsub("'"; "''") | gsub("\n"; "'||char(10)||'") | gsub("\r"; "'||char(13)||'")) + "'";

(.[] | "INSERT INTO prf VALUES(\(.filename | q));"),
($chg[] | "INSERT INTO chg VALUES(\(.p | q), \(.s), \(.e));")
