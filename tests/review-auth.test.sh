#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/review"
openssl genrsa -out "$T/key.pem" 2048 2>/dev/null
export T PATH="$T/bin:$PATH" GITHUB_API_URL=https://gh.test INFISICAL_API_URL=https://inf.test/api SATELLE_URL=https://sat.test
cat >"$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$T/argv"
cfg= body= url=
if [ "${1:-}" = -fsS ] && [ "${2:-}" = -K ]; then cfg=$(cat); fi
while [ $# -gt 0 ]; do
  case "$1" in
    -X | -H | -K) shift 2 ;;
    -d) body=$2; shift 2 ;;
    -*) shift ;;
    *) url=$1; shift ;;
  esac
done
[ "$body" != @- ] || body=$(cat)
printf '%s\n' "$cfg" >>"$T/headers"
[ -z "$body" ] || printf '%s\n' "$body" >>"$T/bodies"
case "$url" in
  https://oidc.test/*audience=satelle.dev) echo '{"value":"oidc-sat-1"}' ;;
  https://oidc.test/*) echo '{"value":"oidc-jwt-1"}' ;;
  https://sat.test/satelleserver.agents.v1.AgentService/ExchangeWorkloadToken) [ -e "$T/sat_refuse" ] && exit 22; echo '{"token":"sat-ledger-1","expiresAt":"2026-12-12T02:00:00Z"}' ;;
  https://inf.test/api/v1/auth/oidc-auth/login) echo '{"accessToken":"inf-access-1"}' ;;
  https://inf.test/api/v3/secrets/raw*) cat "$T/secrets.json" ;;
  https://gh.test/repos/o/r/installation) [ -e "$T/not_installed" ] && exit 22; echo '{"id":55}' ;;
  https://gh.test/app/installations/55/access_tokens) echo '{"token":"ghs_minted"}' ;;
  *) echo "fake curl: unexpected $url" >&2; exit 9 ;;
esac
EOF
chmod +x "$T/bin/curl"
realjq=$(PATH=${PATH#"$T/bin:"} command -v jq)
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"$T/jqargv"\nexec %s "$@"\n' "$realjq" >"$T/bin/jq"
chmod +x "$T/bin/jq"
fail() { echo "$1"; exit 1; }

key=$(cat "$T/key.pem")
tok=$(REVIEWER_APP_ID=123 REVIEWER_APP_KEY="$key" "$root/review/app-token.sh" o/r)
[ "$tok" = ghs_minted ] || fail "app-token.sh did not print the installation token: $tok"
jq -e '.repositories == ["r"] and .permissions == {pull_requests: "write", statuses: "write", contents: "read"}' "$T/bodies" >/dev/null ||
  fail "the installation token is not scoped to the one repo, with pull_requests and statuses write and contents read: $(cat "$T/bodies")"
grep -q 'Authorization: Bearer ey' "$T/headers" || fail "the App JWT was not sent as a header on stdin"
if grep -q 'ey[A-Za-z0-9_-]\{10,\}\.' "$T/argv"; then fail "the App JWT reached curl's argv"; fi
if grep -q 'PRIVATE KEY' "$T/argv"; then fail "the App key reached curl's argv"; fi
: >"$T/not_installed"
if REVIEWER_APP_ID=123 REVIEWER_APP_KEY="$key" "$root/review/app-token.sh" o/r >"$T/out" 2>&1; then fail "app-token.sh minted a token where the App is not installed"; fi
grep -q 'id4me-reviewer is not installed on o/r' "$T/out" || fail "app-token.sh did not say the App is not installed: $(cat "$T/out")"
rm -f "$T/not_installed"
if REVIEWER_APP_ID=123 "$root/review/app-token.sh" o/r >/dev/null 2>&1; then fail "app-token.sh ran without the App key"; fi

cp "$root/review/run.sh" "$root/review/ledger-project.sh" "$T/review/"
cat >"$T/review/app-token.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s %s\n' "$REVIEWER_APP_ID" "$1" >"$T/app-token.args"
[ -n "$REVIEWER_APP_KEY" ] && echo ghs_minted
EOF
cat >"$T/review/review.sh" <<'EOF'
#!/usr/bin/env bash
env >"$T/review.env"
printf '%s %s\n' "$1" "$2" >"$T/review.args"
EOF
chmod +x "$T/review/run.sh" "$T/review/app-token.sh" "$T/review/review.sh" "$T/review/ledger-project.sh"
secrets() { jq -n --arg k "$key" --arg o "$1" '{secrets: [{secretKey: "ID4ME_REVIEWER_APP_ID", secretValue: "123"}, {secretKey: "ID4ME_REVIEWER_APP_KEY", secretValue: $k}, {secretKey: "CLAUDE_CODE_OAUTH_TOKEN", secretValue: $o}]}' >"$T/secrets.json"; }
run() { : >"$T/argv"; : >"$T/headers"; : >"$T/bodies"; : >"$T/jqargv"
  local s=0
  ACTIONS_ID_TOKEN_REQUEST_URL='https://oidc.test/token?x=1' ACTIONS_ID_TOKEN_REQUEST_TOKEN=gha-request-1 \
    REVIEWER_IDENTITY_ID=ident-1 REVIEWER_PROJECT_ID=proj-1 "$T/review/run.sh" "${1:-o/r}" 7 >"$T/out" 2>&1 || s=$?
  cp "$T/jqargv" "$T/jqrun"
  return "$s"; }

secrets claude-oauth-1
run || fail "run.sh failed: $(cat "$T/out")"
grep -q 'https://oidc.test/token?x=1&audience=id4me-operations-pr-reviewer' "$T/argv" || fail "run.sh asked for another OIDC audience: $(cat "$T/argv")"
jq -e 'select(.identityId) | .identityId == "ident-1" and .jwt == "oidc-jwt-1"' "$T/bodies" >/dev/null || fail "run.sh did not log in as the reviewer identity with the job's OIDC token"
grep -q 'workspaceId=proj-1&environment=ci&secretPath=/' "$T/argv" || fail "run.sh did not read ci:/ of the reviewer project"
for s in gha-request-1 oidc-jwt-1 inf-access-1 claude-oauth-1 ghs_minted 'PRIVATE KEY'; do
  if grep -q -- "$s" "$T/argv"; then fail "$s reached curl's argv"; fi
done
for s in oidc-jwt-1 inf-access-1 claude-oauth-1 ghs_minted; do
  grep -qx "::add-mask::$s" "$T/out" || fail "run.sh did not mask $s"
done
grep -qx "::add-mask::-----BEGIN PRIVATE KEY-----" "$T/out" || grep -qx "::add-mask::-----BEGIN RSA PRIVATE KEY-----" "$T/out" || fail "run.sh did not mask the App key's lines"
[ "$(cat "$T/app-token.args")" = "123 o/r" ] || fail "run.sh did not mint for the repo under review: $(cat "$T/app-token.args")"
[ "$(cat "$T/review.args")" = "o/r 7" ] || fail "run.sh did not review the pull request it was given"
grep -qx 'GH_TOKEN=ghs_minted' "$T/review.env" || fail "review.sh did not get the installation token"
grep -qx 'CLAUDE_CODE_OAUTH_TOKEN=claude-oauth-1' "$T/review.env" || fail "review.sh did not get the model credential"
if grep -q 'PRIVATE KEY\|^REVIEWER_APP_KEY=\|inf-access-1\|oidc-jwt-1' "$T/review.env"; then fail "the App key, the Infisical token or the OIDC token reached review.sh"; fi

secrets ""
rm -f "$T/review.args"
if run; then fail "run.sh went on with CLAUDE_CODE_OAUTH_TOKEN missing"; fi
grep -q 'CLAUDE_CODE_OAUTH_TOKEN is missing' "$T/out" || fail "run.sh did not name the missing secret: $(cat "$T/out")"
[ ! -e "$T/review.args" ] || fail "run.sh reviewed with a secret missing"

secrets claude-oauth-1
run || fail "run.sh failed: $(cat "$T/out")"
grep -qx 'SATELLE_TOKEN=' "$T/review.env" || fail "a repo with no ledger got a ledger token"
grep -q 'audience=satelle.dev' "$T/argv" && fail "a repo with no ledger asked for a satelle.dev OIDC token"
run id4me-operations/r || fail "run.sh failed for an id4me-operations repo: $(cat "$T/out")"
grep -q 'https://oidc.test/token?x=1&audience=satelle.dev' "$T/argv" || fail "run.sh did not ask for an OIDC token for satelle.dev"
jq -e 'select(.workloadToken) | .workloadToken == "oidc-sat-1"' "$T/bodies" >/dev/null || fail "run.sh did not exchange the job's OIDC token at satelle.dev"
grep -qx 'SATELLE_TOKEN=sat-ledger-1' "$T/review.env" || fail "review.sh did not get the read-only ledger token"
for s in oidc-sat-1 sat-ledger-1; do
  grep -qx "::add-mask::$s" "$T/out" || fail "run.sh did not mask $s"
  if grep -q -- "$s" "$T/argv"; then fail "$s reached curl's argv"; fi
  if grep -q -- "$s" "$T/jqrun"; then fail "$s reached jq's argv"; fi
done
: >"$T/sat_refuse"
rm -f "$T/review.args"
if run id4me-operations/r; then fail "run.sh went on when satelle.dev refused the exchange"; fi
grep -q 'satelle.dev refused this job' "$T/out" || fail "run.sh did not say satelle.dev refused: $(cat "$T/out")"
if GITHUB_REPOSITORY=o/d GITHUB_REPOSITORY_OWNER_ID=11 GITHUB_REPOSITORY_ID=22 GITHUB_REF=refs/heads/main run id4me-operations/r; then fail "run.sh went on when satelle.dev refused the exchange"; fi
grep -qF "a read-only agent must trust this job's immutable subject repo:o@11/d@22:ref:refs/heads/main" "$T/out" || fail "run.sh did not name the job's immutable subject from GitHub's variables: $(cat "$T/out")"
[ ! -e "$T/review.args" ] || fail "run.sh reviewed with no ledger token"
