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
if grep -rnE '^[[:space:]]*#[^!]' "$root/scripts" "$root/tests" "$root/.github"; then
  bad "a file carries a comment"
else
  ok
fi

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
