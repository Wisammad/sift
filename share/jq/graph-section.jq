# graph-section.jq — the "where the changed code is used" prompt section.
# Input: rows [{id,name,kind,fp,sl,src,ln}], one per use of a changed symbol from a file the
# PR does not change. Args: $max (byte budget, whole section), $files (files listed per symbol).

def n($k; $w): "\($k) \(if $k == 1 then $w else $w + "s" end)";

"## Where the changed code is used\n\nFrom a code graph of the PR head. Only uses in files this PR does not change are listed (the diff shows the rest). It misses uses through generated or string references (such as `api.module.fn`) and dynamic calls: search for those, and open the files to confirm.\n" as $head
| ( group_by(.id)
    | map( . as $rows
        | ($rows | map([.src, .ln]) | unique | length) as $uses
        | ($rows | map({f: .src, l: .ln}) | unique
            | group_by(.f) | map({f: .[0].f, ls: (map(.l) | sort)})) as $by
        | { files: ($by | length), uses: $uses, name: $rows[0].name,
            text: ( "\n### `\($rows[0].name)` (\($rows[0].kind), \($rows[0].fp):\($rows[0].sl)) — \(n($uses; "use")) in \(n($by | length; "file"))\n"
              + ( $by[:$files] | map("- \(.f):\(.ls | map(tostring) | join(", "))\n") | join("") )
              + ( if ($by | length) > $files then "- … and \(($by | length) - $files) more files\n" else "" end) ) } )
    | sort_by([-.files, -.uses, .name]) ) as $syms
| if ($syms | length) == 0 then $head + "\nThe graph finds no use of the changed code outside this PR.\n"
  else
    reduce $syms[] as $s ({txt: $head, used: ($head | utf8bytelength), left: 0};
      if .used + ($s.text | utf8bytelength) <= $max - 64 then   # 64 keeps room for the left-out line
        .txt += $s.text | .used += ($s.text | utf8bytelength)
      else .left += 1 end)
    | .txt + (if .left > 0 then "\n\(n(.left; "more symbol")) left out (graph.maxBytes).\n" else "" end)
  end
