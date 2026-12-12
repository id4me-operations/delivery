#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail=0
pass() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
export T PATH="$T/bin:$PATH" SATELLE_TOKEN=sat-token-1 LEDGER_PROJECT=prj_test SATELLE_URL=https://sat.test
cat >"$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$T/argv"
body= url=
while [ $# -gt 0 ]; do
  case "$1" in
    -K) cat "$2" >>"$T/headers"; shift 2 ;;
    -H) shift 2 ;;
    -d) body=$2; shift 2 ;;
    -*) shift ;;
    *) url=$1; shift ;;
  esac
done
printf '%s\n' "$body" >"$T/body"
printf '%s\n' "$url" >"$T/url"
[ -e "$T/down" ] && exit 22
if [ -e "$T/refuse" ]; then
  jq -nc --arg t "$(cat "$T/refuse")" '{jsonrpc: "2.0", id: 1, result: {isError: true, content: [{type: "text", text: $t}]}}'
  exit 0
fi
jq -nc --rawfile t "$T/item.json" '{jsonrpc: "2.0", id: 1, result: {content: [{type: "text", text: $t}]}}'
EOF
chmod +x "$T/bin/curl"

ev() { jq -nc --arg k "$1" --argjson p "$2" '{kind: $k, payload: $p}'; }
gate() { ev gate.start "{\"attempt\":\"$1\",\"gate\":\"$2\",\"transition\":\"$3\"}"; ev gate.run "{\"attempt\":\"$1\",\"gate\":\"$2\",\"transition\":\"$3\",\"result\":\"$4\"}"; }
move() { ev item.transitioned "{\"from\":\"$1\",\"to\":\"$2\"}"; }
good_events() {
  ev item.created '{"status":"backlog","kind":"story"}'
  gate a1 assessment 'backlog->in_progress' reject
  gate a2 assessment 'backlog->in_progress' accept
  gate a2 story-shape 'backlog->in_progress' accept
  move backlog in_progress
  gate a3 substrate-tests 'in_progress->review' accept
  gate a3 pr-open 'in_progress->review' accept
  move in_progress review
}
item() {
  local status=$1 tags=$2
  jq -sc --arg s "$status" --argjson t "$tags" '{item: {id: "sto_0123abcd", kind: "story", status: $s, tags: $t}, events: .}' >"$T/item.json"
}
run() { rm -f "$T/argv" "$T/headers"; "$HERE/facts.sh" o/r 7 "${1:-ID-1: a change (sto_0123abcd)}" >"$T/out" 2>"$T/err"; echo $?; }
reset() { rm -f "$T/down" "$T/refuse"; }

good_events >"$T/events"; item review '["jira:ID-1","pr:r/7"]' <"$T/events"
st=$(run)
[ "$st" -eq 0 ] && pass "a story that followed its workflow holds every fact" || bad "good story: exit $st: $(cat "$T/out" "$T/err")"
[ "$(grep -c ': holds:' "$T/out")" -eq 4 ] && pass "four facts are named" || bad "facts: $(cat "$T/out")"
grep -q "^- proceed: holds: sto_0123abcd left backlog by backlog->in_progress, its gates accepting (assessment, story-shape)" "$T/out" &&
  pass "the proceed fact counts only the attempt that moved the story" || bad "proceed: $(cat "$T/out")"
jq -e '.method == "tools/call" and .params.name == "get_item" and .params.arguments == {project: "prj_test", item_id: "sto_0123abcd"}' "$T/body" >/dev/null &&
  pass "the story is read with get_item from the configured project" || bad "call: $(cat "$T/body")"
[ "$(cat "$T/url")" = https://sat.test/mcp ] && pass "the call goes to satelle.dev's MCP" || bad "url: $(cat "$T/url")"
grep -q 'Authorization: Bearer sat-token-1' "$T/headers" && pass "the token is sent as a header from a file" || bad "no bearer header"
grep -q sat-token-1 "$T/argv" && bad "the ledger token reached curl's argv" || pass "the ledger token is not on curl's argv"

item review '["jira:ID-1","pr:r/8"]' <"$T/events"
st=$(run)
[ "$st" -eq 1 ] && grep -q '^- raised: fails: sto_0123abcd does not claim this pull request; tag it pr:r/7' "$T/out" &&
  pass "a story that does not claim the PR fails raised" || bad "tag: exit $st: $(cat "$T/out")"

item review '["pr:r/7"]' <"$T/events"
st=$(run "ID-1: no story here")
[ "$st" -eq 1 ] && grep -q '^- raised: fails: the PR title names 0 satelle stories' "$T/out" && [ ! -e "$T/argv" ] &&
  pass "a title naming no story fails raised without reading the ledger" || bad "no story: exit $st: $(cat "$T/out")"
st=$(run "ID-1: two (sto_0123abcd, sto_4567cdef)")
[ "$st" -eq 1 ] && grep -q 'names 2 satelle stories' "$T/out" && pass "a title naming two stories fails raised" || bad "two stories: exit $st"

{ good_events; gate a4 pr-review 'review->approved' reject; move review approved; } | item approved '["pr:r/7"]'
st=$(run)
[ "$st" -eq 1 ] && grep -q '^- gates: fails: review->approved: gate pr-review reject' "$T/out" &&
  pass "a move made past a gate that rejected fails gates" || bad "rejected gate: exit $st: $(cat "$T/out")"

{ good_events; ev gate.start '{"attempt":"a5","gate":"pr-review","transition":"review->approved"}'; move review approved; } | item approved '["pr:r/7"]'
st=$(run)
[ "$st" -eq 1 ] && grep -q 'review->approved has a gate that started and recorded no result' "$T/out" &&
  pass "a move whose gate recorded no result fails gates" || bad "no result: exit $st: $(cat "$T/out")"

{ good_events; ev item.transitioned '{"from":"review","to":"approved","reason":"by hand"}'; } | item approved '["pr:r/7"]'
st=$(run)
[ "$st" -eq 1 ] && grep -q 'review->approved was forced past its gates' "$T/out" && pass "a forced move fails gates" || bad "forced: exit $st: $(cat "$T/out")"

{ good_events; move review in_progress; } | item in_progress '["pr:r/7"]'
st=$(run)
[ "$st" -eq 0 ] && pass "a move the workflow leaves ungated, review back to in_progress, holds" || bad "ungated: exit $st: $(cat "$T/out")"

ev item.created '{"status":"backlog"}' | item backlog '["pr:r/7"]'
st=$(run)
[ "$st" -eq 1 ] && grep -q '^- proceed: fails: sto_0123abcd never left backlog' "$T/out" && grep -q '^- state: fails: sto_0123abcd is backlog' "$T/out" &&
  pass "a story still in backlog fails proceed and state" || bad "backlog: exit $st: $(cat "$T/out")"

{ ev item.created '{"status":"backlog"}'; move backlog in_progress; } | item in_progress '["pr:r/7"]'
st=$(run)
[ "$st" -eq 1 ] && grep -q '^- proceed: fails: sto_0123abcd left backlog by backlog->in_progress with no gate' "$T/out" &&
  pass "a story moved out of backlog with no gate fails proceed" || bad "ungated proceed: exit $st: $(cat "$T/out")"

{ ev item.created '{"status":"backlog"}'; gate a1 assessment 'backlog->in_progress' skip; move backlog in_progress; } | item in_progress '["pr:r/7"]'
st=$(run)
[ "$st" -eq 1 ] && grep -q '^- proceed: fails: sto_0123abcd left backlog by backlog->in_progress with every gate skipped, none accepting' "$T/out" &&
  pass "a story moved out of backlog by skipped gates alone fails proceed" || bad "skipped proceed: exit $st: $(cat "$T/out")"

for s in "done" cancelled blocked decision; do
  item "$s" '["pr:r/7"]' <"$T/events"
  st=$(run)
  [ "$st" -eq 1 ] && grep -q "^- state: fails: sto_0123abcd is $s" "$T/out" && pass "a story in $s fails state" || bad "$s: exit $st: $(cat "$T/out")"
done

echo "no item sto_0123abcd there" >"$T/refuse"
st=$(run)
[ "$st" -eq 1 ] && grep -q '^- raised: fails: sto_0123abcd is not a story on the ledger' "$T/out" && pass "a story the ledger does not hold fails raised" || bad "no item: exit $st: $(cat "$T/out")"
reset

echo "project not reachable" >"$T/refuse"
st=$(run)
[ "$st" -eq 2 ] && [ ! -s "$T/out" ] && grep -q 'refused get_item' "$T/err" && pass "a refused read is not a verdict: exit 2" || bad "refused: exit $st"
reset

: >"$T/down"
st=$(run)
[ "$st" -eq 2 ] && [ ! -s "$T/out" ] && pass "an unreachable ledger is not a verdict: exit 2" || bad "down: exit $st"
reset

st=$(SATELLE_TOKEN='' "$HERE/facts.sh" o/r 7 "x (sto_0123abcd)" >/dev/null 2>&1; echo $?)
[ "$st" -ne 0 ] && [ "$st" -ne 1 ] && pass "no token: refused, not a verdict" || bad "no token: exit $st"

exit $fail
