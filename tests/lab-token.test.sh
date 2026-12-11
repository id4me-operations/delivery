#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/tmp"
export TMPDIR="$T/tmp" T PATH="$T/bin:$PATH" LAB="$T/bin/lab" INFISICAL="$T/bin/infisical" LAB_DEPLOY_PROJECT_ID=proj-l
secret=lab-secret-0123456789
cat >"$T/bin/lab" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$T/lab"
case "$1 $2" in
  "tokens create")
    [ ! -e "$T/no-token" ] || { echo '{"id":"tok-1"}'; exit 0; }
    [ ! -e "$T/no-id" ] || { echo '{"token":"lab-secret-0123456789"}'; exit 0; }
    [ ! -e "$T/garbled" ] || { echo 'not json'; exit 0; }
    printf '{"id":"tok-1","name":"github-deploy","token":"%s","expires":"later"}\n' "lab-secret-0123456789" ;;
  "tokens revoke") echo revoked ;;
  *) exit 2 ;;
esac
EOF
cat >"$T/bin/infisical" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$T/inf"
case "$1 $2 $3" in
  "secrets folders get") [ ! -e "$T/refuse-get" ] || exit 1; cat "$T/folders" ;;
  "secrets folders create") [ ! -e "$T/refuse-create" ] || exit 1 ;;
  "secrets folders delete") : ;;
  "secrets set "*)
    [ ! -e "$T/refuse-set" ] || exit 1
    file=${3#LAB_API_TOKEN=@}
    [ "$file" != "$3" ] || { echo "value on argv" >>"$T/leaks"; exit 1; }
    [ ! -f "$file" ] || echo "a regular file holds the token: $file" >>"$T/leaks"
    cat "$file" >"$T/stored" ;;
  "secrets delete LAB_API_TOKEN")
    [ ! -e "$T/delete-missing" ] || { echo "secret not found" >&2; exit 1; }
    [ ! -e "$T/delete-denied" ] || { echo "forbidden" >&2; exit 1; } ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$T/bin/lab" "$T/bin/infisical"
reset() { rm -f "$T/lab" "$T/inf" "$T/stored" "$T/leaks" "$T/no-token" "$T/no-id" "$T/garbled" "$T/refuse-set" "$T/refuse-create" "$T/refuse-get" "$T/delete-missing" "$T/delete-denied"; echo '[{"name":"id4me-dashboard"}]' >"$T/folders"; }
held() {
  if grep -rqsF "$secret" "$TMPDIR"; then fail "a temporary file holds the token"; fi
  if grep -qE 'mktemp|>[[:space:]]*"[$]' "$root/scripts/lab-token.sh"; then fail "lab-token.sh writes a file"; fi
}
fail() { echo "$1"; exit 1; }
leaks() {
  for f in "$T/lab" "$T/inf" "$T/out"; do
    [ ! -e "$f" ] || ! grep -q "$secret" "$f" || fail "the token reached $(basename "$f")"
  done
  [ ! -e "$T/leaks" ] || fail "the token reached an argv"
}

reset
for args in "" "store" "store id4me-agent-box" "store Bad agent-box" "store ../x agent-box" "retire" "retire a b" "other x y"; do
  if read -ra a <<<"$args" && "$root/scripts/lab-token.sh" "${a[@]}" >/dev/null 2>&1; then fail "lab-token.sh ran with '$args'"; fi
done
[ ! -e "$T/lab" ] && [ ! -e "$T/inf" ] || fail "a refused call reached lab or infisical"
if LAB_DEPLOY_PROJECT_ID='' "$root/scripts/lab-token.sh" store id4me-agent-box agent-box >/dev/null 2>&1; then fail "store ran with no project"; fi

reset
"$root/scripts/lab-token.sh" store id4me-agent-box agent-box >"$T/out" 2>&1 || fail "store failed: $(cat "$T/out")"
grep -qx 'tokens create agent-box --scope deploy --name github-deploy --json' "$T/lab" || fail "store did not create a deploy token for the app: $(cat "$T/lab")"
grep -qx 'secrets folders create --name id4me-agent-box --path / --env prod --projectId proj-l --silent' "$T/inf" || fail "store did not create the missing folder: $(cat "$T/inf")"
grep -q '^secrets set LAB_API_TOKEN=@/dev/fd/3 --path /id4me-agent-box --env prod --projectId proj-l --silent$' "$T/inf" || fail "store did not set LAB_API_TOKEN at /id4me-agent-box in prod: $(cat "$T/inf")"
[ "$(cat "$T/stored")" = "$secret" ] || fail "the stored value is not the token, exactly"
held
grep -q 'stored deploy token tok-1 of lab app agent-box as LAB_API_TOKEN at /id4me-agent-box' "$T/out" || fail "store did not say what it stored: $(cat "$T/out")"
leaks

reset
"$root/scripts/lab-token.sh" store id4me-dashboard dashboard >"$T/out" 2>&1 || fail "store into an existing folder failed: $(cat "$T/out")"
if grep -q 'folders create' "$T/inf"; then fail "store created a folder that exists"; fi
leaks

reset
touch "$T/refuse-set"
if "$root/scripts/lab-token.sh" store id4me-agent-box agent-box >"$T/out" 2>&1; then fail "store passed when the secret was not set"; fi
grep -qx 'tokens revoke agent-box tok-1' "$T/lab" || fail "a token that was not stored was not revoked: $(cat "$T/lab")"
leaks

for bad in no-token garbled no-id; do
  reset
  touch "$T/$bad"
  if "$root/scripts/lab-token.sh" store id4me-agent-box agent-box >"$T/out" 2>&1; then fail "store passed when lab gave $bad"; fi
  if grep -q 'secrets set' "$T/inf"; then fail "store wrote a secret when lab gave $bad"; fi
done
reset
touch "$T/no-token"
"$root/scripts/lab-token.sh" store id4me-agent-box agent-box >/dev/null 2>&1 || true
grep -qx 'tokens revoke agent-box tok-1' "$T/lab" || fail "a token with an id but no value was not revoked"
reset
touch "$T/no-id"
"$root/scripts/lab-token.sh" store id4me-agent-box agent-box >"$T/out" 2>&1 || true
grep -q 'lab tokens list agent-box' "$T/out" || fail "store did not say how to find a token it could not revoke"
leaks

reset
touch "$T/refuse-get"
if "$root/scripts/lab-token.sh" store id4me-agent-box agent-box >"$T/out" 2>&1; then fail "store passed when the folders could not be read"; fi
[ ! -e "$T/lab" ] || fail "store made a token before it could read the folders"
grep -q 'could not read the folders' "$T/out" || fail "an unreadable folder list was not named"

reset
echo '[{"name":"dashboard"},{"name":"id4me-dashboard"}]' >"$T/folders"
"$root/scripts/lab-token.sh" retire dashboard >"$T/out" 2>&1 || fail "retire failed: $(cat "$T/out")"
grep -qx 'secrets delete LAB_API_TOKEN --type shared --path /dashboard --env prod --projectId proj-l --silent' "$T/inf" || fail "retire did not delete the secret: $(cat "$T/inf")"
grep -qx 'secrets folders delete --name dashboard --path / --env prod --projectId proj-l --silent' "$T/inf" || fail "retire did not delete the folder: $(cat "$T/inf")"
[ ! -e "$T/lab" ] || fail "retire called lab"

reset
echo '[{"name":"dashboard"}]' >"$T/folders"
touch "$T/delete-missing"
"$root/scripts/lab-token.sh" retire dashboard >"$T/out" 2>&1 || fail "retire failed when the secret was already gone: $(cat "$T/out")"
grep -q 'folders delete --name dashboard' "$T/inf" || fail "retire left the folder when the secret was already gone"

reset
echo '[{"name":"dashboard"}]' >"$T/folders"
touch "$T/delete-denied"
if "$root/scripts/lab-token.sh" retire dashboard >"$T/out" 2>&1; then fail "retire hid a refused delete"; fi
if grep -q 'folders delete' "$T/inf"; then fail "retire deleted the folder after a refused delete"; fi

reset
"$root/scripts/lab-token.sh" retire dashboard >"$T/out" 2>&1 || fail "retire of a missing folder failed"
if grep -q 'delete' "$T/inf"; then fail "retire deleted a folder that is not there"; fi
