#!/usr/bin/env bash
set -euo pipefail

ORG="${PROTECTION_ORG:-id4me-services}"
BRANCH="main"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH="${GH:-gh}"

usage() { echo "usage: $0 check [<repo>...] | apply <repo>" >&2; exit 2; }

settings() {
  jq -S 'def b: if type == "object" then .enabled else . end;
    {
      status_checks: ([.required_status_checks.checks[]? | {context, app_id}] | sort_by(.context)),
      strict: .required_status_checks.strict,
      approvals: .required_pull_request_reviews.required_approving_review_count,
      dismiss_stale_reviews: .required_pull_request_reviews.dismiss_stale_reviews,
      require_code_owner_reviews: .required_pull_request_reviews.require_code_owner_reviews,
      require_last_push_approval: .required_pull_request_reviews.require_last_push_approval,
      enforce_admins: (.enforce_admins | b),
      required_linear_history: (.required_linear_history | b),
      allow_force_pushes: (.allow_force_pushes | b),
      allow_deletions: (.allow_deletions | b),
      block_creations: (.block_creations | b),
      required_conversation_resolution: (.required_conversation_resolution | b),
      lock_branch: (.lock_branch | b),
      allow_fork_syncing: (.allow_fork_syncing | b)
    }'
}

declaration() {
  local f="$DIR/$1.json"
  [[ -f $f ]] || { echo "$1: no declaration at protection/$1.json" >&2; exit 2; }
  printf '%s' "$f"
}

diffs() {
  local want have raw
  want="$(settings <"$(declaration "$1")")"
  if raw="$("$GH" api "repos/$ORG/$1/branches/$BRANCH/protection" 2>/dev/null)"; then
    have="$(settings <<<"$raw")"
  else
    echo "$BRANCH is not protected"
    return
  fi
  jq -nr --argjson h "$have" --argjson w "$want" \
    '$w | keys[] as $k | select($h[$k] != $w[$k])
       | "\($k): GitHub has \($h[$k] | tojson), declared \($w[$k] | tojson)"'
}

check() {
  local repos=("$@") drift=0 repo out
  if [[ ${#repos[@]} -eq 0 ]]; then
    for f in "$DIR"/*.json; do repos+=("$(basename "$f" .json)"); done
  fi
  for repo in "${repos[@]}"; do
    declaration "$repo" >/dev/null
    out="$(diffs "$repo")"
    if [[ -z $out ]]; then
      echo "$repo: matches"
    else
      drift=1
      while IFS= read -r line; do echo "$repo: DRIFT $line"; done <<<"$out"
    fi
  done
  return "$drift"
}

apply() {
  local repo=$1 out answer
  [[ -t 0 && -t 1 ]] || { echo "apply is the operator's: run it from an interactive terminal" >&2; exit 2; }
  case "${GH_TOKEN:-${GITHUB_TOKEN:-}}" in
    ghs_*) echo "apply refuses a GitHub App installation token; use the operator's admin credential" >&2; exit 2 ;;
  esac
  out="$(diffs "$repo")"
  if [[ -z $out ]]; then echo "$repo: matches; nothing to apply"; return; fi
  while IFS= read -r line; do echo "$repo: will change $line"; done <<<"$out"
  read -r -p "Type $repo to apply: " answer
  [[ $answer == "$repo" ]] || { echo "not applied" >&2; exit 2; }
  "$GH" api -X PUT "repos/$ORG/$repo/branches/$BRANCH/protection" --input "$(declaration "$repo")" >/dev/null
  out="$(diffs "$repo")"
  [[ -z $out ]] || { echo "$repo: applied, but GitHub still differs:" >&2; echo "$out" >&2; exit 1; }
  echo "$repo: applied"
}

[[ $# -ge 1 ]] || usage
command -v jq >/dev/null || { echo "needs jq" >&2; exit 2; }
case "$1" in
  check) shift; check "$@" ;;
  apply) [[ $# -eq 2 ]] || usage; apply "$2" ;;
  *) usage ;;
esac
