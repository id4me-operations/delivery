#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FAKE=$(mktemp -d)
export FAKE GH="$root/tests/fake-gh" RULESETS_DIR="$FAKE/decl"
trap 'rm -rf "$FAKE"' EXIT
mkdir -p "$FAKE/api" "$FAKE/decl"
jq '.rules[3].parameters.required_status_checks[2].integration_id = 999' "$root/rulesets/main.json" >"$FAKE/decl/main.json"
echo '[{"id":7,"name":"main","source_type":"Organization"}]' >"$FAKE/api/orgs_id4me-operations_rulesets.json"
jq '. + {id: 7, source_type: "Organization", source: "id4me-operations", current_user_can_bypass: "never", rules: (.rules | reverse | map(if .type == "pull_request" then .parameters += {required_reviewers: []} else . end))}' \
  "$FAKE/decl/main.json" >"$FAKE/api/orgs_id4me-operations_rulesets_7.json"
out=$("$root/scripts/rulesets.sh" check) || { echo "a matching ruleset is drift: $out"; exit 1; }
grep -q 'main: matches' <<<"$out" || { echo "check said: $out"; exit 1; }

jq '.bypass_actors = [{"actor_id":1,"actor_type":"OrganizationAdmin","bypass_mode":"always"}]' "$FAKE/api/orgs_id4me-operations_rulesets_7.json" >"$FAKE/x" &&
  mv "$FAKE/x" "$FAKE/api/orgs_id4me-operations_rulesets_7.json"
if out=$("$root/scripts/rulesets.sh" check); then echo "a bypass actor went unreported"; exit 1; fi
grep -q 'bypass_actors' <<<"$out" || { echo "check said: $out"; exit 1; }

jq '.bypass_actors = [] | .rules = [.rules[] | select(.type != "deletion")]' "$FAKE/api/orgs_id4me-operations_rulesets_7.json" >"$FAKE/x" &&
  mv "$FAKE/x" "$FAKE/api/orgs_id4me-operations_rulesets_7.json"
if out=$("$root/scripts/rulesets.sh" check); then echo "a missing rule went unreported"; exit 1; fi
grep -q 'rule deletion' <<<"$out" || { echo "check said: $out"; exit 1; }

echo '[]' >"$FAKE/api/orgs_id4me-operations_rulesets.json"
if out=$("$root/scripts/rulesets.sh" check); then echo "a missing ruleset went unreported"; exit 1; fi
grep -q 'has no ruleset named "main"' <<<"$out" || { echo "check said: $out"; exit 1; }

if GITHUB_ACTIONS=true GITHUB_REPOSITORY=id4me-operations/dashboard GITHUB_REF=refs/heads/main "$root/scripts/rulesets.sh" apply >/dev/null 2>&1; then
  echo "apply ran from another repository"; exit 1
fi
[ ! -s "$FAKE/writes" ] || { echo "a refused apply wrote: $(cat "$FAKE/writes")"; exit 1; }
GITHUB_ACTIONS=true GITHUB_REPOSITORY=id4me-operations/delivery GITHUB_REF=refs/heads/main "$root/scripts/rulesets.sh" apply >/dev/null 2>&1 || true
grep -q 'POST orgs/id4me-operations/rulesets' "$FAKE/writes" || { echo "apply did not create the missing ruleset"; exit 1; }
