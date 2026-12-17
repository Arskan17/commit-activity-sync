#!/bin/sh
# Called from the global post-commit hook. Records that a commit happened
# (timestamp only) as an empty commit in the private mirror repo.
#
# The part that runs inside the user's commit only reads a few facts and
# appends one line to a queue. Everything slow (mirror commit, push) happens
# in a detached background worker. This script never fails the user's commit.

STATE=${COMMIT_ACTIVITY_SYNC_HOME:-$HOME/.commit-activity-sync}
MIRROR=$STATE/mirror
[ -r "$STATE/config" ] && [ -d "$MIRROR" ] || exit 0
. "$STATE/config"

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# --- background worker -------------------------------------------------------

mirror_git() {
  GIT_AUTHOR_NAME=$MIRROR_NAME GIT_AUTHOR_EMAIL=$MIRROR_EMAIL \
    GIT_COMMITTER_NAME=$MIRROR_NAME GIT_COMMITTER_EMAIL=$MIRROR_EMAIL \
    GIT_TERMINAL_PROMPT=0 git -C "$MIRROR" -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"
}

take_lock() {
  mkdir "$STATE/lock" 2>/dev/null && { echo $$ >"$STATE/lock/pid"; return 0; }
  holder=$(cat "$STATE/lock/pid" 2>/dev/null)
  if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
    rm -rf "$STATE/lock" # holder died
    mkdir "$STATE/lock" 2>/dev/null && { echo $$ >"$STATE/lock/pid"; return 0; }
  fi
  return 1
}

drain() {
  [ -e "$STATE/queue.work" ] || mv "$STATE/queue" "$STATE/queue.work" 2>/dev/null || return 0
  while read -r fp epoch zone; do
    [ -n "$fp" ] || continue
    grep -qx "$fp" "$STATE/seen" 2>/dev/null && continue
    GIT_AUTHOR_DATE="$epoch $zone" GIT_COMMITTER_DATE="$epoch $zone" \
      mirror_git commit -q --allow-empty -m activity || return 1
    echo "$fp" >>"$STATE/seen"
  done <"$STATE/queue.work"
  rm -f "$STATE/queue.work"
}

push() {
  remote=refs/remotes/origin/$MIRROR_BRANCH
  mirror_git rev-parse -q --verify HEAD >/dev/null || return 0
  if mirror_git rev-parse -q --verify "$remote" >/dev/null &&
    [ "$(mirror_git rev-list --count "$remote..HEAD")" = 0 ]; then
    return 0
  fi
  tries=0
  while [ "$tries" -lt 3 ]; do
    tries=$((tries + 1))
    mirror_git fetch -q origin || return 1
    if mirror_git rev-parse -q --verify "$remote" >/dev/null; then
      mirror_git rebase -q --keep-empty --committer-date-is-author-date "$remote" || {
        mirror_git rebase --abort
        return 1
      }
    fi
    mirror_git push -q origin "HEAD:refs/heads/$MIRROR_BRANCH" && return 0
  done
  return 1
}

worker() {
  # hooks run with GIT_DIR, GIT_INDEX_FILE etc. pointing at the user's repo
  unset $(git rev-parse --local-env-vars 2>/dev/null)
  while :; do
    take_lock || exit 0 # the current holder re-checks the queue when done
    drain && push
    rm -rf "$STATE/lock"
    [ -s "$STATE/queue" ] || break
  done
}

if [ "${1:-}" = --worker ]; then
  worker
  exit 0
fi

# --- inside the user's commit ----------------------------------------------

common=$(git rev-parse --git-common-dir 2>/dev/null) || exit 0
repo_id=$(cd "$common" 2>/dev/null && pwd -P) || exit 0
mirror_id=$(cd "$MIRROR/.git" 2>/dev/null && pwd -P)
[ "$repo_id" = "$mirror_id" ] && exit 0

email=$(lower "$(git log -1 --format=%ae 2>/dev/null)")
when=$(git log -1 --format=%ad --date=raw 2>/dev/null)
[ -n "$when" ] || exit 0

# GitHub already counts commits in GitHub-hosted repos made with a linked email.
if git config --get-regexp '^remote\..*\.url$' 2>/dev/null | grep -q 'github\.com[:/]'; then
  for linked in $GITHUB_LINKED_EMAILS; do
    [ "$(lower "$linked")" = "$email" ] && exit 0
  done
fi

# Salted and local-only. Amend, rebase and cherry-pick keep the author date,
# so they produce the same fingerprint and are not counted twice.
fingerprint=$(printf '%s\n%s\n%s\n%s\n' "$SALT" "$repo_id" "$email" "$when" | git hash-object --stdin) || exit 0
printf '%s %s\n' "$fingerprint" "$when" >>"$STATE/queue"

# A separate process (not a subshell) so that $$ in the lock is its real pid.
sh "$0" --worker </dev/null >/dev/null 2>&1 &
exit 0
