#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$here/lib.sh"
INFISICAL_API="${INFISICAL_API_URL:-https://app.infisical.com/api}"

usage() {
  echo "usage: $0 plan|apply lab-deploy|reviewer" >&2
  exit 2
}

[ $# -eq 2 ] || usage
mode=$1
which=$2
case "$mode" in plan | apply) ;; *) usage ;; esac

case "$which" in
  lab-deploy)
    : "${LAB_DEPLOY_PROJECT_ID:?LAB_DEPLOY_PROJECT_ID not set}"
    name=id4me-operations-lab-deploy
    project=$LAB_DEPLOY_PROJECT_ID
    audience=id4me-operations-lab-deploy
    claims=$(jq -nc --arg o "$ORG" '{
  repository_owner: $o, event_name: "push", ref: "refs/heads/main", ref_type: "branch",
  job_workflow_ref: ($o + "/delivery/.github/workflows/lab-deploy.yml@refs/heads/main")}')
    ;;
  reviewer)
    : "${REVIEWER_PROJECT_ID:?REVIEWER_PROJECT_ID not set: the Infisical project id4me-delivery-reviewer}"
    name=id4me-operations-pr-reviewer
    project=$REVIEWER_PROJECT_ID
    audience=id4me-operations-pr-reviewer
    claims=$(jq -nc --arg o "$ORG" '{
  repository_owner: $o, repository: ($o + "/delivery"), event_name: "workflow_dispatch", ref: "refs/heads/main", ref_type: "branch",
  job_workflow_ref: ($o + "/delivery/.github/workflows/pr-review.yml@refs/heads/main")}')
    ;;
  *) usage ;;
esac

: "${INFISICAL_TOKEN:?INFISICAL_TOKEN not set: an Infisical login allowed to manage identities}"
: "${INFISICAL_ORG_ID:?INFISICAL_ORG_ID not set}"

api() {
  local method=$1 path=$2 body=${3:-}
  { printf 'header = "Authorization: Bearer %s"\n' "$INFISICAL_TOKEN"
    printf 'header = "Content-Type: application/json"\n'; } |
    curl -fsS -K - -X "$method" "$INFISICAL_API$path" ${body:+-d "$body"}
}

oidc=$(jq -nc --arg a "$audience" --argjson c "$claims" '{
  oidcDiscoveryUrl: "https://token.actions.githubusercontent.com",
  boundIssuer: "https://token.actions.githubusercontent.com",
  boundAudiences: $a, boundClaims: $c, boundSubject: "",
  accessTokenTTL: 600, accessTokenMaxTTL: 600}')

existing=$(api GET "/v2/organizations/$INFISICAL_ORG_ID/identity-memberships" |
  jq -r --arg n "$name" '[.identityMemberships[] | select(.identity.name == $n)][0].identity.id // empty')

echo "identity $name: ${existing:-to create}"
echo "  oidc: $oidc"
echo "  project $project: viewer"
[ "$which" = reviewer ] && echo "  repository variables of $ORG/delivery: REVIEWER_IDENTITY_ID, the identity's id, and REVIEWER_PROJECT_ID, $project"
[ "$mode" = plan ] && exit 0

if [ -z "$existing" ]; then
  existing=$(api POST /v1/identities "$(jq -nc --arg n "$name" --arg o "$INFISICAL_ORG_ID" '{name: $n, organizationId: $o, role: "no-access"}')" | jq -er .identity.id)
  api POST "/v1/auth/oidc-auth/identities/$existing" "$oidc" >/dev/null
else
  api PATCH "/v1/auth/oidc-auth/identities/$existing" "$oidc" >/dev/null
fi
if ! api GET "/v2/workspace/$project/identity-memberships/$existing" >/dev/null 2>&1; then
  api POST "/v2/workspace/$project/identity-memberships/$existing" '{"roles":[{"role":"viewer","isTemporary":false}]}' >/dev/null
fi
if [ "$which" = reviewer ]; then
  "$GH" variable set REVIEWER_IDENTITY_ID --repo "$ORG/delivery" --body "$existing"
  "$GH" variable set REVIEWER_PROJECT_ID --repo "$ORG/delivery" --body "$project"
fi
echo "identity $name: $existing, OIDC bound to $claims, viewer of project $project"
