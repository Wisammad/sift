#!/usr/bin/env bash
# replay-verifier.sh — run the verifier over findings whose fate is known.
#
#   eval/replay-verifier.sh <set.json> <out-dir> [tools|notools] [graph]
#
# set.json: [{slug, pr, headSha, path, line, side, severity, title, body, label}]
# with label "fixed" (the author acted on it) or "declined". Each item is checked
# alone at its commit, through the same prompt and check the engine uses. Reads
# GitHub (clone, fetch); writes nothing there. Results: <out-dir>/results.jsonl.
# `graph` adds the code-graph section (lib/graph.sh) built at each item's commit.

set -uo pipefail
SIFT_APP="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
for f in brand paths core config; do . "$SIFT_APP/lib/$f.sh"; done
. "$LIB_DIR/engine.sh"

set_file="${1:?usage: replay-verifier.sh <set.json> <out-dir> [tools|notools]}"
out_dir="${2:?usage: replay-verifier.sh <set.json> <out-dir> [tools|notools]}"
mode="${3:-tools}"; graph="${4:-}"
case "$mode" in tools) tools="Read,Grep,Glob" ;; notools) tools="" ;; *) echo "mode is tools or notools" >&2; exit 2 ;; esac

cfg_ensure; sift_ensure_dirs; providers_load
engine_auth || exit 1
mkdir -p "$out_dir"; out_dir="$(cd "$out_dir" && pwd)"; : > "$out_dir/results.jsonl"   # absolute: claude runs from inside each checkout
model="$(cfg_get '.verifier.model' "$SIFT_VERIFIER_DEFAULT_MODEL")"
eff="$(cfg_get '.providers.claude.reasoningEffort' '')"

record() { # record <item> <verdict> <evidence> <secs> <cost>
  printf '%s' "$1" | jq -c --arg v "$2" --arg e "$3" --argjson s "${4:-0}" --argjson c "${5:-0}" \
    '{pr, title, label: .label, verdict:$v, evidence:$e, secs:$s, cost:$c}' >> "$out_dir/results.jsonl"
}

n=0
while IFS= read -r item <&3; do
  n=$((n + 1))
  slug="$(jq -r .slug <<<"$item")"; pr="$(jq -r .pr <<<"$item")"; sha="$(jq -r .headSha <<<"$item")"
  base="$(sift_repo_dir "$slug")"; work="$out_dir/work-$n"; rm -rf "$work"; mkdir -p "$work/raw"; echo '[]' > "$work/prior.json"
  if [ ! -d "$base/.git" ]; then engine_base_init "$slug" "$base" </dev/null || { record "$item" unfetchable "no base clone"; continue; }; fi
  engine_base_refresh "$base"
  git -C "$base" fetch --quiet origin "$sha" </dev/null 2>/dev/null
  git -C "$base" cat-file -e "$sha^{commit}" 2>/dev/null || { record "$item" unfetchable "$sha not fetchable"; continue; }

  # A private scrubbed copy at the commit, like a reviewer's, plus the PR's diff.
  git clone --quiet --shared --no-checkout "$base" "$work/repo" 2>/dev/null \
    && git -C "$work/repo" checkout --quiet --detach "$sha" 2>/dev/null || { record "$item" unfetchable "checkout failed"; continue; }
  mb="$(git -C "$base" merge-base origin/HEAD "$sha" 2>/dev/null)" || { record "$item" unfetchable "no merge base"; continue; }
  git -C "$base" diff "$mb" "$sha" > "$work/diff.txt"
  if [ "$graph" = graph ]; then
    # The PR's files at this commit, shaped like GitHub's /pulls/N/files (filename + patch).
    git -C "$base" diff --name-only "$mb" "$sha" | while IFS= read -r f; do
      git -C "$base" diff "$mb" "$sha" -- "$f" | sed '1,/^+++ /d' | jq -Rs --arg f "$f" '{filename: $f, patch: .}'
    done | jq -s . > "$work/files.json"
    graph_build "$slug" "$pr" "$work/repo" "$work/files.json" "$work/graph.md" </dev/null \
      || { record "$item" error "graph: $GRAPH_ERR"; continue; }
  fi
  jq -nc --argjson pr "$pr" --arg t "$(jq -r .title <<<"$item")" '{number:$pr,title:$t,body:"",base:"main",author:""}' > "$work/pr.json"
  : > "$work/ticket.txt"
  jq -c '{findings: [. + {id:"f1", side: (.side // "RIGHT")}]}' <<<"$item" > "$work/norm.json"

  verify_prompt "$work" "$slug" "$work/repo" "$work/prompt.txt"
  reviewer_scrub "$work/repo"   # after the prompt: rules come from the unscrubbed tree, as in verify_run
  findings_scrub_env
  provider_claude_run "$work/prompt.txt" "$work/repo" "$SHARE_DIR/schema/verify.schema.json" \
    "$work/out.json" "$work/raw" "$model" "$eff" "$tools" </dev/null; rc=$?
  findings_restore_env
  secs=$(( ${SIFT_P_DURATION_MS:-0} / 1000 ))
  if [ "$rc" != 0 ]; then record "$item" error "${SIFT_P_ERRMSG:-failed}" "$secs" "${SIFT_P_COST_USD:-0}"; continue; fi
  if ! verify_check "$work/out.json" "$work/norm.json" "$work/prior.json"; then record "$item" error "invalid answer" "$secs" "${SIFT_P_COST_USD:-0}"; continue; fi
  record "$item" "$(jq -r '.results[0].verdict' "$work/out.json")" "$(jq -r '.results[0].evidence' "$work/out.json")" \
    "$secs" "${SIFT_P_COST_USD:-0}"
  rm -rf "$work/repo"
  echo "  $n: $(tail -1 "$out_dir/results.jsonl" | jq -r '"\(.label) -> \(.verdict)  \(.title)"')"
done 3< <(jq -c '.[]' "$set_file")

echo
jq -rs --arg mode "$mode" --arg model "$model" '
  def count(v): map(select(.verdict == v)) | length;
  def pct(a; b): if b == 0 then "n/a" else "\(a * 100 / b | floor)%" end;
  "mode \($mode), model \($model), \(length) items, $\(map(.cost) | add // 0 | . * 100 | floor / 100)",
  (group_by(.label)[] | . as $g | "\($g[0].label): confirmed \($g | count("confirmed")), refuted \($g | count("refuted")), unsure \($g | count("unsure")), other \($g | map(select(.verdict | IN("confirmed","refuted","unsure") | not)) | length)"),
  ([.[] | select(.label == "fixed" and (.verdict | IN("confirmed","refuted","unsure")))] as $f
    | "kept-of-fixed:    \(pct([$f[] | select(.verdict == "confirmed")] | length; $f | length))"),
  ([.[] | select(.label == "declined" and (.verdict | IN("confirmed","refuted","unsure")))] as $d
    | "dropped-of-declined: \(pct([$d[] | select(.verdict != "confirmed")] | length; $d | length))")' "$out_dir/results.jsonl"
