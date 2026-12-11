#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$here/lib.sh"
: "${GUARD_IDENTITY_ID:?GUARD_IDENTITY_ID not set}" "${GUARD_PROJECT_ID:?GUARD_PROJECT_ID not set}"
access=$(infisical_login "$GUARD_IDENTITY_ID" "${GUARD_OIDC_AUDIENCE:-id4me-operations-guard}")
GUARD_APP_ID=$(infisical_secret "$access" "$GUARD_PROJECT_ID" prod / GUARD_APP_ID)
GUARD_APP_KEY=$(infisical_secret "$access" "$GUARD_PROJECT_ID" prod / GUARD_APP_KEY)
unset access
token=$(GUARD_APP_ID="$GUARD_APP_ID" GUARD_APP_KEY="$GUARD_APP_KEY" "$here/app-token.sh")
unset GUARD_APP_KEY
mask "$token"
printf '%s' "$token"
