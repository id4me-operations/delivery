#!/usr/bin/env bash
set -euo pipefail

repo="${1:?usage: review.sh <owner/repo> <pr>}"
pr="${2:?usage: review.sh <owner/repo> <pr>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ $repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "review: bad repo '$repo'" >&2; exit 2; }
[[ $pr =~ ^[0-9]+$ ]] || { echo "review: bad PR number '$pr'" >&2; exit 2; }
: "${GH_TOKEN:?GH_TOKEN (the reviewer installation token) not set}"
bot="${REVIEW_BOT_LOGIN:-id4me-reviewer[bot]}"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

pr_json=$(gh api "repos/$repo/pulls/$pr")
state=$(jq -r .state <<<"$pr_json")
[ "$state" = open ] || { echo "review: $repo#$pr is $state, not open" >&2; exit 1; }
head=$(jq -r .head.sha <<<"$pr_json")
base=$(jq -r .base.ref <<<"$pr_json")
[[ $head =~ ^[0-9a-f]{40}$ ]] || { echo "review: no head commit" >&2; exit 1; }

mark="pr-review workflow at ${head:0:12} (run "
reviews=$(gh api --paginate "repos/$repo/pulls/$pr/reviews?per_page=100" | jq -s 'add // []')
at_head() { jq --arg c "$head" --arg b "$bot" --arg s "$1" --arg m "$mark" '[.[] | select(.user.login == $b and .commit_id == $c and .state == $s and ((.body // "") | contains($m)))] | length' <<<"$reviews"; }
moved=$(jq -r --arg c "$head" --arg b "$bot" --arg m "$mark" '[.[] | select(.user.login == $b)] | last | select(. != null and .commit_id == $c and ((.body // "") | contains($m) | not)) | .state' <<<"$reviews")
[ -z "$moved" ] || echo "review: $bot's $moved review is reported at ${head:0:12} but names an earlier head (a push moved it); reviewing the head"
at_fact_head() { jq --arg c "$head" --arg b "$bot" --arg m "$mark" '[.[] | select(.user.login == $b and .commit_id == $c and .state == "CHANGES_REQUESTED" and ((.body // "") | contains($m)) and ((.body // "") | test("(^|\n)- [a-z]+: fails: ")))] | length' <<<"$reviews"; }
if [ "$(at_head CHANGES_REQUESTED)" -gt "$(at_fact_head)" ]; then
  echo "review: $bot already requested changes on $repo#$pr at ${head:0:12}; nothing to do"
  exit 0
fi
if [ "$(at_head APPROVED)" -gt 0 ]; then
  approved=$(gh api --paginate "repos/$repo/commits/$head/statuses?per_page=100" | jq -s 'add // []' |
    jq -r --arg b "$bot" '[.[] | select(.context == "id4me-reviewer/approved")] | first | select(. != null and .state == "success" and .creator.login == $b) | "yes"')
  if [ "$approved" = yes ]; then
    echo "review: $bot already approved $repo#$pr at ${head:0:12}, with id4me-reviewer/approved there; nothing to do"
    exit 0
  fi
  echo "review: $bot's approval is reported at ${head:0:12} but id4me-reviewer/approved is not set there (a merge moved the review); reviewing the head"
fi

statuses=$(gh api --paginate "repos/$repo/commits/$head/statuses?per_page=100") ||
  { echo "review: cannot read the statuses of $repo at ${head:0:12}" >&2; exit 1; }
ours=$(jq -s 'add // [] | [.[] | select(.context == "riskelle" and .creator.login == "github-actions[bot]")]' <<<"$statuses") ||
  { echo "review: cannot read the riskelle status of $repo at ${head:0:12}" >&2; exit 1; }
risk=$(jq -r '[.[] | select(.state == "success")] | first | .description // empty' <<<"$ours")
scores=$(jq -r '[.[] | select(.state == "success") | .description] | unique | length' <<<"$ours")
newest=$(jq -r 'first | .state // empty' <<<"$ours")
if [ "$scores" -gt 1 ]; then
  score="riskelle: not trusted (${head:0:12} carries $scores different successful riskelle statuses from github-actions[bot], so one was not posted by risk.yml)"
elif [ -z "$risk" ]; then
  score="riskelle: not scored (no riskelle status from github-actions[bot] on ${head:0:12})"
elif [[ $risk =~ ^(Low|Medium|High|approved-by-rule)\ ·\ [0-9]{1,3}\ /\ 100$ ]]; then
  score="riskelle: $risk"
else
  score="riskelle: not read (the riskelle status on ${head:0:12} does not read <Level> · <total> / 100)"
fi
if [ -n "$newest" ] && [ "$newest" != success ]; then
  score="$score (the newest riskelle status on ${head:0:12} is $newest)"
fi
files=$(gh api --paginate "repos/$repo/pulls/$pr/files?per_page=100" --jq '.[].filename') ||
  { echo "review: cannot read the files $repo#$pr changes" >&2; exit 1; }
if grep -q '^\.github/' <<<"$files"; then
  score="$score (this PR changes .github/: risk.yml runs on pull_request_target from the base branch, so this PR cannot change what scores it, but read any workflow it adds or changes for a step that posts statuses)"
fi
printf '%s\n' "$score" >"$work/riskelle.txt"

facts=""
facts_ok=yes
ledger=$("$here/ledger-project.sh" "${repo%%/*}")
if [ -n "$ledger" ]; then
  fst=0
  facts=$(LEDGER_PROJECT="$ledger" "$here/facts.sh" "$repo" "$pr" "$(jq -r '.title // ""' <<<"$pr_json")") || fst=$?
  [ "$fst" -le 1 ] || { echo "review: cannot read the satelle ledger for $repo#$pr; nothing posted" >&2; exit 1; }
  [ "$fst" -eq 0 ] || facts_ok=no
  if [ -n "$risk" ] && { [ -z "$newest" ] || [ "$newest" = success ]; } && [[ $score =~ ^riskelle:\ (Low|Medium|High|approved-by-rule)\  ]]; then
    facts=$(printf '%s\n- riskelle: holds: riskelle scored %s' "$facts" "${head:0:12}")
  else
    facts=$(printf '%s\n- riskelle: fails: %s; the newest riskelle status from github-actions[bot] on %s must be a success with a score' "$facts" "$score" "${head:0:12}")
    facts_ok=no
  fi
fi
jq -r --arg b "$bot" '[.[] | select(.user.login == $b) | (.body // "") | split("\n")[] | select(test("(?<!RESOLVED: )FOLLOW-UP:"))] | unique | if length == 0 then "(none)" else .[] end' \
  <<<"$reviews" >"$work/earlier.md"

jq '{repo: .base.repo.full_name, number, title, body, author: .user.login, base: .base.ref, head: .head.sha}' \
  <<<"$pr_json" >"$work/pr.json"
gh api -H "Accept: application/vnd.github.diff" "repos/$repo/pulls/$pr" >"$work/pr.diff"
cp "$here/criteria.md" "$work/criteria.md"
if gh api -H "Accept: application/vnd.github.raw" "repos/$repo/contents/REVIEW.md?ref=$base" >"$work/REVIEW.md" 2>/dev/null; then
  :
else
  echo "(The repository has no REVIEW.md on $base.)" >"$work/REVIEW.md"
fi

why() {
  echo "review: $1 (exit $2)" >&2
  jq -r '"review: reviewer subtype=\(.subtype // "-") is_error=\(.is_error // "-")\nreview: reviewer said: \((.result // "") | tostring | .[0:500])"' \
    <<<"${raw:-{\}}" >&2 2>/dev/null || printf 'review: reviewer output (not JSON): %s\n' "${raw:0:500}" >&2
}
st=0
schema='{"type":"object","properties":{"decision":{"type":"string","enum":["accept","reject"]},"notes":{"type":"string"}},"required":["decision","notes"],"additionalProperties":false}'
raw=$(cd "$work" && env -u GH_TOKEN -u GITHUB_TOKEN -u ACTIONS_ID_TOKEN_REQUEST_TOKEN -u ACTIONS_ID_TOKEN_REQUEST_URL -u ACTIONS_RUNTIME_TOKEN -u SATELLE_TOKEN "${REVIEW_LLM:-claude}" -p "$(cat "$here/prompt.md")" \
  --output-format json --allowedTools "Read,Grep,Glob" --model "${REVIEW_MODEL:-claude-opus-5-5}" \
  --json-schema "$schema" </dev/null 2>"$work/reviewer.err") || st=$?
if [ "$st" -ne 0 ]; then
  why "the reviewer did not finish" "$st"
  [ -s "$work/reviewer.err" ] && sed 's/^/review: reviewer stderr: /' "$work/reviewer.err" | head -20 >&2
  exit 1
fi
decision=$(jq -r 'if (.is_error // false) then empty else (.structured_output.decision // empty) end' <<<"$raw" 2>/dev/null || true)
notes=$(jq -r '.structured_output.notes // ""' <<<"$raw" 2>/dev/null || true)
case "$decision" in
  accept) event=APPROVE ;;
  reject) event=REQUEST_CHANGES ;;
  *) why "no readable verdict from the reviewer" 0; exit 1 ;;
esac
open=$({ grep -o 'FOLLOW-UP:' <<<"${notes//RESOLVED: FOLLOW-UP:/RESOLVED:}" || true; } | wc -l)
held=""
if [ "$facts_ok" != yes ]; then
  held="the process facts do not all hold"
fi
if [ "$open" -gt 0 ]; then
  held="${held:+$held, and }$open FOLLOW-UP(s) are open: complete them in this pull request"
fi
if [ -n "$held" ]; then
  event=REQUEST_CHANGES
fi

now_head=$(gh api "repos/$repo/pulls/$pr" -q .head.sha)
[ "$now_head" = "$head" ] || { echo "review: head moved from ${head:0:12} to ${now_head:0:12} during the review; not posting" >&2; exit 1; }

verdict=""
[ -z "$held" ] || verdict="Changes requested: $held."
facts_block=""
[ -z "$facts" ] || facts_block=$(printf 'Process facts:\n%s' "$facts")
body=$(printf '%s\n\n%s\n\n%s\n\n%s\n\n%s\n' "$score" "$facts_block" "$verdict" "${notes:-No notes.}" \
  "Independent review by the id4me-operations/id4me-delivery pr-review workflow at ${head:0:12} (run ${GITHUB_RUN_ID:-local})." | cat -s)
jq -n --arg c "$head" --arg e "$event" --arg b "$body" '{commit_id: $c, event: $e, body: $b}' |
  gh api -X POST "repos/$repo/pulls/$pr/reviews" --input - -q '"posted \(.state) review \(.id) by \(.user.login) at \(.commit_id[0:12])"'
[ "$event" = APPROVE ] || exit 3

jq -n --arg u "${GITHUB_SERVER_URL:-https://github.com}/$repo/pull/$pr" \
  '{state: "success", context: "id4me-reviewer/approved", description: "Approved by id4me-reviewer[bot]", target_url: $u}' |
  gh api -X POST "repos/$repo/statuses/$head" --input - -q '"set status \(.context)=\(.state) at \(.url | split("/") | last | .[0:12])"' ||
  { echo "review: approved, but could not set the id4me-reviewer/approved status on ${head:0:12}" >&2; exit 4; }
