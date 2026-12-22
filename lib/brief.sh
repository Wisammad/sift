#!/usr/bin/env bash
# brief.sh — what a repo says about itself, learned once per sweep from its BASE branch.
# A PR cannot change the rules it is judged by, and nothing is kept between sweeps.

# Sources are copied from the base branch under these caps. 40000 bytes is about 10k tokens a
# file; 400000 is about 100k tokens of sources the builder may open (it reads only what it needs).
BRIEF_MAX_FILE_BYTES=40000
BRIEF_MAX_TOTAL_BYTES=400000

# brief_sources <base clone> <ref> — the repo's own written guidance, most binding first, one
# path per line. No AI. Review skills are every SKILL.md with "review" in its path: a superset of
# what prompt_discover ranks, which then picks among the copies.
brief_sources() {
  git -C "$1" -c core.quotepath=false ls-tree -r --name-only "$2" | awk '
    /(^|\/)(node_modules|vendor)\// { next }
    /(^|\/)(AGENTS|CLAUDE)\.md$/ || /^\.cursor\/rules\/.*\.mdc?$/ || /^\.agents\/rules\/.*\.md$/ \
      || /^\.github\/(copilot-instructions|PULL_REQUEST_REVIEW|CODE_REVIEW)\.md$/ || /^\.sift\/config\.json$/ \
      || (/^\.agents\/skills\/.*SKILL\.md$/ && tolower($0) ~ /review/) { print "1\t" $0; next }
    /^(CONTRIBUTING|README)\.md$/ { print "2\t" $0; next }
    /^docs\/.*\.md$/ { print "3\t" $0 }
  ' | LC_ALL=C sort -t "$(printf '\t')" -k1,1n -k2 | cut -f2
}

# brief_globs <file> — the globs a rule file scopes itself to (`paths:` or `globs:` in its front
# matter, a list or one inline value), one per line.
brief_globs() {
  awk -v q="'" '
    function clean(v) { gsub("^[ \t\"" q "]+|[ \t\"" q "]+$", "", v); return v }
    { sub(/[ \t\r]+$/, "") }
    /^---[ \t]*$/ { fm++; if (fm == 2) exit; next }
    fm != 1 { exit }
    { sub(/[ \t]+#.*$/, "") }
    inlist && /^[ \t]*$/ { next }
    inlist && /^[ \t]*-[ \t]/ { v = $0; sub(/^[ \t]*-[ \t]+/, "", v); print clean(v); next }
    { inlist = 0 }
    /^(paths|globs):/ {
      v = $0; sub(/^(paths|globs):[ \t]*/, "", v)
      if (v == "") { inlist = 1; next }
      gsub(/^\[|\]$/, "", v); n = split(v, a, /,/)
      for (i = 1; i <= n; i++) if (clean(a[i]) != "") print clean(a[i])
    }' "$1"
}

# brief_cite_ok <root> <path:line> — the file exists under <root> and the line is inside it.
brief_cite_ok() {
  local root="$1" path="${2%:*}" line="${2##*:}"
  case "$path" in /*|..|../*|*/..|*/../*|./*|*/./*|*//*) return 1 ;; esac
  case "$line" in ''|*[!0-9]*) return 1 ;; esac
  [ -f "$root/$path" ] || return 1
  [ "$line" -ge 1 ] && [ "$line" -le "$(awk 'END { print NR }' "$root/$path")" ]
}

# brief_check <brief.json> <sources dir> <code dir> — shape, then every citation. A `source` is
# checked against the base-branch copy, an `evidence` against the PR checkout. BRIEF_ERR names every bad one.
brief_check() {
  local f="$1" src="$2" code="$3" c bad=""
  jq -e '(.about | type == "string" and length > 0)
    and (.core | type == "array" and all(.[]; (.text | type == "string") and (.source | type == "string" and length > 0)))
    and (.rules | type == "array" and all(.[]; (.text | type == "string") and (.source | type == "string" and length > 0)
        and ((.scope | type) | IN("string", "null")) and (.topic | IN("comment", "test", "types", "errors", "docs", "other"))))
    and (.docs | type == "array" and all(.[]; (.path | type == "string") and (.covers | type == "array")))
    and (.observed | type == "array" and all(.[]; (.text | type == "string") and (.evidence | type == "string" and length > 0)))' \
    "$f" >/dev/null 2>&1 || { BRIEF_ERR="the answer does not have the shape of the brief schema"; return 1; }
  # The loops below read one citation per line, so a field holding two would pass as two.
  while IFS= read -r c; do
    [ -n "$c" ] && bad="$bad; citation $c holds more than one line"
  done <<<"$(jq -r '[.core[].source, .rules[].source, .observed[].evidence][] | select(contains("\n")) | @json' "$f")"
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    brief_cite_ok "$src" "$c" || bad="$bad; citation '$c' is not a line of a base-branch source"
  done <<<"$(jq -r '(.core[].source), (.rules[].source) | select(contains("\n") | not)' "$f")"
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    brief_cite_ok "$code" "$c" || bad="$bad; evidence '$c' is not a line of the PR's code"
  done <<<"$(jq -r '.observed[].evidence | select(contains("\n") | not)' "$f")"
  [ -z "$bad" ] || { BRIEF_ERR="${bad#; }"; return 1; }
}

# brief_resolve <base clone> <ref> <path> — the in-repo file whose text <path> holds: a link is
# followed (at most 5 hops). A link out of the repo, or to no file, prints nothing and fails.
brief_resolve() {
  local p="$3" hops=0 t
  while [ "$(git -C "$1" ls-tree "$2" -- "$p" | cut -c1-6)" = 120000 ]; do
    [ "$hops" -lt 5 ] || return 1; hops=$((hops + 1))
    t="$(git -C "$1" cat-file blob "$2:$p")"
    case "$t" in /*) return 1 ;; esac
    p="$(printf '%s/%s\n' "$(dirname "$p")" "$t" | awk -F/ '{
      n = 0
      for (i = 1; i <= NF; i++) {
        if ($i == "" || $i == ".") continue
        if ($i == "..") { if (n == 0) exit 1; n--; continue }
        s[++n] = $i
      }
      o = s[1]; for (i = 2; i <= n; i++) o = o "/" s[i]; print o }')" || return 1
  done
  [ "$(git -C "$1" cat-file -t "$2:$p" 2>/dev/null)" = blob ] && printf '%s' "$p"
}

# brief_copy <base clone> <ref> <dest> <list> <work> — the listed files as they are on the base branch,
# under the caps. Copied paths go to <work>/brief-copied.txt, the rest to brief-left.txt.
brief_copy() {
  local base="$1" ref="$2" dest="$3" list="$4" work="$5" p src size total=0 pp
  : > "$work/brief-copied.txt"; : > "$work/brief-left.txt"; : > "$work/brief-cut.txt"
  # A promptPath the repo names for itself is a source too, under the same caps.
  pp="$(git -C "$base" show "$ref:.$SIFT_SLUG/config.json" 2>/dev/null | jq -r '.promptPath // empty' 2>/dev/null)"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if [ "$total" -ge "$BRIEF_MAX_TOTAL_BYTES" ]; then printf '%s\n' "$p" >> "$work/brief-left.txt"; continue; fi
    src="$(brief_resolve "$base" "$ref" "$p")" || { printf '%s\n' "$p" >> "$work/brief-left.txt"; continue; }
    mkdir -p "$dest/$(dirname "$p")"
    git -C "$base" show "$ref:$src" | head_bytes_utf8 "$BRIEF_MAX_FILE_BYTES" > "$dest/$p"
    size="$(wc -c < "$dest/$p" | tr -d ' ')"; total=$((total + size))
    printf '%s\n' "$p" >> "$work/brief-copied.txt"
    [ "$(git -C "$base" cat-file -s "$ref:$src")" -gt "$size" ] && printf '%s\n' "$p" >> "$work/brief-cut.txt"
  done <<<"$(cat "$list"; [ -n "$pp" ] && ! grep -qxF -- "$pp" "$list" && printf '%s\n' "$pp")"
}

# brief_prompt <work> <src dir> <slug> <central> — the builder's prompt: its role, then what it may read.
brief_prompt() {
  local work="$1" src="$2" slug="$3" central="$4" std
  {
    cat "$SHARE_DIR/prompt/brief-role.md"
    printf '\n\n## What is under `.brief-src/`\n\n'
    sed 's/^/- /' "$work/brief-copied.txt"
    [ -s "$work/brief-cut.txt" ] && { printf '\nCut at %s bytes, so incomplete:\n\n' "$BRIEF_MAX_FILE_BYTES"; sed 's/^/- /' "$work/brief-cut.txt"; }
    std="$(prompt_discover "$src" "$slug" 2>/dev/null || true)"
    [ -n "$std" ] && printf '\nThe repository'"'"'s own review standards are `.brief-src/%s`. Read it first.\n' "${std#"$src"/}"
    if [ -s "$work/brief-left.txt" ]; then
      printf '\nLeft out (size cap), names only. Do not read or cite them: the checkout has the PR'"'"'s copies, not the base ones.\n\n'
      head -200 "$work/brief-left.txt" | sed 's/^/- /'
    fi
    if [ -n "$central" ]; then
      printf '\n## Read these code files first\n\nMost used from other files, so they show what the project is:\n\n'
      printf '%s\n' "$central" | sed 's/^/- /'
    fi
    printf '\n## The answer\n\nOne JSON object with `about`, `core`, `rules`, `docs` and `observed`.\n'
  } > "$work/brief-prompt.txt"
}

# brief_build <slug> <pr> <base> <repo_dir> <work> <out> [clone] [ref] — one read-only model call, then checks.
# clone and ref default to the slug's base clone and origin/<base>; `sift local` passes the repo and its merge-base.
# 0: <out> written. 1: nothing written, reason in BRIEF_ERR. BRIEF_N is the sources read.
brief_build() {
  local slug="$1" base="$3" repo_dir="$4" work="$5" out="$6"
  local clone ref ws list central="" model eff rc=0 overrides p g
  BRIEF_ERR=""; BRIEF_N=0
  clone="${7:-$(sift_repo_dir "$slug")}"
  # One commit for every read: another sweep's fetch may move origin/<base> mid-copy.
  ref="$(git -C "$clone" rev-parse --verify -q "${8:-origin/$base}^{commit}")" \
    || { BRIEF_ERR="no ${8:-origin/$base} in the base clone"; return 1; }
  ws="$work/brief-repo"; rm -rf "$ws" "$work/raw-brief"; mkdir -p "$work/raw-brief"
  reviewer_checkout "$repo_dir" "$ws" && [ -d "$ws/.git" ] || { BRIEF_ERR="no checkout of the PR to read the code from"; return 1; }
  list="$work/brief-list.txt"
  brief_sources "$clone" "$ref" > "$list" || { BRIEF_ERR="could not list the base branch"; return 1; }
  # Only what was copied from the base branch: a PR may commit its own .brief-src/.
  rm -rf "$ws/.brief-src"; mkdir -p "$ws/.brief-src"
  brief_copy "$clone" "$ref" "$ws/.brief-src" "$list" "$work"
  # The builder can also open the checkout's own AGENTS.md: there too it must find the base text.
  # git, not cp: it replaces a symlink the PR committed instead of writing through it. From the
  # base clone, which has $ref, with an index of our own so its index stays as it is.
  # With no paths, checkout would switch the shared clone's branch instead.
  if [ -s "$work/brief-copied.txt" ]; then
    GIT_INDEX_FILE="$work/brief-index" git -c core.hooksPath=/dev/null --git-dir="$(git -C "$clone" rev-parse --absolute-git-dir)" --work-tree="$ws" --literal-pathspecs \
      checkout -q "$ref" --pathspec-from-file="$work/brief-copied.txt" \
      || { BRIEF_ERR="could not put the base sources in the checkout"; return 1; }
    # The same bytes as .brief-src (cut, links resolved), so a citation checks against what was read.
    while IFS= read -r p; do
      rm -f "$ws/$p" && cp "$ws/.brief-src/$p" "$ws/$p" || { BRIEF_ERR="could not put $p in the checkout"; return 1; }
    done < "$work/brief-copied.txt"
  fi
  BRIEF_N="$(wc -l < "$work/brief-copied.txt" | tr -d ' ')"
  if [ "$(cfg_get '.graph.enabled' false)" = true ]; then
    [ -f "$work/graph-central.txt" ] || { BRIEF_ERR="the graph is on and gave no central files"; return 1; }
    central="$(cat "$work/graph-central.txt")"
  fi
  brief_prompt "$work" "$ws/.brief-src" "$slug" "$central"

  model="$(cfg_get '.verifier.model' "$SIFT_VERIFIER_DEFAULT_MODEL")"
  eff="$(cfg_get '.providers.claude.reasoningEffort' '')"
  findings_scrub_env
  provider_claude_run "$work/brief-prompt.txt" "$ws" "$SHARE_DIR/schema/brief.schema.json" "$work/brief-out.json" \
    "$work/raw-brief" "$model" "$eff" "Read,Grep,Glob" || rc=$?
  findings_restore_env
  [ "$rc" = 0 ] || { BRIEF_ERR="the model call failed: ${SIFT_P_ERRMSG:-failed}"; return 1; }
  if ! brief_check "$work/brief-out.json" "$ws/.brief-src" "$ws"; then
    # A model can mistype a path. It is told exactly what was wrong once; a second wrong answer stops the pass.
    log "  #$2: brief: first answer rejected ($BRIEF_ERR), asking once more"
    { cat "$work/brief-prompt.txt"
      printf '\n## Your first answer was rejected\n\n%s\n\nCorrect only that. A `source` is a path as it is under `.brief-src/`, without that prefix; an `evidence` is a path in the code; each with a line you have read. Leave out an entry you cannot cite. Your first answer:\n\n```json\n' "$BRIEF_ERR"
      cat "$work/brief-out.json"; printf '\n```\n'; } > "$work/brief-prompt-2.txt"
    findings_scrub_env
    provider_claude_run "$work/brief-prompt-2.txt" "$ws" "$SHARE_DIR/schema/brief.schema.json" "$work/brief-out.json" \
      "$work/raw-brief" "$model" "$eff" "Read,Grep,Glob" || rc=$?
    findings_restore_env
    [ "$rc" = 0 ] || { BRIEF_ERR="the model call failed: ${SIFT_P_ERRMSG:-failed}"; return 1; }
    brief_check "$work/brief-out.json" "$ws/.brief-src" "$ws" || { BRIEF_ERR="$BRIEF_ERR (still wrong after one correction)"; return 1; }
  fi

  # A rule file's own globs win over the model's reading of its scope.
  overrides="$work/brief-scopes.txt"; : > "$overrides"
  while IFS= read -r p; do
    case "$p" in .cursor/rules/*|.agents/rules/*) ;; *) continue ;; esac
    g="$(brief_globs "$ws/.brief-src/$p" | paste -sd, -)"
    [ -n "$g" ] && printf '%s\t%s\n' "$p" "$g" >> "$overrides"
  done < "$work/brief-copied.txt"
  jq --rawfile o "$overrides" '
    ($o | split("\n") | map(select(. != "") | split("\t") | {(.[0]): .[1]}) | add // {}) as $o
    | .rules |= map(.source[0:(.source | rindex(":"))] as $p | if $o[$p] then .scope = $o[$p] else . end)' \
    "$work/brief-out.json" > "$out.tmp" || { BRIEF_ERR="could not write the brief"; return 1; }
  # Every scope must compile, or the prompt would go out without the brief. Doc globs only
  # count when the stale-doc check reads them.
  jq -r --argjson staledoc "$(cfg_lens_on stale-doc && echo true || echo false)" --argjson files '[[{"filename":"x"}]]' -f "$SHARE_DIR/jq/brief-section.jq" "$out.tmp" >/dev/null 2>&1 \
    || { rm -f "$out.tmp"; BRIEF_ERR="a rule scope or doc glob is not a valid glob"; return 1; }
  mv "$out.tmp" "$out" || { BRIEF_ERR="could not write the brief"; return 1; }
  rm -rf "$ws"
}

# brief_ensure <slug> <pr> <base> <repo_dir> <work> <file> — the brief for this pass at <work>/brief.json.
# <file> is the sweep's: the first pass builds it, the later ones read it. 1: BRIEF_ERR says why.
brief_ensure() {
  local work="$5" file="$6" t0
  if [ -s "$file" ]; then
    log "  #$2: brief: from pass 1"
  else
    t0="$(now_epoch)"
    brief_build "$@" || return 1
    log "  #$2: brief: read $BRIEF_N sources in $(( $(now_epoch) - t0 ))s"
  fi
  [ "$file" = "$work/brief.json" ] || cp "$file" "$work/brief.json"
}
