#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail=0
pass=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $*"; }
need() { local msg=$1; shift; if "$@" >/dev/null 2>&1; then ok; else bad "$msg"; fi; }
never() { local msg=$1; shift; if "$@" >/dev/null 2>&1; then bad "$msg"; else ok; fi; }

for f in "$root"/scripts/*.sh "$root"/tests/*.sh "$root"/tests/fake-*; do
  need "$f is not valid bash" bash -n "$f"
  need "$f is not executable" [ -x "$f" ]
done
if command -v shellcheck >/dev/null; then
  need "shellcheck" shellcheck -x -e SC1091,SC2016 "$root"/scripts/*.sh "$root"/tests/*.sh
fi
if grep -rnE '^[[:space:]]*#[^!]' "$root/scripts" "$root/tests" "$root/.github" "$root/rulesets"; then
  bad "a file carries a comment"
else
  ok
fi

for f in "$root"/rulesets/*.json; do
  need "$f is not JSON" jq -e . "$f"
  need "$f lets an actor bypass it" [ "$(jq '.bypass_actors | length' "$f")" = 0 ]
  need "$f is not active" [ "$(jq -r .enforcement "$f")" = active ]
  need "$f is not a repository ruleset" [ "$(jq -c '.conditions | keys' "$f")" = '["ref_name"]' ]
done
main="$root/rulesets/main.json"
for t in deletion non_fast_forward pull_request required_status_checks; do
  need "main has no $t rule" jq -e --arg t "$t" '[.rules[].type] | index($t)' "$main"
done
need "main's required statuses are not all pinned to an app" jq -e '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | .integration_id | numbers] | length == 2' "$main"
for c in check id4me-reviewer/approved; do
  need "main does not require $c" jq -e --arg c "$c" '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] | index($c)' "$main"
done
need "id4me-reviewer/approved is not pinned to the id4me-reviewer app" jq -e '.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | select(.context == "id4me-reviewer/approved") | .integration_id == 5485746' "$main"
need "main does not cover the default branch" jq -e '.conditions.ref_name.include == ["~DEFAULT_BRANCH"]' "$main"
need "main allows a merge method other than merge or squash" jq -e '.rules[] | select(.type == "pull_request") | .parameters.allowed_merge_methods == ["merge","squash"]' "$main"

never "a workflow runs on a self-hosted runner" grep -q 'self-hosted' "$root"/.github/workflows/*.yml
never "a workflow applies a ruleset" grep -rq 'rulesets.sh apply' "$root/.github"
never "a workflow holds a GitHub App key" grep -rqiE 'app_key|private.key' "$root/.github"
need "lab-deploy.yml deploys off a push to main" grep -qF "github.event_name != 'push' || github.ref != 'refs/heads/main'" "$root/.github/workflows/lab-deploy.yml"
never "lab-deploy.yml deploys a tag" grep -q 'refs/tags' "$root/.github/workflows/lab-deploy.yml"
need "the lab identity accepts more than a push to main" grep -q 'event_name: "push", ref: "refs/heads/main", ref_type: "branch"' "$root/scripts/identity.sh"

for t in "$root"/tests/*.test.sh; do
  if out=$("$t" 2>&1); then ok; else bad "$(basename "$t"): $out"; fi
done

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
