#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail=0
pass=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $*"; }
need() { local msg=$1; shift; if "$@" >/dev/null 2>&1; then ok; else bad "$msg"; fi; }
never() { local msg=$1; shift; if "$@" >/dev/null 2>&1; then bad "$msg"; else ok; fi; }

for f in "$root"/scripts/*.sh "$root"/tests/*.sh "$root"/tests/fake-* "$root"/review/*.sh "$root"/actions/*/*.sh; do
  need "$f is not valid bash" bash -n "$f"
  need "$f is not executable" [ -x "$f" ]
done
if command -v shellcheck >/dev/null; then
  need "shellcheck" shellcheck -x -e SC1091,SC2016 "$root"/scripts/*.sh "$root"/tests/*.sh "$root"/review/review.sh "$root"/review/run.sh "$root"/review/app-token.sh "$root"/review/facts.sh "$root"/review/ledger-project.sh "$root"/actions/*/rerun-lost.sh
  need "shellcheck of the moved tests" shellcheck -x -e SC1091,SC2016,SC2015 "$root"/review/*.test.sh "$root"/actions/*/*.test.sh
fi
if grep -rnIE --exclude-dir=__pycache__ '^[[:space:]]*#[^!]|[[:space:]]#[[:space:]]' "$root/scripts" "$root/tests" "$root/.github" "$root/rulesets" "$root/review"/*.sh "$root/actions" "$root/agent"; then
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
need "main's required statuses are not all pinned to an app" jq -e '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | .integration_id | numbers] | length == 3' "$main"
for c in check riskelle id4me-reviewer/approved; do
  need "main does not require $c" jq -e --arg c "$c" '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] | index($c)' "$main"
done
need "id4me-reviewer/approved is not pinned to the id4me-reviewer app" jq -e '.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | select(.context == "id4me-reviewer/approved") | .integration_id == 5485746' "$main"
need "riskelle is not pinned to GitHub Actions" jq -e '.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | select(.context == "riskelle") | .integration_id == 15368' "$main"
need "main does not cover the default branch" jq -e '.conditions.ref_name.include == ["~DEFAULT_BRANCH"]' "$main"
need "main allows a merge method other than merge or squash" jq -e '.rules[] | select(.type == "pull_request") | .parameters.allowed_merge_methods == ["merge","squash"]' "$main"

public_patterns=(
  -e '[A-Za-z0-9._%+-]+[@][A-Za-z0-9-]+([.][A-Za-z0-9-]+)*[.][A-Za-z]{2,}'
  -e '\b(sto|tas|req|exe)[_][0-9a-f]{8}\b'
  -e '\bI[D]-[0-9]+\b'
  -e 'azurecr[.]io|dev[.]azure[.]com|visualstudio[.]com|atlassian[.]net|[.]internal\b|[.]ts[.]net\b'
  -e 'nuc-agen[t]|agent-bo[x]|omarch[y]'
  -e '\b20[0-9]{2}-[01][0-9]-[0-3][0-9]\b'
  -e '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
)
public_refs() {
  grep -rnIE --exclude-dir=.git --exclude-dir=__pycache__ "${public_patterns[@]}" "$1" |
    sed -E -e 's/sto[_](0123abcd|4567cdef)|\bI[D]-1\b|Mcp-Protocol-Version: [0-9-]+|X-GitHub-Api-Version": "[0-9-]+"//g' \
      -e '/[.]github\/workflows\/lab-deploy[.]yml:[0-9]+: +(IDENTITY|PROJECT): /s/[0-9a-f-]{36}//' |
    grep -E "${public_patterns[@]}"
}
if refs=$(public_refs "$root"); then
  bad "a file carries what a public repo must not (an email, a satelle or Jira id, an internal host, a machine name, a date or an id a variable can carry): $refs"
else
  ok
fi
probe=$(mktemp -d)
for s in "someone""@example.org" "sto""_89abcdef" "I""D-42" "x.azurecr""."io "agent-""box" "2026""-01-31" "0123abcd""-0123-4567-89ab-0123456789ab"; do
  printf 'see %s\n' "$s" >"$probe/f"
  need "the public check misses $s" public_refs "$probe"
done
rm -rf "$probe"

never "a workflow runs on a self-hosted runner" grep -q 'self-hosted' "$root"/.github/workflows/*.yml
never "a workflow applies a ruleset" grep -rq 'rulesets.sh apply' "$root/.github"
never "a workflow runs on pull_request_target or workflow_run, which GitHub restricts on this public repo" grep -rqE 'pull_request_target|workflow_run' "$root/.github"
never "a workflow other than risk.yml calls riskelle.yml" bash -c 'grep -rlF "workflows/riskelle.yml@" "$1" | grep -vqxF "$1/workflows/risk.yml"' _ "$root/.github"
never "a workflow holds a GitHub App key" grep -rqiE 'app_key|private.key' "$root/.github"
need "lab-deploy.yml deploys off a push to main" grep -qF "github.event_name != 'push' || github.ref != 'refs/heads/main'" "$root/.github/workflows/lab-deploy.yml"
never "lab-deploy.yml names a registry instead of the one lab auth docker names" grep -qE 'registry:|REGISTRY' "$root/.github/workflows/lab-deploy.yml"
need "pr-review.yml does not read the reviewer project from the repository variable" grep -qF 'REVIEWER_PROJECT_ID: ${{ vars.REVIEWER_PROJECT_ID }}' "$root/.github/workflows/pr-review.yml"
never "lab-deploy.yml deploys a tag" grep -q 'refs/tags' "$root/.github/workflows/lab-deploy.yml"
need "the lab identity accepts more than a push to main" grep -q 'event_name: "push", ref: "refs/heads/main", ref_type: "branch"' "$root/scripts/identity.sh"
need "pr-review.yml runs off main" grep -qF "if: github.ref != 'refs/heads/main'" "$root/.github/workflows/pr-review.yml"
need "pr-review.yml is not dispatch-only" jq -e -n --rawfile w "$root/.github/workflows/pr-review.yml" '$w | test("on:\n  workflow_dispatch:") and (test("pull_request|push:|workflow_run|schedule") | not)'
need "pr-review.yml does not read the reviewer identity from the repository variable" grep -qF 'REVIEWER_IDENTITY_ID: ${{ vars.REVIEWER_IDENTITY_ID }}' "$root/.github/workflows/pr-review.yml"
need "the review reads the ledger of id4me-operations from its satelle.dev project" grep -qxF '  id4me-operations) echo prj_3deca42db1c5354d ;;' "$root/review/ledger-project.sh"
never "a workflow passes a secret to the review" grep -q 'secrets\.' "$root/.github/workflows/pr-review.yml"
need "riskelle.yml is not reusable" grep -q 'workflow_call:' "$root/.github/workflows/riskelle.yml"
need "riskelle.yml does not score with the riskelle action whose status goes to the PR's head" grep -qxF '      - uses: bobmcallan/riskelle@86c2ade0104232b167a8c6d87894a72a55199133' "$root/.github/workflows/riskelle.yml"
need "riskelle.yml does not run on a GitHub-hosted runner" grep -qxF '    runs-on: ubuntu-latest' "$root/.github/workflows/riskelle.yml"
need "risk.yml does not run riskelle on a pull request's open, push and reopen" grep -qF 'types: [opened, synchronize, reopened]' "$root/.github/workflows/risk.yml"
need "risk.yml does not run on pull_request" grep -qxF '  pull_request:' "$root/.github/workflows/risk.yml"
need "callers/risk.yml does not run on pull_request_target, from the base branch's copy" grep -qxF '  pull_request_target:' "$root/callers/risk.yml"
never "callers/risk.yml runs on pull_request, where a PR's own copy would score it" grep -qE '^  pull_request:' "$root/callers/risk.yml"
need "callers/risk.yml differs from risk.yml by more than its trigger" bash -c 'sed "s/^  pull_request_target:$/  pull_request:/" "$1/callers/risk.yml" | cmp -s - "$1/.github/workflows/risk.yml"' _ "$root"
need "risk.yml does not call riskelle.yml at a pinned commit" grep -qxE '    uses: id4me-operations/id4me-delivery/\.github/workflows/riskelle\.yml@[0-9a-f]{40}' "$root/.github/workflows/risk.yml"
never "riskelle.yml checks out a ref of its own, which could put the PR's head in the working tree" grep -qE '^ +ref:' "$root/.github/workflows/riskelle.yml"
never "riskelle.yml is given a secret" grep -q 'secrets' "$root/.github/workflows/risk.yml" "$root/.github/workflows/riskelle.yml"
need "risk.yml has no top-level least-privilege permissions" grep -qxF 'permissions: {}' "$root/.github/workflows/risk.yml"
need "callers/risk.yml has no top-level least-privilege permissions" grep -qxF 'permissions: {}' "$root/callers/risk.yml"
need "risk.yml does not call riskelle.yml at the audited commit" grep -qxF '    uses: id4me-operations/id4me-delivery/.github/workflows/riskelle.yml@6abc590574cf7985634d8f29b2085ec09f7d18b4' "$root/.github/workflows/risk.yml"
need "callers/risk.yml does not call riskelle.yml at the audited commit" grep -qxF '    uses: id4me-operations/id4me-delivery/.github/workflows/riskelle.yml@6abc590574cf7985634d8f29b2085ec09f7d18b4' "$root/callers/risk.yml"
need "riskelle.yml has no top-level least-privilege permissions" grep -qxF 'permissions: {}' "$root/.github/workflows/riskelle.yml"
need "risk.yml cannot post the riskelle status" grep -qxF '      statuses: write' "$root/.github/workflows/risk.yml"

never "a compiled Python file is tracked" git -C "$root" ls-files --error-unmatch '*.pyc'
if out=$(PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s "$root/agent" 2>&1); then ok; else bad "agent tests: $out"; fi

for t in "$root"/tests/*.test.sh "$root"/review/*.test.sh "$root"/actions/*/*.test.sh; do
  if out=$("$t" 2>&1); then ok; else bad "$(basename "$t"): $out"; fi
done

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
