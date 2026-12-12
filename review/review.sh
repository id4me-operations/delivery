#!/usr/bin/env bash
set -euo pipefail

repo="${1:?usage: review.sh <owner/repo> <pr>}"
pr="${2:?usage: review.sh <owner/repo> <pr>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ $repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "review: bad repo '$repo'" >&2; exit 2; }
[[ $pr =~ ^[0-9]+$ ]] || { echo "review: bad PR number '$pr'" >&2; exit 2; }
: "${GH_TOKEN:?GH_TOKEN (the reviewer installation token) not set}"
bot="${REVIEW_BOT_LOGIN:-id4me-reviewer[bot]}"
ledger_token="${SATELLE_TOKEN:-}"
unset SATELLE_TOKEN

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

pr_json=$(gh api "repos/$repo/pulls/$pr")
state=$(jq -r .state <<<"$pr_json")
[ "$state" = open ] || { echo "review: $repo#$pr is $state, not open" >&2; exit 1; }
head=$(jq -r .head.sha <<<"$pr_json")
base=$(jq -r .base.ref <<<"$pr_json")
[[ $head =~ ^[0-9a-f]{40}$ ]] || { echo "review: no head commit" >&2; exit 1; }
author=$(jq -r '.user.login // ""' <<<"$pr_json")
owner="${OWNER_APPROVER:-bobmcallan}"
gated=no
for org in ${LEVEL_GATED_ORGS-id4me-services}; do
  [ "$org" != "${repo%%/*}" ] || gated=yes
done
status_only=no

mark="pr-review workflow at ${head:0:12} (run "
reviews=$(gh api --paginate "repos/$repo/pulls/$pr/reviews?per_page=100" | jq -s 'add // []')
at_head() { jq --arg c "$head" --arg b "$bot" --arg s "$1" --arg m "$mark" '[.[] | select(.user.login == $b and .commit_id == $c and .state == $s and ((.body // "") | contains($m)))] | length' <<<"$reviews"; }
moved=$(jq -r --arg c "$head" --arg b "$bot" --arg m "$mark" '[.[] | select(.user.login == $b)] | last | select(. != null and .commit_id == $c and ((.body // "") | contains($m) | not)) | .state' <<<"$reviews")
[ -z "$moved" ] || echo "review: $bot's $moved review is reported at ${head:0:12} but names an earlier head (a push moved it); reviewing the head"
at_fact_head() { jq --arg c "$head" --arg b "$bot" --arg m "$mark" '[.[] | select(.user.login == $b and .commit_id == $c and .state == "CHANGES_REQUESTED" and ((.body // "") | contains($m)) and ((.body // "") | test("(^|\n)Changes requested: the process facts do not all hold\\.(\n|$)")))] | length' <<<"$reviews"; }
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
  if [ "$gated" = yes ]; then
    status_only=yes
  else
    echo "review: $bot's approval is reported at ${head:0:12} but id4me-reviewer/approved is not set there (a merge moved the review); reviewing the head"
  fi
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
  if [ "$repo" = "${RISK_ON_PULL_REQUEST:-id4me-operations/id4me-delivery}" ]; then
    score="$score (this PR changes .github/, and $repo, being public, runs risk.yml on pull_request, so the PR's own workflows posted this status: read it against the diff)"
  else
    score="$score (this PR changes .github/: risk.yml runs on pull_request_target from the base branch, so this PR cannot change what scores it, but read any workflow it adds or changes for a step that posts statuses)"
  fi
fi
printf '%s\n' "$score" >"$work/riskelle.txt"

set_approved() {
  jq -n --arg u "${GITHUB_SERVER_URL:-https://github.com}/$repo/pull/$pr" \
    '{state: "success", context: "id4me-reviewer/approved", description: "Approved by id4me-reviewer[bot]", target_url: $u}' |
    gh api -X POST "repos/$repo/statuses/$head" --input - -q '"set status \(.context)=\(.state) at \(.url | split("/") | last | .[0:12])"' ||
    { echo "review: approved, but could not set the id4me-reviewer/approved status on ${head:0:12}" >&2; exit 4; }
}
level=High
if [ "$scores" -le 1 ] && [ "$newest" = success ] && [[ $risk =~ ^(Low|Medium|High|approved-by-rule)\ ·\ [0-9]{1,3}\ /\ 100$ ]]; then
  level=${BASH_REMATCH[1]}
fi
owner_verdict=$(jq -r --arg o "$owner" --arg c "$head" '[.[] | select(.user.login == $o and (.state == "APPROVED" or .state == "CHANGES_REQUESTED"))] | last | select(. != null and .commit_id == $c) | .state' <<<"$reviews")
gate_line=""
if [ "$gated" = yes ]; then
  passes=no
  case "$level" in
    Low|approved-by-rule) [ "$owner_verdict" = CHANGES_REQUESTED ] || passes=yes ;;
  esac
  if [ "$owner_verdict" = APPROVED ] && [ "$author" != "$owner" ]; then
    passes=yes
  fi
  if [ "$passes" = no ]; then
    if [ "$author" = "$owner" ]; then
      gate_line="riskelle $level: id4me-reviewer/approved is not set at ${head:0:12}: $owner opened this pull request, and an approval by its own author does not count"
    else
      gate_line="riskelle $level: id4me-reviewer/approved waits on $owner's approval of ${head:0:12}"
    fi
  fi
fi
if [ "$status_only" = yes ]; then
  if [ -n "$gate_line" ]; then
    echo "review: $bot approved $repo#$pr at ${head:0:12}; $gate_line; nothing to do"
    exit 0
  fi
  echo "review: $bot approved $repo#$pr at ${head:0:12} and the level's approvals are in; setting id4me-reviewer/approved without a second review"
  set_approved
  exit 0
fi

wf_events() {
  python3 -c '
import sys, yaml
doc = yaml.safe_load(sys.stdin.read())
on = doc.get("on", doc.get(True)) if isinstance(doc, dict) else None
for event in ([on] if isinstance(on, str) else on or []):
    print(event)
' <<<"$1" 2>/dev/null
}

grants_safe() {
  python3 -c '
import sys, yaml
doc = yaml.safe_load(sys.stdin.read())
def writes(p):
    return p in ("write-all", "write") or (isinstance(p, dict) and any(p.get(k) == "write" for k in ("statuses", "actions")))
jobs = doc.get("jobs") if isinstance(doc, dict) else None
ok = isinstance(doc, dict) and "permissions" in doc and not writes(doc["permissions"])
ok = ok and not (isinstance(jobs, dict) and any(isinstance(j, dict) and writes(j.get("permissions")) for j in jobs.values()))
sys.exit(0 if ok else 1)
' <<<"$1" 2>/dev/null
}

facts=""
facts_ok=yes
ledger=$("$here/ledger-project.sh" "${repo%%/*}")
if [ -n "$ledger" ]; then
  fst=0
  facts=$(SATELLE_TOKEN="$ledger_token" LEDGER_PROJECT="$ledger" "$here/facts.sh" "$repo" "$pr" "$(jq -r '.title // ""' <<<"$pr_json")") || fst=$?
  unset ledger_token
  [ "$fst" -le 1 ] || { echo "review: cannot read the satelle ledger for $repo#$pr; nothing posted" >&2; exit 1; }
  [ "$fst" -eq 0 ] || facts_ok=no
  python3 -c 'import yaml' 2>/dev/null ||
    { echo "review: the review job's python3 has no PyYAML, so the workflows' permissions cannot be read for the riskelle fact; nothing posted" >&2; exit 1; }
  unsafe=""
  listing=$(gh api "repos/$repo/contents/.github/workflows?ref=$head" --jq '.[].path') || { listing=""; unsafe=" .github/workflows (unreadable at ${head:0:12})"; }
  declare -A wtext=()
  callers=""
  for wf in $(grep -E '^\.github/workflows/[^/]+\.ya?ml$' <<<"$listing" || true); do
    wtext[$wf]=$(gh api -H "Accept: application/vnd.github.raw" "repos/$repo/contents/$wf?ref=$head") || { unsafe="$unsafe $wf (unreadable at ${head:0:12})"; continue; }
    callers+=$(grep -oE 'uses:[[:space:]]*\./\.github/workflows/[^[:space:]@]+' <<<"${wtext[$wf]}" | sed -E 's#^uses:[[:space:]]*\./##' || true)$'\n'
  done
  for wf in "${!wtext[@]}"; do
    text=${wtext[$wf]}
    if [ "$wf" = .github/workflows/risk.yml ] && [ "$repo" = "${RISK_ON_PULL_REQUEST:-id4me-operations/id4me-delivery}" ] && ! grep -qxF "$wf" <<<"$files"; then continue; fi
    events=$(wf_events "$text" || true)
    if [ -n "$events" ] && ! grep -qvxE 'pull_request_target|workflow_call' <<<"$events"; then
      if ! grep -qx workflow_call <<<"$events" || ! grep -qxF "$wf" <<<"$callers"; then continue; fi
    fi
    if ! grants_safe "$text"; then
      unsafe="$unsafe $wf"
    fi
  done
  if [ -n "$unsafe" ]; then
    facts=$(printf '%s\n- riskelle: fails: at this head%s run from the PR'"'"'s branch with a token that may write statuses or cancel runs (statuses or actions write, write-all, or no top-level permissions block), so it could replace riskelle'"'"'s status on %s; run it only on pull_request_target or workflow_call, or give it permissions that cannot write statuses or actions' "$facts" "$unsafe" "${head:0:12}")
    facts_ok=no
  elif [ -n "$risk" ] && [ "$newest" = success ] && [[ $score =~ ^riskelle:\ (Low|Medium|High|approved-by-rule)\  ]]; then
    facts=$(printf '%s\n- riskelle: holds: riskelle scored %s' "$facts" "${head:0:12}")
  else
    facts=$(printf '%s\n- riskelle: fails: %s; the newest riskelle status from github-actions[bot] on %s must be a success with a score' "$facts" "$score" "${head:0:12}")
    facts_ok=no
  fi
fi
printf '%s' "$reviews" >"$work/reviews.json"
gh api --paginate "repos/$repo/issues/$pr/comments?per_page=100" | jq -s 'add // []' >"$work/comments.json"
gh api --paginate "repos/$repo/pulls/$pr/comments?per_page=100" | jq -s 'add // []' >"$work/inline.json"
jq -nr --slurpfile r "$work/reviews.json" --slurpfile c "$work/comments.json" --slurpfile i "$work/inline.json" --arg a "$author" --arg b "$bot" '
  def counts: .user.login == $a or .user.login == $b or ((.author_association // "") | IN("OWNER", "MEMBER", "COLLABORATOR"));
  def who: .user.login + (if .user.login == $a and .user.login != $b and ((.author_association // "") | IN("OWNER", "MEMBER", "COLLABORATOR") | not) then " (the PR'"'"'s author: context, not an answer)" else "" end);
  [($r[0][] | select((.body // "") != "" and counts) | {at: (.submitted_at // ""), who: who, what: ("review, " + (.state // "") + " at " + ((.commit_id // "")[0:12]))}  + {body}),
   ($c[0][] | select(counts) | {at: (.created_at // ""), who: who, what: "comment", body}),
   ($i[0][] | select(counts) | {at: (.created_at // ""), who: who, what: ("comment on " + (.path // "") + ":" + ((.line // .original_line // 0) | tostring)), body})]
  | sort_by(.at) | if length == 0 then "(none)" else .[] | "### \(.what), by \(.who) \(.at)\n\n\(.body // "")\n" end' |
  awk -v max=100000 '{ all = all $0 "\n" } END { n = length(all); if (n <= max) { printf "%s", all } else { printf "%s\n(%d characters of the conversation are cut here)\n\n%s", substr(all, 1, max / 2), n - max, substr(all, n - max / 2 + 1) } }' >"$work/earlier.md"
rm -f "$work/reviews.json" "$work/comments.json" "$work/inline.json"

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
schema='{"type":"object","properties":{"decision":{"type":"string","enum":["accept","reject"]},"notes":{"type":"string"},"blocking":{"type":"array","items":{"type":"string"}},"considerations":{"type":"array","items":{"type":"string"}}},"required":["decision","notes","blocking","considerations"],"additionalProperties":false}'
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
notes=${notes//FOLLOW-UP/follow-up}
notes=${notes//Changes requested:/changes requested:}
blocking=$(jq -r '.structured_output.blocking // [] | .[] | gsub("[\r\n]+"; " ") | sub("^[[:space:]]*FOLLOW-UP:[[:space:]]*"; "") | gsub("Changes requested:"; "changes requested:") | "FOLLOW-UP: " + .' <<<"$raw" 2>/dev/null || true)
considerations=$(jq -r '.structured_output.considerations // [] | .[] | gsub("[\r\n]+"; " ") | gsub("FOLLOW-UP"; "follow-up") | gsub("Changes requested:"; "changes requested:") | "- " + .' <<<"$raw" 2>/dev/null || true)
case "$decision" in
  accept) event=APPROVE ;;
  reject) event=REQUEST_CHANGES ;;
  *) why "no readable verdict from the reviewer" 0; exit 1 ;;
esac
open=$({ grep -c '^FOLLOW-UP: ' <<<"$blocking" || true; })
held=""
if [ "$decision" = reject ]; then
  held="the code review finds a breach or a defect that must not ship"
fi
if [ "$facts_ok" != yes ]; then
  held="${held:+$held, and }the process facts do not all hold"
fi
if [ "$open" -gt 0 ]; then
  held="${held:+$held, and }$open blocking item(s) are open: complete them in this pull request"
fi
if [ -n "$held" ]; then
  event=REQUEST_CHANGES
fi

now_head=$(gh api "repos/$repo/pulls/$pr" -q .head.sha)
[ "$now_head" = "$head" ] || { echo "review: head moved from ${head:0:12} to ${now_head:0:12} during the review; not posting" >&2; exit 1; }

verdict=""
[ -z "$held" ] || verdict="Changes requested: $held."
[ -n "$held" ] || verdict="$gate_line"
facts_block=""
[ -z "$facts" ] || facts_block=$(printf 'Process facts:\n%s' "$facts")
blocking_block=""
[ -z "$blocking" ] || blocking_block=$(printf 'Blocking, to complete in this pull request:\n%s' "$blocking")
considerations_block=""
[ -z "$considerations" ] || considerations_block=$(printf 'Considerations, not blocking:\n%s' "$considerations")
body=$(printf '%s\n\n%s\n\n%s\n\n%s\n\n%s\n\n%s\n\n%s\n' "$score" "$facts_block" "$verdict" "${notes:-No notes.}" "$blocking_block" "$considerations_block" \
  "Independent review by the id4me-operations/id4me-delivery pr-review workflow at ${head:0:12} (run ${GITHUB_RUN_ID:-local})." | cat -s)
jq -n --arg c "$head" --arg e "$event" --arg b "$body" '{commit_id: $c, event: $e, body: $b}' |
  gh api -X POST "repos/$repo/pulls/$pr/reviews" --input - -q '"posted \(.state) review \(.id) by \(.user.login) at \(.commit_id[0:12])"'
[ "$event" = APPROVE ] || exit 3
if [ -n "$gate_line" ]; then
  echo "review: $gate_line"
  exit 0
fi
set_approved
