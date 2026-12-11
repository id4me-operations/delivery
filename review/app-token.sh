#!/usr/bin/env bash
set -euo pipefail

repo="${1:?usage: app-token.sh <owner/repo>}"
api="${GITHUB_API_URL:-https://api.github.com}"
: "${REVIEWER_APP_ID:?REVIEWER_APP_ID not set}" "${REVIEWER_APP_KEY:?REVIEWER_APP_KEY not set}"

b64() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
now=$(date +%s)
head=$(printf '{"alg":"RS256","typ":"JWT"}' | b64)
claims=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' $((now - 60)) $((now + 540)) "$REVIEWER_APP_ID" | b64)
sig=$(printf '%s.%s' "$head" "$claims" | openssl dgst -sha256 -sign <(printf '%s\n' "$REVIEWER_APP_KEY") | b64)
jwt="$head.$claims.$sig"

call() {
  { printf 'header = "Authorization: Bearer %s"\n' "$jwt"
    printf 'header = "Accept: application/vnd.github+json"\n'; } |
    curl -fsS -K - -X "$1" "$2" ${3:+-d "$3"}
}
inst=$(call GET "$api/repos/$repo/installation" | jq -er .id) ||
  { echo "app-token: id4me-reviewer is not installed on $repo" >&2; exit 1; }
name=${repo#*/}
call POST "$api/app/installations/$inst/access_tokens" \
  "{\"repositories\":[\"$name\"],\"permissions\":{\"pull_requests\":\"write\",\"statuses\":\"write\",\"contents\":\"read\"}}" |
  jq -er .token
