#!/usr/bin/env bash
set -euo pipefail
LAB="${LAB:-lab}"
INFISICAL="${INFISICAL:-infisical}"
TOKEN_ENV=prod
SECRET=LAB_API_TOKEN

usage() {
  echo "usage: $0 store <repo> <lab app> | retire <folder>" >&2
  exit 2
}

name_ok() { [[ $1 =~ ^[a-z0-9][a-z0-9-]*$ ]]; }

[ $# -ge 1 ] || usage
mode=$1
case "$mode" in
  store) [ $# -eq 3 ] || usage; repo=$2; app=$3; { name_ok "$repo" && name_ok "$app"; } || usage ;;
  retire) [ $# -eq 2 ] || usage; folder=$2; name_ok "$folder" || usage ;;
  *) usage ;;
esac
project="${LAB_DEPLOY_PROJECT_ID:?LAB_DEPLOY_PROJECT_ID not set: the Infisical project lab-deploy-tokens}"
where=(--env "$TOKEN_ENV" --projectId "$project" --silent)

has_folder() {
  "$INFISICAL" secrets folders get --path / "${where[@]}" --output json |
    jq -e --arg f "$1" '[.[]? | .name // .folderName // empty] | index($f) != null' >/dev/null
}

if [ "$mode" = retire ]; then
  if ! has_folder "$folder"; then
    echo "lab-token: /$folder is not in lab-deploy-tokens $TOKEN_ENV; nothing to retire"
    exit 0
  fi
  "$INFISICAL" secrets delete "$SECRET" --type shared --path "/$folder" "${where[@]}" >/dev/null 2>&1 || true
  "$INFISICAL" secrets folders delete --name "$folder" --path / "${where[@]}" >/dev/null
  echo "lab-token: retired /$folder from lab-deploy-tokens $TOKEN_ENV"
  exit 0
fi

umask 077
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
"$LAB" tokens create "$app" --scope deploy --name github-deploy --json >"$dir/created.json"
id=$(jq -r '.id // empty' "$dir/created.json")
jq -j '.token // empty' "$dir/created.json" >"$dir/token"
rm -f "$dir/created.json"
{ [ -s "$dir/token" ] && [ -n "$id" ]; } || { echo "lab-token: lab tokens create $app returned no token" >&2; exit 1; }
revoke() {
  "$LAB" tokens revoke "$app" "$id" >/dev/null 2>&1 || echo "lab-token: also revoke token $id of $app: lab tokens revoke $app $id" >&2
}
if ! has_folder "$repo"; then
  "$INFISICAL" secrets folders create --name "$repo" --path / "${where[@]}" >/dev/null || { revoke; echo "lab-token: could not create /$repo in lab-deploy-tokens" >&2; exit 1; }
fi
"$INFISICAL" secrets set "$SECRET=@$dir/token" --path "/$repo" "${where[@]}" >/dev/null || { revoke; echo "lab-token: could not store $SECRET at /$repo; token $id revoked" >&2; exit 1; }
echo "lab-token: stored deploy token $id of lab app $app as $SECRET at /$repo in lab-deploy-tokens $TOKEN_ENV"
