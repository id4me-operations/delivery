#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FAKE=$(mktemp -d)
export FAKE GH="$root/tests/fake-gh" GIT="$root/tests/fake-git" RISKELLE_BIN="$root/tests/fake-riskelle"
trap 'rm -rf "$FAKE"' EXIT
mkdir -p "$FAKE/api"
a="$FAKE/api"
echo '[{"login":"person"}]' >"$a/orgs_id4me-operations_teams_approvers_members.json"
echo '{"head":{"sha":"h2"},"base":{"ref":"main"},"user":{"login":"agent"}}' >"$a/repos_id4me-operations_dashboard_pulls_5.json"
echo '{"statuses":[]}' >"$a/repos_id4me-operations_dashboard_commits_h2_status.json"

state() { jq -rs 'last.state' "$FAKE/posted"; }
run() { rm -f "$FAKE/posted"; FAKE_LEVEL=$1 "$root/scripts/risk-approval.sh" dashboard 5 >/dev/null; }

echo '[]' >"$a/repos_id4me-operations_dashboard_pulls_5_reviews.json"
run Low
[ "$(state)" = success ] || { echo "Low was not approved: $(state)"; exit 1; }
run High
[ "$(state)" = pending ] || { echo "High with no review was $(state)"; exit 1; }

echo '[{"user":{"login":"person"},"state":"APPROVED","commit_id":"h1"}]' >"$a/repos_id4me-operations_dashboard_pulls_5_reviews.json"
run High
[ "$(state)" = pending ] || { echo "an approval of an older head counted"; exit 1; }

echo '[{"user":{"login":"agent"},"state":"APPROVED","commit_id":"h2"},{"user":{"login":"stranger"},"state":"APPROVED","commit_id":"h2"}]' >"$a/repos_id4me-operations_dashboard_pulls_5_reviews.json"
run Medium
[ "$(state)" = pending ] || { echo "the author's or a non-approver's approval counted"; exit 1; }

echo '[{"user":{"login":"person"},"state":"APPROVED","commit_id":"h2"},{"user":{"login":"person"},"state":"COMMENTED","commit_id":"h2"}]' >"$a/repos_id4me-operations_dashboard_pulls_5_reviews.json"
run High
[ "$(state)" = success ] || { echo "an approvers review of the head did not count: $(state)"; exit 1; }
[ "$(jq -rs 'last.context' "$FAKE/posted")" = id4me-operations/risk-approval ] || { echo "the status context is wrong"; exit 1; }

echo '[{"user":{"login":"person"},"state":"APPROVED","commit_id":"h2"},{"user":{"login":"person"},"state":"CHANGES_REQUESTED","commit_id":"h2"}]' >"$a/repos_id4me-operations_dashboard_pulls_5_reviews.json"
run High
[ "$(state)" = pending ] || { echo "a later request for changes did not withdraw the approval"; exit 1; }
