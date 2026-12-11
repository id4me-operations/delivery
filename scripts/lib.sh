#!/usr/bin/env bash
ORG="${ORG:-id4me-operations}"
GH="${GH:-gh}"
GIT="${GIT:-git}"
INFISICAL_API="${INFISICAL_API_URL:-https://app.infisical.com/api}"

mask() {
  [ -n "${GITHUB_ACTIONS:-}" ] || return 0
  local line
  while IFS= read -r line; do
    [ -z "$line" ] || printf '::add-mask::%s\n' "$line"
  done <<<"${1:-}"
}

bearer_get() {
  printf 'header = "Authorization: Bearer %s"\n' "$2" | curl -fsS -K - "$1"
}

infisical_login() {
  local identity=$1 audience=$2 jwt access
  [ -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ] || { echo "no OIDC token: the job needs permissions id-token: write" >&2; return 1; }
  jwt=$(bearer_get "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=$audience" "$ACTIONS_ID_TOKEN_REQUEST_TOKEN" | jq -er .value) || return 1
  mask "$jwt"
  access=$(jq -nc --arg i "$identity" --arg j "$jwt" '{identityId: $i, jwt: $j}' |
    curl -fsS -H "Content-Type: application/json" -d @- "$INFISICAL_API/v1/auth/oidc-auth/login" | jq -er .accessToken) ||
    { echo "Infisical refused this job's OIDC token for identity $identity" >&2; return 1; }
  mask "$access"
  printf '%s' "$access"
}

infisical_secret() {
  local access=$1 project=$2 env=$3 path=$4 key=$5 value
  value=$(bearer_get "$INFISICAL_API/v3/secrets/raw/$key?workspaceId=$project&environment=$env&secretPath=$path" "$access" |
    jq -er .secret.secretValue) || { echo "$key is not readable at $env:$path" >&2; return 1; }
  mask "$value"
  printf '%s' "$value"
}
