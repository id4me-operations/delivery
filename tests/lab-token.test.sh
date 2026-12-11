#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
export T PATH="$T/bin:$PATH" LAB="$T/bin/lab" INFISICAL="$T/bin/infisical" LAB_DEPLOY_PROJECT_ID=proj-l
secret=lab-secret-0123456789
cat >"$T/bin/lab" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$T/lab"
case "$1 $2" in
  "tokens create") [ -e "$T/no-token" ] && { echo '{"id":"tok-1"}'; exit 0; }; printf '{"id":"tok-1","name":"github-deploy","token":"%s","expires":"later"}\n' "lab-secret-0123456789" ;;
  "tokens revoke") echo revoked ;;
  *) exit 2 ;;
esac
EOF
cat >"$T/bin/infisical" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$T/inf"
case "$1 $2 $3" in
  "secrets folders get") cat "$T/folders" ;;
  "secrets folders create") [ ! -e "$T/refuse-create" ] || exit 1 ;;
  "secrets folders delete") : ;;
  "secrets set "*)
    [ ! -e "$T/refuse-set" ] || exit 1
    file=${3#LAB_API_TOKEN=@}
    [ "$file" != "$3" ] || { echo "value on argv" >>"$T/leaks"; exit 1; }
    printf '%s' "$file" >"$T/tokenfile"
    stat -c %a "$file" >"$T/mode"
    cat "$file" >"$T/stored" ;;
  "secrets delete LAB_API_TOKEN") : ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$T/bin/lab" "$T/bin/infisical"
reset() { rm -f "$T/lab" "$T/inf" "$T/stored" "$T/tokenfile" "$T/mode" "$T/leaks" "$T/no-token" "$T/refuse-set" "$T/refuse-create"; echo '[{"name":"id4me-dashboard"}]' >"$T/folders"; }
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
grep -q '^secrets set LAB_API_TOKEN=@.* --path /id4me-agent-box --env prod --projectId proj-l --silent$' "$T/inf" || fail "store did not set LAB_API_TOKEN at /id4me-agent-box in prod: $(cat "$T/inf")"
[ "$(cat "$T/stored")" = "$secret" ] || fail "the stored value is not the token, exactly"
[ "$(cat "$T/mode")" = 600 ] || fail "the token file is not mode 600"
[ ! -e "$(cat "$T/tokenfile")" ] || fail "the token file outlived the run"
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

reset
touch "$T/no-token"
if "$root/scripts/lab-token.sh" store id4me-agent-box agent-box >"$T/out" 2>&1; then fail "store passed with no token from lab"; fi
[ ! -e "$T/inf" ] || fail "store wrote to Infisical with no token"

reset
echo '[{"name":"dashboard"},{"name":"id4me-dashboard"}]' >"$T/folders"
"$root/scripts/lab-token.sh" retire dashboard >"$T/out" 2>&1 || fail "retire failed: $(cat "$T/out")"
grep -qx 'secrets delete LAB_API_TOKEN --type shared --path /dashboard --env prod --projectId proj-l --silent' "$T/inf" || fail "retire did not delete the secret: $(cat "$T/inf")"
grep -qx 'secrets folders delete --name dashboard --path / --env prod --projectId proj-l --silent' "$T/inf" || fail "retire did not delete the folder: $(cat "$T/inf")"
[ ! -e "$T/lab" ] || fail "retire called lab"

reset
"$root/scripts/lab-token.sh" retire dashboard >"$T/out" 2>&1 || fail "retire of a missing folder failed"
if grep -q 'delete' "$T/inf"; then fail "retire deleted a folder that is not there"; fi
