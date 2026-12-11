#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail=0
pass() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
export STUB="$T" PATH="$T/bin:$PATH" GH_TOKEN=stub
cat >"$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
args="$*"
case "$args" in
  *"-X POST repos/o/r/actions/jobs/"*"/rerun"*)
    id=$(echo "${args##*jobs/}" | cut -d/ -f1)
    [ -e "$STUB/refuse_$id" ] && exit 1
    echo "$id" >>"$STUB/reruns" ;;
  *"actions/runs/5/attempts/1/jobs"*)
    printf '%s\t%s\n' 11 check 12 lint 13 image ;;
  *"check-runs/11/annotations"*) echo "The self-hosted runner lost communication with the server. Verify the machine is running and has a healthy network connection. Anything in your workflow that terminates the runner process, starves it for CPU/Memory, or blocks its network access can cause this error." ;;
  *"check-runs/12/annotations"*) echo "Process completed with exit code 1." ;;
  *"check-runs/13/annotations"*) echo "The self-hosted runner: id4me-runner-3-446e lost communication with the server." ;;
  *) echo "stub gh: unexpected: $args" >&2; exit 9 ;;
esac
EOF
chmod +x "$T/bin/gh"
run() { : >"$T/reruns"; "$HERE/rerun-lost.sh" o/r 5 "$1" "$2" "$3" >"$T/out" 2>&1; echo $?; }

st=$(run pull_request 1 "check,lint")
[ "$st" -eq 0 ] && pass "exits 0" || bad "exit $st: $(cat "$T/out")"
[ "$(cat "$T/reruns")" = 11 ] && pass "only the check job that lost its runner is re-run" || bad "reruns: $(tr '\n' ' ' <"$T/reruns")"
grep -q "'lint' (job 12) failed on its own; not re-run" "$T/out" && pass "an ordinary failure is not re-run" || bad "lint line missing"
grep -q "'image' failed but is not on the list" "$T/out" && pass "a job off the list (release image) is not re-run" || bad "image line missing"

st=$(run pull_request 2 "check")
[ ! -s "$T/reruns" ] && grep -q "attempt 2" "$T/out" && pass "a second attempt is never re-run" || bad "attempt 2: $(cat "$T/out")"

st=$(run push 1 "check")
[ ! -s "$T/reruns" ] && grep -q "push run" "$T/out" && pass "a push run is never re-run" || bad "push: $(cat "$T/out")"

st=$(run release 1 "check")
[ ! -s "$T/reruns" ] && pass "a tag/release run is never re-run" || bad "release event re-ran"

st=$(run pull_request 1 " check , image ")
[ "$(sort "$T/reruns" | tr '\n' ' ')" = "11 13 " ] && pass "the allow-list is trimmed and honoured" || bad "list handling: $(tr '\n' ' ' <"$T/reruns")"

[ "$(sort "$T/reruns" | tr '\n' ' ')" = "11 13 " ] && pass "the named-runner annotation form also matches" || bad "named form"

: >"$T/refuse_11"
st=$(run pull_request 1 "check,image")
[ "$st" -eq 0 ] && grep -q "GitHub refused the re-run" "$T/out" && [ "$(cat "$T/reruns")" = 13 ] &&
  pass "a refused re-run is reported and the others still run" || bad "refused rerun: exit $st $(cat "$T/out")"
rm -f "$T/refuse_11"

exit $fail
