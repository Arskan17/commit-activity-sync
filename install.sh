#!/bin/sh
# Per-machine setup. Run once on every machine:
#
#   sh install.sh [--token <access-token>] <mirror-git-url> <github-email> [more-github-emails...]
#
# --token           a GitHub access token used to clone and push the mirror
#                   (only the mirror; your other repos are unaffected). It can
#                   also be given as COMMIT_ACTIVITY_SYNC_TOKEN in the
#                   environment, which keeps it out of your shell history.
# <mirror-git-url>  your private mirror repo on GitHub (create it first)
# <github-email>    an email linked to your GitHub account; mirror commits are
#                   authored with it so GitHub counts them
# more emails       other emails linked to your GitHub account (commits made
#                   with any of these in GitHub-hosted repos are skipped,
#                   because GitHub counts them already)
set -eu

token=${COMMIT_ACTIVITY_SYNC_TOKEN:-}
if [ "${1:-}" = --token ]; then
  token=${2:-}
  shift 2 || true
fi

[ $# -ge 2 ] || { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
url=$1
email=$2
shift
emails=$*

case "$url$emails" in *"'"*) echo "error: arguments must not contain single quotes" >&2; exit 2 ;; esac

# A token only works over https, so turn an ssh address into its https form.
if [ -n "$token" ]; then
  case "$url" in
    ssh://git@*) url=https://${url#ssh://git@} ;;
    git@*:*) url=${url#git@} && url=https://${url%%:*}/${url#*:} ;;
  esac
fi

SRC=$(cd "$(dirname "$0")" && pwd)
STATE=${COMMIT_ACTIVITY_SYNC_HOME:-$HOME/.commit-activity-sync}

current=$(git config --global core.hooksPath || true)
if [ -n "$current" ] && [ "$current" != "$STATE/hooks" ]; then
  echo "error: a global core.hooksPath is already set: $current" >&2
  echo "Remove it (git config --global --unset core.hooksPath) or merge the two by hand, then re-run." >&2
  exit 1
fi

mkdir -p "$STATE/hooks" "$STATE/lib"
cp "$SRC/lib/record.sh" "$STATE/lib/record.sh"
cp "$SRC/hooks/_forward" "$SRC/hooks/post-commit" "$STATE/hooks/"
chmod +x "$STATE/hooks/_forward" "$STATE/hooks/post-commit" "$STATE/lib/record.sh"

# Every hook git might look for here forwards to the repo's own hook.
# (reference-transaction is left out on purpose: it would run on every ref
# update in every repo.)
for name in applypatch-msg pre-applypatch post-applypatch pre-commit \
  pre-merge-commit prepare-commit-msg commit-msg pre-rebase post-checkout \
  post-merge pre-push post-rewrite pre-auto-gc post-index-change \
  sendemail-validate push-to-checkout pre-receive update proc-receive \
  post-receive post-update _forward-post-commit; do
  ln -sf _forward "$STATE/hooks/$name"
done

# The token lives in its own private file. Only the mirror clone is told to
# use it, through a credential helper that replaces any other helper there.
helper="!f() { test \"\$1\" = get && printf 'username=x-access-token\\npassword=%s\\n' \"\$(cat \"$STATE/token\")\"; }; f"
if [ -n "$token" ]; then
  (umask 077 && printf '%s\n' "$token" >"$STATE/token")
  chmod 600 "$STATE/token"
fi

if [ ! -d "$STATE/mirror/.git" ]; then
  if [ -n "$token" ]; then
    git -c core.hooksPath=/dev/null -c credential.helper= -c credential.helper="$helper" \
      clone -q "$url" "$STATE/mirror"
  else
    git -c core.hooksPath=/dev/null clone -q "$url" "$STATE/mirror"
  fi
fi
if [ -n "$token" ]; then
  git -C "$STATE/mirror" remote set-url origin "$url"
  git -C "$STATE/mirror" config --local --replace-all credential.helper ""
  git -C "$STATE/mirror" config --local --add credential.helper "$helper"
fi
branch=$(git -C "$STATE/mirror" symbolic-ref --short HEAD)

salt=$(sed -n "s/^SALT='\(.*\)'$/\1/p" "$STATE/config" 2>/dev/null || true)
[ -n "$salt" ] || salt=$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')
name=$(git config --global user.name || echo commit-activity-sync)
case "$name" in *"'"*) name=commit-activity-sync ;; esac

umask 077
cat >"$STATE/config" <<EOF
MIRROR_NAME='$name'
MIRROR_EMAIL='$email'
MIRROR_BRANCH='$branch'
GITHUB_LINKED_EMAILS='$emails'
SALT='$salt'
EOF

git config --global core.hooksPath "$STATE/hooks"

echo "Installed. Commits on this machine are now mirrored to $url as empty 'activity' commits by $email."
