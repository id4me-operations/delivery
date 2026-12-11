#!/usr/bin/env bash
set -euo pipefail

repo="${1:?usage: rerun-lost.sh <owner/repo> <run id> <event> <attempt> <jobs>}"
run="${2:?run id}"
event="${3:?event}"
attempt="${4:?attempt}"
allow="${5:?job names}"
LOST='The self-hosted runner(: [^ ]+)? lost communication with the server'

if [ "$event" != pull_request ]; then echo "rerun-lost: run $run is a $event run; only pull_request runs are re-run"; exit 0; fi
if [ "$attempt" != 1 ]; then echo "rerun-lost: run $run is on attempt $attempt; a job is re-run at most once"; exit 0; fi

allowed() {
  local IFS=,
  for j in $allow; do [ "$(echo "$j" | xargs)" = "$1" ] && return 0; done
  return 1
}

gh api "repos/$repo/actions/runs/$run/attempts/1/jobs?per_page=100" \
  --jq '.jobs[] | select(.conclusion == "failure") | "\(.id)\t\(.name)"' |
  while IFS=$'\t' read -r id name; do
    if ! allowed "$name"; then echo "rerun-lost: '$name' failed but is not on the list; left alone"; continue; fi
    if grep -qE "$LOST" <<<"$(gh api "repos/$repo/check-runs/$id/annotations?per_page=100" --jq '.[].message')"; then
      if gh api -X POST "repos/$repo/actions/jobs/$id/rerun" >/dev/null 2>&1; then
        echo "rerun-lost: '$name' (job $id) lost its runner; re-run requested"
      else
        echo "rerun-lost: '$name' (job $id) lost its runner, but GitHub refused the re-run; re-run it by hand"
      fi
    else
      echo "rerun-lost: '$name' (job $id) failed on its own; not re-run"
    fi
  done
