#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail=0
pass=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $*"; }
need() { local msg=$1; shift; if "$@" >/dev/null 2>&1; then ok; else bad "$msg"; fi; }
never() { local msg=$1; shift; if "$@" >/dev/null 2>&1; then bad "$msg"; else ok; fi; }

for f in "$root"/scripts/*.sh "$root"/tests/*.sh "$root"/review/*.sh "$root"/actions/*/*.sh; do
  need "$f is not valid bash" bash -n "$f"
  need "$f is not executable" [ -x "$f" ]
done
if command -v shellcheck >/dev/null; then
  need "shellcheck" shellcheck -x -e SC1091,SC2016 "$root"/scripts/*.sh "$root"/tests/*.sh "$root"/review/review.sh "$root"/review/run.sh "$root"/review/app-token.sh "$root"/actions/*/rerun-lost.sh
  need "shellcheck of the moved tests" shellcheck -x -e SC1091,SC2016,SC2015 "$root"/review/*.test.sh "$root"/actions/*/*.test.sh
fi
if grep -rnE '^[[:space:]]*#[^!]|[[:space:]]#[[:space:]]' "$root/scripts" "$root/tests" "$root/.github" "$root/review"/*.sh "$root/actions"; then
  bad "a file carries a comment"
else
  ok
fi

never "a workflow runs on a self-hosted runner" grep -q 'self-hosted' "$root"/.github/workflows/*.yml
never "a workflow writes a ruleset" grep -rqE '/rulesets' "$root/.github"
never "a workflow runs on pull_request_target or workflow_run" grep -rqE 'pull_request_target|workflow_run' "$root/.github"
never "a workflow holds a GitHub App key" grep -rqiE 'app_key|private.key' "$root/.github"
need "lab-deploy.yml deploys off a push to main" grep -qF "github.event_name != 'push' || github.ref != 'refs/heads/main'" "$root/.github/workflows/lab-deploy.yml"
never "lab-deploy.yml deploys a tag" grep -q 'refs/tags' "$root/.github/workflows/lab-deploy.yml"
need "the lab identity accepts more than a push to main" grep -q 'event_name: "push", ref: "refs/heads/main", ref_type: "branch"' "$root/scripts/identity.sh"
need "pr-review.yml runs off main" grep -qF "if: github.ref != 'refs/heads/main'" "$root/.github/workflows/pr-review.yml"
need "pr-review.yml is not dispatch-only" jq -e -n --rawfile w "$root/.github/workflows/pr-review.yml" '$w | test("on:\n  workflow_dispatch:") and (test("pull_request|push:|workflow_run|schedule") | not)'
need "pr-review.yml does not read the reviewer identity from the repository variable" grep -qF 'REVIEWER_IDENTITY_ID: ${{ vars.REVIEWER_IDENTITY_ID }}' "$root/.github/workflows/pr-review.yml"
never "a workflow passes a secret to the review" grep -q 'secrets\.' "$root/.github/workflows/pr-review.yml"
need "riskelle.yml is not reusable" grep -q 'workflow_call:' "$root/.github/workflows/riskelle.yml"

for t in "$root"/tests/*.test.sh "$root"/review/*.test.sh "$root"/actions/*/*.test.sh; do
  [ -e "$t" ] || continue
  if out=$("$t" 2>&1); then ok; else bad "$(basename "$t"): $out"; fi
done

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
