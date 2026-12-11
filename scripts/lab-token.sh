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

folders=$("$INFISICAL" secrets folders get --path / "${where[@]}" --output json) ||
  { echo "lab-token: could not read the folders of lab-deploy-tokens $TOKEN_ENV" >&2; exit 1; }
has_folder() {
  printf '%s' "$folders" | jq -e --arg f "$1" '[.[]? | .name // .folderName // empty] | index($f) != null' >/dev/null
}

if [ "$mode" = retire ]; then
  if ! has_folder "$folder"; then
    echo "lab-token: /$folder is not in lab-deploy-tokens $TOKEN_ENV; nothing to retire"
    exit 0
  fi
  if ! err=$("$INFISICAL" secrets delete "$SECRET" --type shared --path "/$folder" "${where[@]}" 2>&1 >/dev/null); then
    grep -qiE 'not found|does not exist|no secret' <<<"$err" ||
      { echo "lab-token: could not delete $SECRET at /$folder: $err" >&2; exit 1; }
  fi
  "$INFISICAL" secrets folders delete --name "$folder" --path / "${where[@]}" >/dev/null
  echo "lab-token: retired /$folder from lab-deploy-tokens $TOKEN_ENV"
  exit 0
fi

resp=$("$LAB" tokens create "$app" --scope deploy --name github-deploy --json) ||
  { echo "lab-token: lab tokens create $app failed" >&2; exit 1; }
id=$(printf '%s' "$resp" | jq -r '.id // empty' 2>/dev/null) || id=""
token=$(printf '%s' "$resp" | jq -j '.token // empty' 2>/dev/null) || token=""
resp=""
give_up() {
  if [ -n "$id" ]; then
    "$LAB" tokens revoke "$app" "$id" >/dev/null 2>&1 ||
      echo "lab-token: revoke token $id of $app by hand: lab tokens revoke $app $id" >&2
  else
    echo "lab-token: lab returned no token id; check lab tokens list $app for a github-deploy token to revoke" >&2
  fi
  echo "lab-token: $1" >&2
  exit 1
}
[ -n "$id" ] && [ -n "$token" ] || give_up "lab tokens create $app returned no usable token"
if ! has_folder "$repo"; then
  "$INFISICAL" secrets folders create --name "$repo" --path / "${where[@]}" >/dev/null ||
    give_up "could not create /$repo in lab-deploy-tokens"
fi
"$INFISICAL" secrets set "$SECRET=@/dev/fd/3" --path "/$repo" "${where[@]}" 3< <(printf '%s' "$token") >/dev/null ||
  give_up "could not store $SECRET at /$repo"
token=""
echo "lab-token: stored deploy token $id of lab app $app as $SECRET at /$repo in lab-deploy-tokens $TOKEN_ENV"
