def strip_block($name):
  gsub("<!--\\s*" + $name + "\\s*-->[\\s\\S]*?<!--\\s*/" + $name + "\\s*-->"; "");

def clean:
    strip_block("greptile_comment")
  | strip_block("coderabbit_comment")
  | strip_block("copilot_comment")
  | strip_block("sourcery_comment")
  | gsub("<a[^>]*href=\"[^\"]*[?&]prompt=[^\"]*\"[^>]*>[\\s\\S]*?</a>"; "")
  | gsub("<a[^>]*href=\"[^\"]{300,}\"[^>]*>[\\s\\S]*?</a>"; "")
  | gsub("<picture>[\\s\\S]*?</picture>"; "")
  | gsub("<img[^>]*>"; "")
  | gsub("<source[^>]*>"; "")
  | gsub("<!--[\\s\\S]*?-->"; "")
  | gsub("https?://[^\\s)\"]{300,}"; "[long link removed]")
  | gsub("[ \\t]+\n"; "\n")
  | gsub("\n{3,}"; "\n\n")
  | sub("^\\s+"; "")
  | sub("\\s+$"; "");

(.body // "") | clean
