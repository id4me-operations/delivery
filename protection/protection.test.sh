#!/usr/bin/env bash
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fails=0

cat >"$TMP/gh" <<'EOF'
if [[ "$*" == *"-X PUT"* ]]; then echo "$*" >>"$FAKE_PUTS"; exit 0; fi
[[ -f $FAKE_LIVE ]] || exit 1
cat "$FAKE_LIVE"
EOF
chmod +x "$TMP/gh"
export GH="$TMP/gh" FAKE_LIVE="$TMP/live.json" FAKE_PUTS="$TMP/puts"

readback() {
  jq '. as $d | $d
    | .required_status_checks.checks |= reverse
    | reduce ("enforce_admins","required_linear_history","allow_force_pushes","allow_deletions",
              "block_creations","required_conversation_resolution","lock_branch","allow_fork_syncing") as $k
        (.; .[$k] = {enabled: $d[$k]})' "$DIR/$1.json"
}

expect() {
  if [[ $4 -eq $2 ]] && grep -q -- "$3" <<<"$5"; then
    echo "ok   $1"
  else
    echo "FAIL $1: exit $4 (want $2), output:"; echo "$5"; fails=$((fails + 1))
  fi
}

readback id4me-infra >"$FAKE_LIVE"
out="$("$DIR/protection.sh" check id4me-infra 2>&1)"; rc=$?
expect "match" 0 "id4me-infra: matches" "$rc" "$out"

readback id4me-infra | jq '.required_status_checks.checks |= map(select(.context != "id4me-reviewer/approved"))' >"$FAKE_LIVE"
out="$("$DIR/protection.sh" check id4me-infra 2>&1)"; rc=$?
expect "missing rule" 1 "DRIFT status_checks: GitHub has .*declared .*id4me-reviewer/approved" "$rc" "$out"

readback id4me-infra | jq '.required_status_checks.checks += [{"context": "extra", "app_id": 1}] | .allow_force_pushes.enabled = true' >"$FAKE_LIVE"
out="$("$DIR/protection.sh" check id4me-infra 2>&1)"; rc=$?
expect "extra rule: check" 1 "DRIFT status_checks: GitHub has .*extra" "$rc" "$out"
expect "extra rule: flag" 1 "DRIFT allow_force_pushes: GitHub has true, declared false" "$rc" "$out"

rm -f "$FAKE_LIVE"
out="$("$DIR/protection.sh" check id4me-infra 2>&1)"; rc=$?
expect "not protected" 1 "DRIFT main is not protected" "$rc" "$out"

out="$("$DIR/protection.sh" check no-such-repo 2>&1)"; rc=$?
expect "unknown repo" 2 "no declaration" "$rc" "$out"

out="$("$DIR/protection.sh" apply id4me-infra </dev/null 2>&1)"; rc=$?
expect "apply needs a terminal" 2 "interactive terminal" "$rc" "$out"
[[ ! -s $FAKE_PUTS ]] && echo "ok   apply without a terminal changes nothing" || { echo "FAIL apply wrote"; fails=$((fails + 1)); }

[[ $fails -eq 0 ]] || { echo "$fails failure(s)"; exit 1; }
