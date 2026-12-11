#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$here/lib.sh"
api="${GITHUB_API_URL:-https://api.github.com}"
: "${LEVEL0_APP_ID:?LEVEL0_APP_ID not set}" "${LEVEL0_APP_KEY:?LEVEL0_APP_KEY not set}"

b64() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
now=$(date +%s)
head=$(printf '{"alg":"RS256","typ":"JWT"}' | b64)
claims=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' $((now - 60)) $((now + 540)) "$LEVEL0_APP_ID" | b64)
sig=$(printf '%s.%s' "$head" "$claims" | openssl dgst -sha256 -sign <(printf '%s\n' "$LEVEL0_APP_KEY") | b64)
jwt="$head.$claims.$sig"

call() {
  { printf 'header = "Authorization: Bearer %s"\n' "$jwt"
    printf 'header = "Accept: application/vnd.github+json"\n'; } |
    curl -fsS -K - -X "$1" "$2" ${3:+-d "$3"}
}
inst=$(call GET "$api/orgs/$ORG/installation" | jq -er .id) ||
  { echo "app-token: id4me-operations-level0 is not installed on $ORG" >&2; exit 1; }
perms='{"statuses":"write","pull_requests":"read","contents":"read","members":"read"}'
[ -z "${LEVEL0_TOKEN_PERMISSIONS:-}" ] || perms=$LEVEL0_TOKEN_PERMISSIONS
call POST "$api/app/installations/$inst/access_tokens" "$(jq -nc --argjson p "$perms" '{permissions: $p}')" |
  jq -er .token
