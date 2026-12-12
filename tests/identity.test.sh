#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
export T PATH="$T/bin:$PATH" GH="$T/bin/gh" INFISICAL_TOKEN=inf-secret INFISICAL_ORG_ID=org-1 INFISICAL_API_URL=https://inf.test/api
cat >"$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
case "$*" in *inf-secret*) echo "token in argv" >>"$T/leaks" ;; esac
cat >/dev/null
method=GET url= body=
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method=$2; shift 2 ;;
    -d) body=$2; shift 2 ;;
    -K | -H) shift 2 ;;
    -*) shift ;;
    *) url=$1; shift ;;
  esac
done
path=${url#https://inf.test/api}
printf '%s %s\n' "$method" "$path" >>"$T/calls"
[ -z "$body" ] || printf '%s\n' "$body" >>"$T/bodies"
case "$method $path" in
  "GET /v2/organizations/org-1/identity-memberships") cat "$T/members" ;;
  "POST /v1/identities") echo '{"identity":{"id":"id-new"}}' ;;
  "GET /v2/workspace/"*) exit 22 ;;
  *) echo '{}' ;;
esac
EOF
cat >"$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$1" in api) printf '%s\n' "$*" >>"$T/ghapi" ;; esac
case "$1 $2" in
  "api orgs/id4me-operations") echo 367654536; exit 0 ;;
  "api repos/id4me-operations/id4me-delivery") echo 1492114884; exit 0 ;;
esac
printf '%s\n' "$*" >>"$T/gh"
EOF
chmod +x "$T/bin/curl" "$T/bin/gh"
reset() { : >"$T/calls"; : >"$T/bodies"; : >"$T/gh"; : >"$T/ghapi"; echo '{"identityMemberships":[]}' >"$T/members"; }
fail() { echo "$1"; exit 1; }

reset
if "$root/scripts/identity.sh" plan >/dev/null 2>&1; then fail "identity.sh ran without naming an identity"; fi
if "$root/scripts/identity.sh" plan other >/dev/null 2>&1; then fail "identity.sh ran for an unknown identity"; fi
[ ! -s "$T/ghapi" ] || fail "identity.sh called gh before it knew the identity: $(cat "$T/ghapi")"

reset
out=$(REVIEWER_PROJECT_ID=proj-r "$root/scripts/identity.sh" plan reviewer)
grep -q '"job_workflow_ref":"id4me-operations/id4me-delivery/.github/workflows/pr-review.yml@refs/heads/main"' <<<"$out" || fail "the reviewer identity is not bound to pr-review.yml on main: $out"
grep -q '"event_name":"workflow_dispatch"' <<<"$out" || fail "the reviewer identity accepts more than a dispatch: $out"
grep -q '"repository_id":"1492114884"' <<<"$out" || fail "the reviewer identity is not bound to this repository's id: $out"
grep -q '"repository_owner_id":"367654536"' <<<"$out" || fail "the reviewer identity is not bound to the organisation's id: $out"
if grep -qE '"repository(_owner)?":' <<<"$out"; then fail "the reviewer identity is bound to a name a rename changes: $out"; fi
if grep -qv '^GET ' "$T/calls"; then fail "plan wrote: $(cat "$T/calls")"; fi
[ ! -s "$T/gh" ] || fail "plan set a variable: $(cat "$T/gh")"

reset
REVIEWER_PROJECT_ID=proj-r "$root/scripts/identity.sh" apply reviewer >/dev/null
grep -qx 'POST /v1/identities' "$T/calls" || fail "apply did not create the reviewer identity"
grep -qx 'POST /v1/auth/oidc-auth/identities/id-new' "$T/calls" || fail "apply did not bind OIDC to the new identity"
grep -qx 'POST /v2/workspace/proj-r/identity-memberships/id-new' "$T/calls" || fail "apply did not make the identity a member of the reviewer project"
grep -q '"name":"id4me-operations-pr-reviewer"' "$T/bodies" || fail "the identity is not id4me-operations-pr-reviewer"
grep -q '"boundAudiences":"id4me-operations-pr-reviewer"' "$T/bodies" || fail "the audience is not the one review/run.sh asks for"
grep -q '"role":"viewer"' "$T/bodies" || fail "the identity is not a viewer"
grep -qx 'variable set REVIEWER_IDENTITY_ID --repo id4me-operations/id4me-delivery --body id-new' "$T/gh" || fail "apply did not set REVIEWER_IDENTITY_ID: $(cat "$T/gh")"
grep -qx 'variable set REVIEWER_PROJECT_ID --repo id4me-operations/id4me-delivery --body proj-r' "$T/gh" || fail "apply did not set REVIEWER_PROJECT_ID: $(cat "$T/gh")"
grep -q 'id4me-operations-pr-reviewer' "$root/review/run.sh" || fail "review/run.sh asks for another audience"

reset
echo '{"identityMemberships":[{"identity":{"id":"id-old","name":"id4me-operations-pr-reviewer"}}]}' >"$T/members"
REVIEWER_PROJECT_ID=proj-r "$root/scripts/identity.sh" apply reviewer >/dev/null
grep -qx 'PATCH /v1/auth/oidc-auth/identities/id-old' "$T/calls" || fail "apply did not update the existing identity"
if grep -qx 'POST /v1/identities' "$T/calls"; then fail "apply created a second identity"; fi

reset
LAB_DEPLOY_PROJECT_ID=proj-l "$root/scripts/identity.sh" apply lab-deploy >/dev/null
grep -q '"job_workflow_ref":"id4me-operations/id4me-delivery/.github/workflows/lab-deploy.yml@refs/heads/main"' "$T/bodies" || fail "the lab identity is not bound to lab-deploy.yml on id4me-delivery's main"
grep -q '"repository_owner_id":"367654536"' "$T/bodies" || fail "the lab identity is not bound to the organisation's id"
[ ! -s "$T/gh" ] || fail "the lab identity set a variable: $(cat "$T/gh")"

[ ! -e "$T/leaks" ] || fail "the Infisical token reached a command line"
