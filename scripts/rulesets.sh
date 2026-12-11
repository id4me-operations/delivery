#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$here/lib.sh"
dir="${RULESETS_DIR:-$here/../rulesets}"

usage() { echo "usage: $0 check | apply" >&2; exit 2; }

shape='
def sorted: if type == "array" then sort_by(.type // .context // .) else . end;
def norm: {name, target, enforcement, conditions, bypass_actors: (.bypass_actors // []),
  rules: ([.rules[] | if .parameters.required_status_checks then .parameters.required_status_checks |= sort_by(.context) else . end] | sort_by(.type))};
def fit($w): if ($w | type) == "object" and type == "object" then
    with_entries(.key as $k | select($w | has($k)) | .value |= fit($w[$k]))
  elif ($w | type) == "array" and type == "array" and ($w | length) == length then
    [range(0; length) as $i | .[$i] | fit($w[$i])]
  else . end;
'

live_id() {
  "$GH" api "orgs/$ORG/rulesets" --paginate </dev/null |
    jq -rs --arg n "$1" 'add // [] | map(select(.name == $n and .source_type == "Organization")) | .[0].id // empty'
}

diffs() {
  local decl=$1 name id want have
  name=$(jq -er .name "$decl")
  id=$(live_id "$name") || { echo "could not list the rulesets of $ORG"; return 2; }
  if [ -z "$id" ]; then
    echo "$ORG has no ruleset named \"$name\""
    return 1
  fi
  want=$(jq -cS "$shape norm" "$decl")
  have=$("$GH" api "orgs/$ORG/rulesets/$id" </dev/null | jq -cS --argjson w "$want" "$shape norm | fit(\$w)") ||
    { echo "could not read ruleset $id of $ORG"; return 2; }
  [ "$want" = "$have" ] && return 0
  jq -nr --argjson w "$want" --argjson h "$have" --arg n "$name" '
    ($w | keys[]) as $k | select($w[$k] != $h[$k])
    | if $k == "rules" then
        (($w.rules + $h.rules) | map(.type) | unique[]) as $t
        | ([$w.rules[] | select(.type == $t)][0]) as $a | ([$h.rules[] | select(.type == $t)][0]) as $b
        | select($a != $b)
        | "ruleset \($n): rule \($t) is \($a | tojson) in the declaration and \($b | tojson) on GitHub"
      else "ruleset \($n): \($k) is \($w[$k] | tojson) in the declaration and \($h[$k] | tojson) on GitHub" end'
  return 1
}

check() {
  local rc=0 decl out code
  for decl in "$dir"/*.json; do
    code=0
    out=$(diffs "$decl") || code=$?
    if [ "$code" -eq 0 ]; then
      echo "$(jq -r .name "$decl"): matches"
    else
      printf '%s\n' "$out"
      [ "$code" -gt "$rc" ] && rc=$code
    fi
  done
  return "$rc"
}

apply() {
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    [ "${GITHUB_REPOSITORY:-}" = "$ORG/delivery" ] && [ "${GITHUB_REF:-}" = refs/heads/main ] ||
      { echo "apply runs in Actions only from $ORG/delivery on main" >&2; exit 2; }
  else
    [ -t 0 ] && [ -t 1 ] || { echo "apply outside Actions needs an interactive terminal" >&2; exit 2; }
    local answer
    read -r -p "Type $ORG to apply every ruleset in rulesets/: " answer
    [ "$answer" = "$ORG" ] || { echo "not applied" >&2; exit 2; }
  fi
  local decl name id
  for decl in "$dir"/*.json; do
    name=$(jq -er .name "$decl")
    id=$(live_id "$name")
    if [ -z "$id" ]; then
      "$GH" api -X POST "orgs/$ORG/rulesets" --input "$decl" >/dev/null
      echo "$name: created"
    elif diffs "$decl" >/dev/null; then
      echo "$name: matches"
    else
      "$GH" api -X PUT "orgs/$ORG/rulesets/$id" --input "$decl" >/dev/null
      echo "$name: updated"
    fi
  done
  check
}

command -v jq >/dev/null || { echo "needs jq" >&2; exit 2; }
[ $# -eq 1 ] || usage
case "$1" in
  check) check ;;
  apply) apply ;;
  *) usage ;;
esac
