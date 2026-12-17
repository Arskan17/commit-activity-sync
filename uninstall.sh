#!/bin/sh
# Stop mirroring on this machine.
#   sh uninstall.sh           remove the global hook, keep local state
#   sh uninstall.sh --purge   also delete ~/.commit-activity-sync
set -eu

STATE=${COMMIT_ACTIVITY_SYNC_HOME:-$HOME/.commit-activity-sync}

if [ "$(git config --global core.hooksPath || true)" = "$STATE/hooks" ]; then
  git config --global --unset core.hooksPath
  echo "Global hook removed."
else
  echo "Global core.hooksPath does not point at $STATE/hooks; left unchanged."
fi

if [ "${1:-}" = "--purge" ]; then
  rm -rf "$STATE"
  echo "Deleted $STATE."
fi
