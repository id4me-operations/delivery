#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$here/lib.sh"

usage() { echo "usage: $0 check|apply [repo...]" >&2; exit 2; }

shape='
def norm: {name, target, enforcement, conditions, bypass_actors: (.bypass_actors // []),
  rules: ([.rules[] | if .parameters.required_status_checks then .parameters.required_status_checks |= sort_by(.context) else . end] | sort_by(.type))};
def fit($w): if ($w | type) == "object" and type == "object" then
    with_entries(.key as $k | select($w | has($k)) | .value |= fit($w[$k]))
  elif ($w | type) == "array" and type == "array" and ($w | length) == length then
    [range(0; length) as $i | .[$i] | fit($w[$i])]
  else . end;
'

declarations() {
  if [ -n "${RULESETS_DIR:-}" ]; then
    dir=$RULESETS_DIR
    return
  fi
  dir=$(mktemp -d)
  trap 'rm -rf "$dir"' EXIT
  local f
  for f in $("$GH" api "repos/$ORG/$DELIVERY_REPO/contents/rulesets?ref=main" --jq '.[] | select(.name | endswith(".json")) | .name' </dev/null); do
    "$GH" api -H 'Accept: application/vnd.github.raw' "repos/$ORG/$DELIVERY_REPO/contents/rulesets/$f?ref=main" </dev/null >"$dir/$f"
  done
  compgen -G "$dir/*.json" >/dev/null || { echo "$ORG/$DELIVERY_REPO has no rulesets/*.json on main" >&2; exit 2; }
}

repos() {
  if [ $# -gt 0 ]; then
    printf '%s\n' "$@"
  else
    "$GH" api "orgs/$ORG/repos" --paginate --jq '.[] | select(.archived | not) | .name' </dev/null
  fi
}

live_id() {
  "$GH" api "repos/$ORG/$1/rulesets" --paginate </dev/null |
    jq -rs --arg n "$2" 'add // [] | map(select(.name == $n and .source_type == "Repository")) | .[0].id // empty'
}

diffs() {
  local repo=$1 decl=$2 name id want have
  name=$(jq -er .name "$decl")
  id=$(live_id "$repo" "$name") || { echo "$repo: could not list its rulesets"; return 2; }
  if [ -z "$id" ]; then
    echo "$repo: has no ruleset named \"$name\""
    return 1
  fi
  want=$(jq -cS "$shape norm" "$decl")
  have=$("$GH" api "repos/$ORG/$repo/rulesets/$id" </dev/null | jq -cS --argjson w "$want" "$shape norm | fit(\$w)") ||
    { echo "$repo: could not read ruleset $id"; return 2; }
  [ "$want" = "$have" ] && return 0
  jq -nr --argjson w "$want" --argjson h "$have" --arg n "$name" --arg r "$repo" '
    ($w | keys[]) as $k | select($w[$k] != $h[$k])
    | if $k == "rules" then
        (($w.rules + $h.rules) | map(.type) | unique[]) as $t
        | ([$w.rules[] | select(.type == $t)][0]) as $a | ([$h.rules[] | select(.type == $t)][0]) as $b
        | select($a != $b)
        | "\($r): ruleset \($n): rule \($t) is \($a | tojson) in the declaration and \($b | tojson) on GitHub"
      else "\($r): ruleset \($n): \($k) is \($w[$k] | tojson) in the declaration and \($h[$k] | tojson) on GitHub" end'
  return 1
}

check() {
  local rc=0 repo decl out code riskelle=0
  for decl in "$dir"/*.json; do
    if requires_riskelle <"$decl"; then riskelle=1; fi
  done
  for repo in $(repos "$@"); do
    if [ "$riskelle" -eq 1 ]; then
      case $(riskelle_caller "$repo") in
        differs)
          echo "$repo: .github/workflows/risk.yml differs from $ORG/$DELIVERY_REPO's on main, so the riskelle status it posts is not the model's"
          [ "$rc" -ge 1 ] || rc=1 ;;
        unread)
          echo "$repo: whether .github/workflows/risk.yml matches $ORG/$DELIVERY_REPO's on main could not be read"
          rc=2 ;;
      esac
    fi
    for decl in "$dir"/*.json; do
      code=0
      out=$(diffs "$repo" "$decl") || code=$?
      if [ "$code" -eq 0 ]; then
        echo "$repo: $(jq -r .name "$decl"): matches"
      else
        printf '%s\n' "$out"
        [ "$code" -gt "$rc" ] && rc=$code
      fi
    done
  done
  return "$rc"
}

requires_riskelle() {
  jq -e '[.rules[]? | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] | index("riskelle")' >/dev/null
}

riskelle_caller() {
  local out model
  if out=$("$GH" api -H 'Accept: application/vnd.github.raw' "repos/$ORG/$1/contents/.github/workflows/risk.yml" </dev/null 2>&1); then
    model=$("$GH" api -H 'Accept: application/vnd.github.raw' "repos/$ORG/$DELIVERY_REPO/contents/.github/workflows/risk.yml?ref=main" </dev/null 2>/dev/null) ||
      { echo unread; return; }
    if [ "$out" = "$model" ]; then echo present; else echo differs; fi
  elif grep -q 'HTTP 404' <<<"$out"; then
    echo missing
  else
    echo unread
  fi
}

apply() {
  [ -z "${GITHUB_ACTIONS:-}" ] || { echo "apply runs with a signed-in login, never in a workflow" >&2; exit 2; }
  local repo decl name id held=0 rc=0 caller live
  bare=$(mktemp -d)
  trap 'rm -rf "$bare"; [ -n "${RULESETS_DIR:-}" ] || rm -rf "$dir"' EXIT
  for repo in $(repos "$@"); do
    caller=""
    for decl in "$dir"/*.json; do
      name=$(jq -er .name "$decl")
      id=$(live_id "$repo" "$name")
      if requires_riskelle <"$decl"; then
        [ -n "$caller" ] || caller=$(riskelle_caller "$repo")
        case $caller in
          unread)
            echo "$repo: $name: not applied: whether the repo's default branch has .github/workflows/risk.yml could not be read"
            held=1
            continue ;;
          missing)
            live='{}'
            if [ -n "$id" ] && ! live=$("$GH" api "repos/$ORG/$repo/rulesets/$id" </dev/null); then
              echo "$repo: $name: not applied: the live ruleset $id could not be read, so whether it already requires riskelle is unknown"
              held=1
              continue
            fi
            if requires_riskelle <<<"$live"; then
              echo "$repo: $name: riskelle kept: the live ruleset requires it, though the repo has no .github/workflows/risk.yml"
            else
              jq '(.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks) |= map(select(.context != "riskelle"))' "$decl" >"$bare/$name.json"
              decl="$bare/$name.json"
              echo "$repo: $name: riskelle not required yet: the repo has no .github/workflows/risk.yml on its default branch to post it; the rest of the ruleset is applied"
            fi
            held=1 ;;
        esac
      fi
      if [ -z "$id" ]; then
        "$GH" api -X POST "repos/$ORG/$repo/rulesets" --input "$decl" >/dev/null
        echo "$repo: $name: created"
      elif diffs "$repo" "$decl" >/dev/null; then
        echo "$repo: $name: matches"
      else
        "$GH" api -X PUT "repos/$ORG/$repo/rulesets/$id" --input "$decl" >/dev/null
        echo "$repo: $name: updated"
      fi
    done
  done
  check "$@" || rc=$?
  [ "$held" -eq 0 ] || [ "$rc" -ne 0 ] || rc=1
  return "$rc"
}

command -v jq >/dev/null || { echo "needs jq" >&2; exit 2; }
[ $# -ge 1 ] || usage
mode=$1
shift
case "$mode" in
  check) declarations; check "$@" ;;
  apply) declarations; apply "$@" ;;
  *) usage ;;
esac
