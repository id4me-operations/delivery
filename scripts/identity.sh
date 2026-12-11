#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$here/lib.sh"

usage() {
  echo "usage: $0 plan|apply level0 | plan|apply lab <repo>" >&2
  exit 2
}

: "${INFISICAL_TOKEN:?INFISICAL_TOKEN not set: an Infisical login allowed to manage identities}"
: "${INFISICAL_ORG_ID:?INFISICAL_ORG_ID not set}"

api() {
  local method=$1 path=$2 body=${3:-}
  { printf 'header = "Authorization: Bearer %s"\n' "$INFISICAL_TOKEN"
    printf 'header = "Content-Type: application/json"\n'; } |
    curl -fsS -K - -X "$method" "$INFISICAL_API$path" ${body:+-d "$body"}
}

[ $# -ge 2 ] || usage
mode=$1 kind=$2
case "$kind" in
  level0)
    : "${LEVEL0_PROJECT_ID:?LEVEL0_PROJECT_ID not set}"
    name=id4me-operations-level0-ci
    project=$LEVEL0_PROJECT_ID
    audience=id4me-operations-level0
    path=/
    claims=$(jq -nc --arg o "$ORG" '{repository: ($o + "/delivery"), ref: "refs/heads/main", ref_type: "branch"}')
    ;;
  lab)
    [ $# -eq 3 ] || usage
    : "${LAB_DEPLOY_PROJECT_ID:?LAB_DEPLOY_PROJECT_ID not set}"
    repo=$3
    [[ $repo =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "$repo is not a repository name" >&2; exit 2; }
    name="lab-deploy-$repo"
    project=$LAB_DEPLOY_PROJECT_ID
    audience=id4me-operations-lab-deploy
    path="/$repo"
    claims=$(jq -nc --arg o "$ORG" --arg r "$repo" \
      '{repository: ($o + "/" + $r), ref_type: "tag", job_workflow_ref: ($o + "/delivery/.github/workflows/lab-deploy.yml@refs/heads/main")}')
    ;;
  *) usage ;;
esac

role="read-$(printf '%s' "$name" | tr -c 'a-z0-9-' '-')"
oidc=$(jq -nc --arg a "$audience" --argjson c "$claims" '{
  oidcDiscoveryUrl: "https://token.actions.githubusercontent.com",
  boundIssuer: "https://token.actions.githubusercontent.com",
  boundAudiences: $a, boundClaims: $c, boundSubject: "",
  accessTokenTTL: 600, accessTokenMaxTTL: 600}')
perm=$(jq -nc --arg p "$path" '[{subject: "secrets", action: ["read", "describeSecret", "readValue"], conditions: {environment: "prod", secretPath: {"$eq": $p}}}]')

existing=$(api GET "/v1/organization/$INFISICAL_ORG_ID/identity-memberships" |
  jq -r --arg n "$name" '[.identityMemberships[] | select(.identity.name == $n)][0].identity.id // empty')

echo "identity $name: ${existing:-to create}"
echo "  oidc: $oidc"
echo "  project $project role $role: $perm"
[ "$mode" = plan ] && exit 0
[ "$mode" = apply ] || usage

if [ -z "$existing" ]; then
  existing=$(api POST /v1/identities "$(jq -nc --arg n "$name" --arg o "$INFISICAL_ORG_ID" '{name: $n, organizationId: $o, role: "no-access"}')" | jq -er .identity.id)
  api POST "/v1/auth/oidc-auth/identities/$existing" "$oidc" >/dev/null
else
  api PATCH "/v1/auth/oidc-auth/identities/$existing" "$oidc" >/dev/null
fi
api POST "/v1/projects/$project/roles" "$(jq -nc --arg s "$role" --argjson p "$perm" '{slug: $s, name: $s, permissions: $p}')" >/dev/null 2>&1 || true
api POST "/v2/workspace/$project/identity-memberships/$existing" "$(jq -nc --arg s "$role" '{roles: [{role: $s, isTemporary: false}]}')" >/dev/null 2>&1 || true
echo "identity $name: $existing, OIDC bound to $claims, reads $path in prod of project $project"
