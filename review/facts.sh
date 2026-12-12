#!/usr/bin/env bash
set -euo pipefail

repo="${1:?usage: facts.sh <owner/repo> <pr> <title>}"
pr="${2:?usage: facts.sh <owner/repo> <pr> <title>}"
title="${3-}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
url="${SATELLE_URL:-https://satelle.dev}"
[ -n "${SATELLE_TOKEN:-}" ] || { echo "facts: SATELLE_TOKEN (the read-only ledger token) is not set" >&2; exit 2; }
[ -n "${LEDGER_PROJECT:-}" ] || { echo "facts: LEDGER_PROJECT (the satelle.dev project of the stories of the repository) is not set" >&2; exit 2; }

ids=$(grep -oE 'sto_[0-9a-f]{8,}' <<<"$title" | sort -u || true)
n=$(grep -c . <<<"$ids" || true)
if [ "$n" -ne 1 ]; then
  echo "- raised: fails: the PR title names $n satelle stories, not one; write ID-<n>: <what> (<story id>)"
  exit 1
fi
sid=$ids
tag="pr:${repo#*/}/$pr"

call=$(jq -nc --arg p "$LEDGER_PROJECT" --arg i "$sid" \
  '{jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: "get_item", arguments: {project: $p, item_id: $i}}}')
reply=$(curl -fsS -K <(printf 'header = "Authorization: Bearer %s"\n' "$SATELLE_TOKEN") \
  -H "Content-Type: application/json" -H "Accept: application/json, text/event-stream" \
  -H "Mcp-Protocol-Version: 2025-06-18" -d "$call" "$url/mcp") ||
  { echo "facts: satelle.dev did not answer get_item for $sid" >&2; exit 2; }
if [ "$(jq -r '.result.isError // false' <<<"$reply" 2>/dev/null)" = true ]; then
  said=$(jq -r '.result.content[0].text // ""' <<<"$reply" | head -c 300)
  case "$said" in
    "no item "*) echo "- raised: fails: $sid is not a story on the ledger ($said)"; exit 1 ;;
  esac
  echo "facts: satelle.dev refused get_item for $sid: $said" >&2
  exit 2
fi
item=$(jq -er '.result.content[0].text | fromjson' <<<"$reply" 2>/dev/null) ||
  { echo "facts: satelle.dev's answer for $sid is not an item" >&2; exit 2; }

out=$(jq -r --arg sid "$sid" --arg tag "$tag" -f "$here/facts.jq" <<<"$item") || { echo "facts: could not judge the ledger of $sid" >&2; exit 2; }
printf '%s\n' "$out"
! grep -q '^- [a-z]*: fails:' <<<"$out"
