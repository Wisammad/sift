#!/usr/bin/env bash
# graph.sh — "who outside this PR uses the code it changes", from a CodeGraph index of the PR head.
# The index is a SQLite db that `codegraph` builds; Sift only reads it.

# One wrapper for every call: the tool sends usage telemetry unless told not to, and
# Sift sends nothing except to GitHub and the AI CLIs.
graph_cg() {
  DO_NOT_TRACK=1 CODEGRAPH_TELEMETRY=0 CODEGRAPH_NO_UPDATE_CHECK=1 codegraph "$@" </dev/null
}

# graph_build <slug> <pr> <repo_dir> <files.json> <out.md>
# Parallel reviews of one repo take turns on its graph tree for the whole prepare + query:
# a sync can take minutes, so not sift_state_lock, which gives up after ~10s.
# On failure: non-zero, reason in GRAPH_ERR.
graph_build() {
  local slug="$1" lock rc tries=0
  GRAPH_ERR=""
  lock="$STATE_LOCKS_DIR/graph-$(sift_hash "$slug")"
  mkdir -p "$STATE_LOCKS_DIR" 2>/dev/null || { GRAPH_ERR="cannot create $STATE_LOCKS_DIR"; return 1; }
  # Bounded: a lock left without an owner only goes stale after lock_acquire's 3 h.
  while ! lock_acquire "$lock"; do
    tries=$((tries + 1))
    [ "$tries" -ge 1800 ] && { GRAPH_ERR="the graph lock is still held after 30 min: $lock"; return 1; }
    sleep 1
  done
  graph_build_locked "$@"; rc=$?
  lock_release "$lock"
  return "$rc"
}

graph_build_locked() {
  local slug="$1" pr="$2" repo_dir="$3" files="$4" out="$5"
  local base gdir db t0 secs verb cerr depth=()
  command -v codegraph >/dev/null 2>&1 || { GRAPH_ERR="codegraph is not installed"; return 1; }
  command -v sqlite3 >/dev/null 2>&1 || { GRAPH_ERR="sqlite3 is not installed"; return 1; }
  base="$(sift_repo_dir "$slug")"
  gdir="$base.graph"
  db="$gdir/.codegraph/codegraph.db"
  cerr="${RUNTMP:-/tmp}/.graph-err-$$"

  if [ ! -d "$gdir/.git" ]; then
    rm -rf "$gdir"
    if [ -d "$base" ]; then
      git clone --quiet --shared --no-checkout "$base" "$gdir" 2>"$cerr" && git -C "$gdir" config gc.auto 0
    else
      git init --quiet --object-format="$(git -C "$repo_dir" rev-parse --show-object-format)" "$gdir" 2>"$cerr" \
        && git -C "$gdir" config core.logAllRefUpdates false && git -C "$gdir" config gc.autoDetach false \
        && git -C "$gdir" config gc.pruneExpire 1.day.ago
    fi || { rm -rf "$gdir"; GRAPH_ERR="could not copy the base for the graph: $(graph_err "$cerr")"; return 1; }
  fi
  # A local snapshot is on no branch, so the caller's git may prune it: keep a shallow copy here.
  [ -d "$base" ] || depth=(--depth 1)
  # The PR checkout is already on disk at the head: fetch from it, not from GitHub.
  if ! { git -C "$gdir" fetch --quiet ${depth[@]+"${depth[@]}"} "$repo_dir" HEAD 2>"$cerr" \
         && git -C "$gdir" checkout --quiet --force --detach FETCH_HEAD 2>"$cerr"; }; then
    GRAPH_ERR="could not move the graph tree to the PR head: $(graph_err "$cerr")"; return 1
  fi
  # The reviewers read repo_dir, so the graph must describe exactly that commit.
  if [ "$(git -C "$gdir" rev-parse HEAD 2>/dev/null)" != "$(git -C "$repo_dir" rev-parse HEAD 2>/dev/null)" ]; then
    GRAPH_ERR="the graph tree is not at the PR checkout's commit"; return 1
  fi

  t0="$(date +%s)"
  if [ -f "$db" ]; then verb=sync; else verb=init; fi
  graph_cg "$verb" "$gdir" >/dev/null 2>"$cerr" \
    || { GRAPH_ERR="codegraph $verb failed: $(graph_err "$cerr")"; return 1; }
  [ -f "$db" ] || { GRAPH_ERR="codegraph $verb left no index"; return 1; }
  secs=$(( $(date +%s) - t0 ))

  graph_section "$db" "$files" > "$out.tmp" 2>"$cerr" \
    || { GRAPH_ERR="the graph query failed: $(graph_err "$cerr")"; rm -f "$out.tmp"; return 1; }
  mv "$out.tmp" "$out"
  log "  #$pr: graph: $([ "$verb" = init ] && echo indexed || echo synced) in ${secs}s · $(grep -c '^### ' "$out") changed symbol(s) with outside uses in the prompt, $(wc -c < "$out" | tr -d ' ') bytes"
  # Under the lock: another PR's sync may rewrite the db once it is released. The brief reads this.
  graph_central "$db" > "$(dirname "$out")/graph-central.txt" 2>"$cerr" \
    || { GRAPH_ERR="the central-files query failed: $(graph_err "$cerr")"; return 1; }
  rm -f "$cerr"
}

# graph_central <codegraph.db> — the files most used from outside themselves.
graph_central() {
  local uri
  uri="file:$(jq -rn --arg p "$1" '$p | @uri | gsub("%2F"; "/")')?immutable=1"
  sqlite3 -batch "$uri" "SELECT t.file_path FROM edges e JOIN nodes t ON t.id = e.target JOIN nodes s ON s.id = e.source
    WHERE e.kind IN ('calls', 'references', 'imports', 'instantiates', 'extends', 'implements')
      AND s.file_path != t.file_path GROUP BY t.file_path ORDER BY count(*) DESC, t.file_path LIMIT 20"
}

graph_err() { head -c 200 "$1" 2>/dev/null | tr '\n' ' '; }

# graph_section <codegraph.db> <files.json>  -> the markdown section on stdout.
graph_section() {
  local db="$1" files="$2" uri rows chg
  uri="file:$(jq -rn --arg p "$db" '$p | @uri | gsub("%2F"; "/")')?immutable=1"
  chg="$(jq -c -f "$SHARE_DIR/jq/changed-lines.jq" "$files")" || return 1
  rows="$(
    {
      printf '.bail on\n.mode json\n'
      printf 'CREATE TEMP TABLE chg(p TEXT, s INT, e INT);\nCREATE TEMP TABLE prf(p TEXT);\n'
      jq -r --argjson chg "$chg" -f "$SHARE_DIR/jq/graph-sql.jq" "$files"
      cat <<'SQL'
WITH RECURSIVE l(p, n, e) AS (
  SELECT p, s, e FROM chg
  UNION ALL SELECT p, n + 1, e FROM l WHERE n < e),
-- Every symbol around a changed line, not only the innermost: an edit inside a nested
-- helper changes the function that holds it, so the callers of that function count too.
touched AS (
  SELECT DISTINCT n.id AS id FROM l
  JOIN nodes n ON n.file_path = l.p AND n.kind NOT IN ('file', 'import')
              AND n.start_line <= l.n AND n.end_line >= l.n)
SELECT t.id AS id, t.name AS name, t.kind AS kind, t.file_path AS fp, t.start_line AS sl,
       s.file_path AS src, COALESCE(e.line, s.start_line) AS ln
FROM touched x
JOIN nodes t ON t.id = x.id
JOIN edges e ON e.target = t.id
JOIN nodes s ON s.id = e.source
WHERE e.kind IN ('calls', 'references', 'imports', 'instantiates', 'extends', 'implements')
  AND s.file_path NOT IN (SELECT p FROM prf);
SQL
    } | sqlite3 -batch "$uri"
  )" || return 1
  [ -n "$rows" ] || rows='[]'
  jq -r --argjson max "$(cfg_get '.graph.maxBytes' 20000)" --argjson files 15 \
    -f "$SHARE_DIR/jq/graph-section.jq" <<<"$rows"
}
