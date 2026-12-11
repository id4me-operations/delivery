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
if grep -rnIE --exclude-dir=__pycache__ '^[[:space:]]*#[^!]|[[:space:]]#[[:space:]]' "$root/scripts" "$root/tests" "$root/.github" "$root/review"/*.sh "$root/actions" "$root/agent"; then
  bad "a file carries a comment"
else
  ok
fi

public_refs() {
  local found=1
  grep -rnIE --exclude-dir=.git --exclude-dir=__pycache__ \
    -e '[A-Za-z0-9._%+-]+[@][A-Za-z0-9-]+([.][A-Za-z0-9-]+)*[.][A-Za-z]{2,}' \
    -e '\b(sto|tas|req|exe)[_][0-9a-f]{8}\b' \
    -e '\bI[D]-[0-9]+\b' \
    -e 'azurecr[.]io|dev[.]azure[.]com|visualstudio[.]com|atlassian[.]net|[.]internal\b|[.]ts[.]net\b' \
    -e 'nuc-agen[t]|agent-bo[x]|omarch[y]' \
    "$1" && found=0
  grep -rnIE --exclude-dir=.git '\b20[0-9]{2}-[01][0-9]-[0-3][0-9]\b' "$1" | grep -v 'X-GitHub-Api-Version' && found=0
  grep -rnIE --exclude-dir=.git --exclude=lab-deploy.yml '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' "$1" && found=0
  return "$found"
}
if refs=$(public_refs "$root"); then
  bad "a file carries what a public repo must not (an email, a satelle or Jira id, an internal host, a machine name, a date or an id a variable can carry): $refs"
else
  ok
fi
probe=$(mktemp -d)
for s in "someone""@example.org" "sto""_0123abcd" "I""D-42" "x.azurecr""."io "agent-""box" "2026""-01-31" "0123abcd""-0123-4567-89ab-0123456789ab"; do
  printf 'see %s\n' "$s" >"$probe/f"
  need "the public check misses $s" public_refs "$probe"
done
printf '"X-GitHub-Api-Version": "%s"\n' "2022""-11-28" >"$probe/f"
never "the public check refuses the GitHub API version a request pins" public_refs "$probe"
never "a compiled Python file is tracked" git -C "$root" ls-files --error-unmatch '*.pyc'
rm -rf "$probe"

never "a workflow runs on a self-hosted runner" grep -q 'self-hosted' "$root"/.github/workflows/*.yml
never "a workflow writes a ruleset" grep -rqE '/rulesets' "$root/.github"
never "a workflow runs on pull_request_target or workflow_run" grep -rqE 'pull_request_target|workflow_run' "$root/.github"
never "a workflow holds a GitHub App key" grep -rqiE 'app_key|private.key' "$root/.github"
need "lab-deploy.yml deploys off a push to main" grep -qF "github.event_name != 'push' || github.ref != 'refs/heads/main'" "$root/.github/workflows/lab-deploy.yml"
never "lab-deploy.yml names a registry instead of the one lab auth docker names" grep -qE 'registry:|REGISTRY' "$root/.github/workflows/lab-deploy.yml"
need "pr-review.yml does not read the reviewer project from the repository variable" grep -qF 'REVIEWER_PROJECT_ID: ${{ vars.REVIEWER_PROJECT_ID }}' "$root/.github/workflows/pr-review.yml"
never "lab-deploy.yml deploys a tag" grep -q 'refs/tags' "$root/.github/workflows/lab-deploy.yml"
need "the lab identity accepts more than a push to main" grep -q 'event_name: "push", ref: "refs/heads/main", ref_type: "branch"' "$root/scripts/identity.sh"
need "pr-review.yml runs off main" grep -qF "if: github.ref != 'refs/heads/main'" "$root/.github/workflows/pr-review.yml"
need "pr-review.yml is not dispatch-only" jq -e -n --rawfile w "$root/.github/workflows/pr-review.yml" '$w | test("on:\n  workflow_dispatch:") and (test("pull_request|push:|workflow_run|schedule") | not)'
need "pr-review.yml does not read the reviewer identity from the repository variable" grep -qF 'REVIEWER_IDENTITY_ID: ${{ vars.REVIEWER_IDENTITY_ID }}' "$root/.github/workflows/pr-review.yml"
never "a workflow passes a secret to the review" grep -q 'secrets\.' "$root/.github/workflows/pr-review.yml"
need "riskelle.yml is not reusable" grep -q 'workflow_call:' "$root/.github/workflows/riskelle.yml"

if out=$(PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s "$root/agent" 2>&1); then ok; else bad "agent tests: $out"; fi

for t in "$root"/tests/*.test.sh "$root"/review/*.test.sh "$root"/actions/*/*.test.sh; do
  [ -e "$t" ] || continue
  if out=$("$t" 2>&1); then ok; else bad "$(basename "$t"): $out"; fi
done

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
