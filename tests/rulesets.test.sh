#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FAKE=$(mktemp -d)
export FAKE GH="$root/tests/fake-gh" RULESETS_DIR="$FAKE/decl"
trap 'rm -rf "$FAKE"' EXIT
mkdir -p "$FAKE/api" "$FAKE/decl"
api="$FAKE/api/repos_id4me-operations_id4me-dashboard_rulesets"
cp "$root/rulesets/main.json" "$FAKE/decl/main.json"
echo '[{"name":"id4me-dashboard","archived":false},{"name":"old","archived":true}]' >"$FAKE/api/orgs_id4me-operations_repos.json"
echo '[{"id":7,"name":"main","source_type":"Repository"},{"id":9,"name":"main","source_type":"Organization"}]' >"$api.json"
caller="$FAKE/api/repos_id4me-operations_id4me-dashboard_contents_.github_workflows_risk.yml.json"
model="$FAKE/api/repos_id4me-operations_id4me-delivery_contents_.github_workflows_risk.yml.json"
cp "$root/.github/workflows/risk.yml" "$model"
cp "$model" "$caller"
jq '. + {id: 7, source_type: "Repository", source: "id4me-operations/id4me-dashboard", current_user_can_bypass: "never", rules: (.rules | reverse | map(if .type == "pull_request" then .parameters += {required_reviewers: []} else . end))}' \
  "$FAKE/decl/main.json" >"${api}_7.json"
out=$("$root/scripts/rulesets.sh" check) || { echo "a matching ruleset is drift: $out"; exit 1; }
grep -q 'id4me-dashboard: main: matches' <<<"$out" || { echo "check said: $out"; exit 1; }
if grep -q '^old' <<<"$out"; then echo "an archived repo was checked: $out"; exit 1; fi

jq '.bypass_actors = [{"actor_id":1,"actor_type":"OrganizationAdmin","bypass_mode":"always"}]' "${api}_7.json" >"$FAKE/x" && mv "$FAKE/x" "${api}_7.json"
if out=$("$root/scripts/rulesets.sh" check); then echo "a bypass actor went unreported"; exit 1; fi
grep -q 'bypass_actors' <<<"$out" || { echo "check said: $out"; exit 1; }

jq '.bypass_actors = [] | .rules = [.rules[] | select(.type != "deletion")]' "${api}_7.json" >"$FAKE/x" && mv "$FAKE/x" "${api}_7.json"
if out=$("$root/scripts/rulesets.sh" check); then echo "a missing rule went unreported"; exit 1; fi
grep -q 'rule deletion' <<<"$out" || { echo "check said: $out"; exit 1; }

echo '[{"id":9,"name":"main","source_type":"Organization"}]' >"$api.json"
if out=$("$root/scripts/rulesets.sh" check); then echo "a missing ruleset went unreported"; exit 1; fi
grep -q 'id4me-dashboard: has no ruleset named "main"' <<<"$out" || { echo "check said: $out"; exit 1; }

if GITHUB_ACTIONS=true "$root/scripts/rulesets.sh" apply >/dev/null 2>&1; then
  echo "apply ran in a workflow"; exit 1
fi
[ ! -s "$FAKE/writes" ] || { echo "a refused apply wrote: $(cat "$FAKE/writes")"; exit 1; }
env -u GITHUB_ACTIONS "$root/scripts/rulesets.sh" apply id4me-dashboard >/dev/null 2>&1 || true
grep -qx 'POST repos/id4me-operations/id4me-dashboard/rulesets' "$FAKE/writes" || { echo "apply did not create the missing ruleset: $(cat "$FAKE/writes" 2>/dev/null)"; exit 1; }

jq '.rules = [.rules[] | select(.type != "deletion")]' "$FAKE/decl/main.json" >"${api}_7.json"
echo '[{"id":7,"name":"main","source_type":"Repository"}]' >"$api.json"
: >"$FAKE/writes"
env -u GITHUB_ACTIONS "$root/scripts/rulesets.sh" apply id4me-dashboard >/dev/null 2>&1 || true
grep -qx 'PUT repos/id4me-operations/id4me-dashboard/rulesets/7' "$FAKE/writes" || { echo "apply did not update the drifted ruleset: $(cat "$FAKE/writes")"; exit 1; }

rm "$caller"
echo 'gh: Not Found (HTTP 404)' >"$caller.err"
jq '.rules = [.rules[] | select(.type != "deletion") | if .type == "required_status_checks" then .parameters.required_status_checks |= map(select(.context != "riskelle")) else . end]' "$FAKE/decl/main.json" >"${api}_7.json"
: >"$FAKE/writes"
: >"$FAKE/posted"
if out=$(env -u GITHUB_ACTIONS "$root/scripts/rulesets.sh" apply id4me-dashboard 2>&1); then echo "apply to a repo with no riskelle caller succeeded: $out"; exit 1; fi
grep -qx 'PUT repos/id4me-operations/id4me-dashboard/rulesets/7' "$FAKE/writes" || { echo "apply did not fix the other drift of a repo with no risk.yml: $(cat "$FAKE/writes")"; exit 1; }
jq -se '[.[] | .rules[]? | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] | (index("riskelle") | not) and (index("check") != null)' "$FAKE/posted" >/dev/null ||
  { echo "apply posted riskelle to a repo with no risk.yml: $(cat "$FAKE/posted")"; exit 1; }
grep -q 'id4me-dashboard: main: riskelle not required yet: the repo has no .github/workflows/risk.yml' <<<"$out" || { echo "apply said: $out"; exit 1; }
[ "$(grep -c 'contents/.github/workflows/risk.yml' "$FAKE/calls")" -ge 1 ] || { echo "apply did not read the riskelle caller"; exit 1; }

jq '.rules = [.rules[] | select(.type != "deletion")]' "$FAKE/decl/main.json" >"${api}_7.json"
: >"$FAKE/writes"
: >"$FAKE/posted"
if out=$(env -u GITHUB_ACTIONS "$root/scripts/rulesets.sh" apply id4me-dashboard 2>&1); then echo "apply to a repo with no riskelle caller succeeded: $out"; exit 1; fi
jq -se '[.[] | .rules[]? | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] | index("riskelle") != null' "$FAKE/posted" >/dev/null ||
  { echo "apply dropped riskelle the live ruleset already required: $(cat "$FAKE/posted")"; exit 1; }
grep -q 'id4me-dashboard: main: riskelle kept: the live ruleset requires it' <<<"$out" || { echo "apply said: $out"; exit 1; }

echo 'gh: Bad Gateway (HTTP 502)' >"${api}_7.json.err"
: >"$FAKE/writes"
if out=$(env -u GITHUB_ACTIONS "$root/scripts/rulesets.sh" apply id4me-dashboard 2>&1); then echo "apply with an unreadable live ruleset succeeded: $out"; exit 1; fi
[ ! -s "$FAKE/writes" ] || { echo "apply wrote a ruleset whose live riskelle requirement could not be read: $(cat "$FAKE/writes")"; exit 1; }
grep -q 'id4me-dashboard: main: not applied: the live ruleset 7 could not be read' <<<"$out" || { echo "apply said: $out"; exit 1; }
rm "${api}_7.json.err"

echo 'gh: Bad Gateway (HTTP 502)' >"$caller.err"
: >"$FAKE/writes"
: >"$FAKE/posted"
if out=$(env -u GITHUB_ACTIONS "$root/scripts/rulesets.sh" apply id4me-dashboard 2>&1); then echo "apply with an unreadable riskelle caller succeeded: $out"; exit 1; fi
[ ! -s "$FAKE/writes" ] || { echo "apply wrote a ruleset while the riskelle caller could not be read: $(cat "$FAKE/writes")"; exit 1; }
grep -q 'id4me-dashboard: main: not applied: whether the repo.s default branch has .github/workflows/risk.yml could not be read' <<<"$out" || { echo "apply said: $out"; exit 1; }
rm "$caller.err"
cp "$model" "$caller"

jq '. + {id: 7, source_type: "Repository"}' "$FAKE/decl/main.json" >"${api}_7.json"
sed 's/cancel-in-progress: true/cancel-in-progress: false/' "$model" >"$caller"
if out=$("$root/scripts/rulesets.sh" check id4me-dashboard); then echo "a risk.yml unlike the model went unreported: $out"; exit 1; fi
grep -q "id4me-dashboard: .github/workflows/risk.yml differs from id4me-operations/id4me-delivery's on main" <<<"$out" || { echo "check said: $out"; exit 1; }
grep -q 'id4me-dashboard: main: matches' <<<"$out" || { echo "check said: $out"; exit 1; }
cp "$model" "$caller"

unset RULESETS_DIR
mkdir -p "$FAKE/main"
echo '[{"name":"main.json"},{"name":"README"}]' >"$FAKE/api/repos_id4me-operations_id4me-delivery_contents_rulesets.json"
cp "$root/rulesets/main.json" "$FAKE/api/repos_id4me-operations_id4me-delivery_contents_rulesets_main.json.json"
jq '. + {id: 7, source_type: "Repository"}' "$root/rulesets/main.json" >"${api}_7.json"
out=$("$root/scripts/rulesets.sh" check id4me-dashboard) || { echo "the declarations on main were not read: $out"; exit 1; }
grep -q 'repos/id4me-operations/id4me-delivery/contents/rulesets/main.json?ref=main' "$FAKE/calls" || { echo "check did not read id4me-delivery's main"; exit 1; }
: >"$FAKE/writes"
: >"$FAKE/calls"
out=$(env -u GITHUB_ACTIONS "$root/scripts/rulesets.sh" apply id4me-dashboard 2>&1) || { echo "apply from the declarations on main failed: $out"; exit 1; }
grep -q 'id4me-dashboard: main: matches' <<<"$out" || { echo "apply said: $out"; exit 1; }
grep -q 'repos/id4me-operations/id4me-delivery/contents/rulesets/main.json?ref=main' "$FAKE/calls" || { echo "apply did not read id4me-delivery's main"; exit 1; }
[ ! -s "$FAKE/writes" ] || { echo "apply wrote a matching ruleset: $(cat "$FAKE/writes")"; exit 1; }
