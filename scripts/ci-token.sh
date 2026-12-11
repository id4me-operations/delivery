#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$here/lib.sh"
: "${LEVEL0_IDENTITY_ID:?LEVEL0_IDENTITY_ID not set}" "${LEVEL0_PROJECT_ID:?LEVEL0_PROJECT_ID not set}"
access=$(infisical_login "$LEVEL0_IDENTITY_ID" "${LEVEL0_OIDC_AUDIENCE:-id4me-operations-level0}")
LEVEL0_APP_ID=$(infisical_secret "$access" "$LEVEL0_PROJECT_ID" prod / LEVEL0_APP_ID)
LEVEL0_APP_KEY=$(infisical_secret "$access" "$LEVEL0_PROJECT_ID" prod / LEVEL0_APP_KEY)
unset access
token=$(LEVEL0_APP_ID="$LEVEL0_APP_ID" LEVEL0_APP_KEY="$LEVEL0_APP_KEY" "$here/app-token.sh")
unset LEVEL0_APP_KEY
mask "$token"
printf '%s' "$token"
