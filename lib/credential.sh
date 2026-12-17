#!/bin/sh
# Git credential helper for the mirror clone only. Hands out the stored token
# for exactly one address: https://github.com/<MIRROR_REPO>. Any other host or
# repo gets nothing.
[ "${1:-}" = get ] || exit 0

STATE=$(cd "$(dirname "$0")/.." && pwd)
. "$STATE/config"

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

protocol='' host='' path=''
while IFS='=' read -r key value; do
  case "$key" in
    protocol) protocol=$value ;;
    host) host=$value ;;
    path) path=$value ;;
  esac
done

[ "$protocol" = https ] && [ "$host" = github.com ] || exit 0
path=${path%/}
[ "$(lower "${path%.git}")" = "$(lower "$MIRROR_REPO")" ] || exit 0

printf 'username=x-access-token\npassword=%s\n' "$(cat "$STATE/token")"
