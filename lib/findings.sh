#!/usr/bin/env bash

findings_extract() {
  local src="$1" out="$2"
  [ -s "$src" ] || return 1

  if json_ok < "$src"; then cp "$src" "$out"; return 0; fi

  local tmp="$out.cand"
  awk 'BEGIN{inb=0}
       /^[[:space:]]*```/ { inb = !inb; next }
       inb { print }' "$src" > "$tmp" 2>/dev/null
  if json_ok < "$tmp"; then mv "$tmp" "$out"; return 0; fi

  perl -0777 -ne 'my $i = index($_, "{"); my $j = rindex($_, "}");
                  print substr($_, $i, $j - $i + 1) if $i >= 0 && $j > $i;' \
    "$src" > "$tmp" 2>/dev/null
  if json_ok < "$tmp"; then mv "$tmp" "$out"; return 0; fi

  perl -0777 -ne 'my $i = index($_, "{"); print substr($_, $i) if $i >= 0;' \
    "$src" 2>/dev/null | jq -n 'input | objects' > "$tmp" 2>/dev/null
  if json_ok < "$tmp"; then mv "$tmp" "$out"; return 0; fi

  rm -f "$tmp" 2>/dev/null
  return 1
}

findings_validate() { jq -e -f "$SHARE_DIR/jq/validate.jq" "$1" >/dev/null 2>"$2"; }

findings_normalize() {
  local in="$1" out="$2"
  jq -f "$SHARE_DIR/jq/normalize.jq" "$in" > "$out.stage" 2>/dev/null || return 1

  local n i raw id
  n="$(jq '.findings | length' "$out.stage" 2>/dev/null || echo 0)"
  cp "$out.stage" "$out"
  i=0
  while [ "$i" -lt "${n:-0}" ]; do
    raw="$(jq -r --argjson i "$i" '.findings[$i].idRaw' "$out")"
    id="$(sift_hash "$raw")"
    jq --argjson i "$i" --arg id "$id" '.findings[$i].id = $id | del(.findings[$i].idRaw)' \
      "$out" > "$out.t" && mv "$out.t" "$out"
    i=$((i + 1))
  done
  rm -f "$out.stage" 2>/dev/null
  return 0
}

findings_scrub_env() {
  local v
  for v in $SIFT_SCRUB_VARS; do
    if eval "[ \"\${${v}+set}\" = set ]"; then
      eval "SIFT_SAVED_${v}=\${${v}}"
      eval "SIFT_HAD_${v}=1"
      unset "$v"
    else
      eval "SIFT_HAD_${v}=0"
    fi
  done
}

findings_restore_env() {
  local v had
  for v in $SIFT_SCRUB_VARS; do
    eval "had=\${SIFT_HAD_${v}:-0}"
    [ "$had" = 1 ] && eval "export ${v}=\${SIFT_SAVED_${v}}"
    eval "unset SIFT_SAVED_${v} SIFT_HAD_${v}"
  done
}

findings_invoke() {
  local prov="$1" rc=0
  findings_scrub_env
  "provider_${prov}_review" "$2" "$3" "$SCHEMA_FILE" "$4" "$5" || rc=$?
  findings_restore_env
  return $rc
}

findings_run() {
  local prov="$1" pf="$2" dir="$3" out="$4" raw="$5"
  local rc errf="$raw/validate.err" tmp="$raw/raw-findings.json"

  findings_invoke "$prov" "$pf" "$dir" "$tmp" "$raw"; rc=$?

  if [ "$rc" -eq 0 ] && findings_validate "$tmp" "$errf"; then
    findings_normalize "$tmp" "$out"; return $?
  fi
  if [ "$rc" -eq 1 ] || [ "$rc" -eq 124 ] || [ "$rc" -eq 125 ]; then return "$rc"; fi

  log "  output rejected ($(head -c 120 "$errf" 2>/dev/null)) — retrying once"
  local pf2="$raw/prompt-repair.txt"
  {
    cat "$pf"
    printf '\n\n---\n\nYour previous response was rejected: %s\n' "$(head -c 200 "$errf" 2>/dev/null)"
    printf 'Return ONLY the JSON object described above. No prose, no markdown fence.\n'
  } > "$pf2"

  findings_invoke "$prov" "$pf2" "$dir" "$tmp" "$raw"; rc=$?
  if [ "$rc" -eq 0 ] && findings_validate "$tmp" "$errf"; then
    findings_normalize "$tmp" "$out"; return $?
  fi
  SIFT_P_ERRKIND=bad_output
  SIFT_P_ERRMSG="invalid output after retry: $(head -c 200 "$errf" 2>/dev/null)"
  return 2
}
