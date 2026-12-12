#!/usr/bin/env bash
set -euo pipefail

repo="${1:?usage: run.sh <owner/repo> <pr>}"
pr="${2:?usage: run.sh <owner/repo> <pr>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
inf="${INFISICAL_API_URL:-https://app.infisical.com/api}"
identity="${REVIEWER_IDENTITY_ID:?REVIEWER_IDENTITY_ID not set: the repository variable scripts/identity.sh apply reviewer sets}"
project="${REVIEWER_PROJECT_ID:?REVIEWER_PROJECT_ID not set: the repository variable scripts/identity.sh apply reviewer sets}"
audience="${REVIEWER_OIDC_AUDIENCE:-id4me-operations-pr-reviewer}"
: "${ACTIONS_ID_TOKEN_REQUEST_URL:?no OIDC token available: the job needs permissions: id-token: write}"

mask() { [ -z "$1" ] || printf '::add-mask::%s\n' "$1"; }
get() {
  printf 'header = "Authorization: Bearer %s"\n' "$2" | curl -fsS -K - "$1"
}

jwt=$(get "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=$audience" "$ACTIONS_ID_TOKEN_REQUEST_TOKEN" | jq -er .value)
mask "$jwt"
access=$(jq -nc --arg i "$identity" --arg j "$jwt" '{identityId: $i, jwt: $j}' |
  curl -fsS -H "Content-Type: application/json" -d @- "$inf/v1/auth/oidc-auth/login" | jq -er .accessToken) ||
  { echo "run: Infisical refused this job's OIDC token (only pr-review.yml on main may log in)" >&2; exit 1; }
mask "$access"
unset jwt

secrets=$(get "$inf/v3/secrets/raw?workspaceId=$project&environment=ci&secretPath=/" "$access")
unset access
val() { jq -r --arg k "$1" '.secrets[] | select(.secretKey == $k) | .secretValue' <<<"$secrets"; }
REVIEWER_APP_ID=$(val ID4ME_REVIEWER_APP_ID)
REVIEWER_APP_KEY=$(val ID4ME_REVIEWER_APP_KEY)
CLAUDE_CODE_OAUTH_TOKEN=$(val CLAUDE_CODE_OAUTH_TOKEN)
unset secrets
for v in REVIEWER_APP_ID REVIEWER_APP_KEY CLAUDE_CODE_OAUTH_TOKEN; do
  [ -n "${!v}" ] || { echo "run: $v is missing from Infisical project $project, ci:/" >&2; exit 1; }
done
mask "$CLAUDE_CODE_OAUTH_TOKEN"
while IFS= read -r line; do mask "$line"; done <<<"$REVIEWER_APP_KEY"

GH_TOKEN=$(REVIEWER_APP_ID="$REVIEWER_APP_ID" REVIEWER_APP_KEY="$REVIEWER_APP_KEY" "$here/app-token.sh" "$repo")
mask "$GH_TOKEN"
unset REVIEWER_APP_KEY REVIEWER_APP_ID

SATELLE_TOKEN=""
if [ -n "$("$here/ledger-project.sh" "${repo%%/*}")" ]; then
  workload=$(get "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=${SATELLE_OIDC_AUDIENCE:-satelle.dev}" "$ACTIONS_ID_TOKEN_REQUEST_TOKEN" | jq -er .value)
  mask "$workload"
  [[ $workload =~ ^[A-Za-z0-9._-]+$ ]] || { echo "run: the job's OIDC token for satelle.dev is not a JWT" >&2; exit 1; }
  gh_repo=${GITHUB_REPOSITORY:-?/?}
  subject="repo:${gh_repo%%/*}@${GITHUB_REPOSITORY_OWNER_ID:-?}/${gh_repo#*/}@${GITHUB_REPOSITORY_ID:-?}:ref:${GITHUB_REF:-?}"
  SATELLE_TOKEN=$(printf '{"workloadToken":"%s"}' "$workload" |
    curl -fsS -H "Content-Type: application/json" -d @- "${SATELLE_URL:-https://satelle.dev}/satelleserver.agents.v1.AgentService/ExchangeWorkloadToken" | jq -er .token) ||
    { echo "run: satelle.dev refused this job's OIDC token: a read-only agent must trust this job's immutable subject $subject" >&2; exit 1; }
  mask "$SATELLE_TOKEN"
  unset workload
fi

GH_TOKEN="$GH_TOKEN" CLAUDE_CODE_OAUTH_TOKEN="$CLAUDE_CODE_OAUTH_TOKEN" SATELLE_TOKEN="$SATELLE_TOKEN" "$here/review.sh" "$repo" "$pr"
