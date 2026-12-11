#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$here/lib.sh"
context="${RISK_CONTEXT:-id4me-operations/risk-approval}"
team="${APPROVERS_TEAM:-approvers}"
riskelle="${RISKELLE_BIN:-riskelle}"
run_url="${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-$ORG/delivery}/actions/runs/${GITHUB_RUN_ID:-0}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

post() {
  jq -n --arg s "$4" --arg c "$context" --arg d "$5" --arg u "$run_url" \
    '{state: $s, context: $c, description: $d, target_url: $u}' |
    "$GH" api -X POST "repos/$ORG/$1/statuses/$3" --input - >/dev/null
  echo "$1#$2 $3: $4 $5"
}

level_of() {
  local repo=$1 pr=$2 base=$3 head=$4 clone="$work/$1"
  [ -d "$clone" ] || "$GH" repo clone "$ORG/$repo" "$clone" -- --quiet >/dev/null 2>&1 || return 1
  "$GIT" -C "$clone" fetch --quiet origin "$base" "+refs/pull/$pr/head:refs/remotes/pr/$pr" >/dev/null 2>&1 || return 1
  (cd "$clone" && "$riskelle" score --format json --base "origin/$base" --head "$head") | jq -er .level
}

approver_of() {
  local repo=$1 pr=$2 head=$3 author=$4
  "$GH" api --paginate "repos/$ORG/$repo/pulls/$pr/reviews" </dev/null |
    jq -rs --arg head "$head" --arg author "$author" --argjson team "$approvers" '
      add // [] | map(select(.user.login != null and (.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED"))) | group_by(.user.login) | map(last)
      | map(select(.state == "APPROVED" and .commit_id == $head and .user.login != $author and (.user.login as $u | $team | index($u))))
      | .[0].user.login // empty'
}

judge() {
  local repo=$1 pr=$2 json head base author current level who
  json=$("$GH" api "repos/$ORG/$repo/pulls/$pr" </dev/null)
  head=$(jq -r .head.sha <<<"$json")
  base=$(jq -r .base.ref <<<"$json")
  author=$(jq -r .user.login <<<"$json")
  current=$("$GH" api "repos/$ORG/$repo/commits/$head/status" </dev/null |
    jq -r --arg c "$context" '[.statuses[] | select(.context == $c)][0].state // empty')
  if [ "$current" = success ]; then
    echo "$repo#$pr $head: already approved"
    return 0
  fi
  if ! level=$(level_of "$repo" "$pr" "$base" "$head"); then
    post "$repo" "$pr" "$head" error "riskelle could not score this head; see the run"
    return 0
  fi
  if [ "$level" = Low ]; then
    post "$repo" "$pr" "$head" success "Low: no person needed"
    return 0
  fi
  who=$(approver_of "$repo" "$pr" "$head" "$author")
  if [ -n "$who" ]; then
    post "$repo" "$pr" "$head" success "$level: approved by $who"
  else
    post "$repo" "$pr" "$head" pending "$level: waits on an approvers review of this head"
  fi
}

approvers=$("$GH" api --paginate "orgs/$ORG/teams/$team/members" </dev/null | jq -cs 'add // [] | map(.login)') ||
  { echo "could not read team $ORG/$team" >&2; exit 2; }

if [ $# -eq 2 ]; then
  judge "$1" "$2"
  exit 0
fi
[ $# -eq 0 ] || { echo "usage: $0 [<repo> <pr>]" >&2; exit 2; }
"$GH" api --paginate installation/repositories </dev/null | jq -rs 'map(.repositories[]) | .[] | select(.archived | not) | .name' |
  while IFS= read -r repo; do
    "$GH" api --paginate "repos/$ORG/$repo/pulls?state=open" </dev/null | jq -rs 'add // [] | .[].number' |
      while IFS= read -r pr; do judge "$repo" "$pr"; done
  done
