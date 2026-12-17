#!/bin/sh
# Per-machine setup. Run once on every machine:
#
#   sh install.sh --token <fine-grained-token> <github-repo> <github-email> [more-github-emails...]
#
# --token        required: a GitHub fine-grained personal access token
#                (github_pat_...) limited to the mirror repo, with
#                "Contents: Read and write". It can also be given as
#                COMMIT_ACTIVITY_SYNC_TOKEN in the environment, which keeps it
#                out of your shell history.
# <github-repo>  your private mirror repo on github.com (create it first),
#                e.g. https://github.com/you/activity-mirror
# <github-email> an email linked to your GitHub account; mirror commits are
#                authored with it so GitHub counts them
# more emails    other emails linked to your GitHub account (commits made
#                with any of these in GitHub-hosted repos are skipped,
#                because GitHub counts them already)
set -eu

usage() { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//' >&2; }
refuse() { echo "error: $1" >&2; exit 2; }

token=${COMMIT_ACTIVITY_SYNC_TOKEN:-}
if [ "${1:-}" = --token ]; then
  token=${2:-}
  shift 2 || true
fi

[ $# -ge 2 ] || { usage; exit 2; }
url=$1
email=$2
shift
emails=$*

case "$emails" in *"'"*) refuse "emails must not contain single quotes" ;; esac

# Only a fine-grained token is accepted: unlike a classic token or an SSH key,
# it can be limited to the one mirror repo.
case "$token" in
  github_pat_?*) ;;
  '') usage; refuse "a fine-grained access token is required (--token github_pat_...)" ;;
  *) refuse "not a fine-grained token: it must start with github_pat_ (classic ghp_ tokens are not accepted)" ;;
esac

# Only one specific repo on github.com is accepted as the mirror.
case "$url" in
  https://github.com/*) repo=${url#https://github.com/} ;;
  ssh://git@github.com/*) repo=${url#ssh://git@github.com/} ;;
  git@github.com:*) repo=${url#git@github.com:} ;;
  *) refuse "the mirror must be a repo on github.com, e.g. https://github.com/you/activity-mirror" ;;
esac
repo=${repo%/}
repo=${repo%.git}
case "$repo" in
  */*/* | /* | */ | *[!A-Za-z0-9._/-]*) refuse "not a GitHub repo address: $url" ;;
  */*) ;;
  *) refuse "not a GitHub repo address (expected owner/repo): $url" ;;
esac
url=https://github.com/$repo.git # tokens only work over https

SRC=$(cd "$(dirname "$0")" && pwd)
STATE=${COMMIT_ACTIVITY_SYNC_HOME:-$HOME/.commit-activity-sync}

current=$(git config --global core.hooksPath || true)
if [ -n "$current" ] && [ "$current" != "$STATE/hooks" ]; then
  echo "error: a global core.hooksPath is already set: $current" >&2
  echo "Remove it (git config --global --unset core.hooksPath) or merge the two by hand, then re-run." >&2
  exit 1
fi

mkdir -p "$STATE/hooks" "$STATE/lib"
cp "$SRC/lib/record.sh" "$SRC/lib/credential.sh" "$STATE/lib/"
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

salt=$(sed -n "s/^SALT='\(.*\)'$/\1/p" "$STATE/config" 2>/dev/null || true)
[ -n "$salt" ] || salt=$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')
name=$(git config --global user.name || echo commit-activity-sync)
case "$name" in *"'"*) name=commit-activity-sync ;; esac

write_config() { # write_config <mirror branch>
  (umask 077 && cat >"$STATE/config" <<EOF
MIRROR_NAME='$name'
MIRROR_EMAIL='$email'
MIRROR_BRANCH='$1'
MIRROR_REPO='$repo'
GITHUB_LINKED_EMAILS='$emails'
SALT='$salt'
EOF
  )
}

# The token lives in its own private file. Only the mirror clone is told to
# use it, through a helper that answers for the mirror repo's address alone
# and replaces any other credential helper there. The helper reads the config,
# so both must be in place before the first clone.
(umask 077 && printf '%s\n' "$token" >"$STATE/token")
chmod 600 "$STATE/token"
write_config main
helper="!sh '$STATE/lib/credential.sh'"

if [ ! -d "$STATE/mirror/.git" ]; then
  git -c core.hooksPath=/dev/null -c credential.useHttpPath=true \
    -c credential.helper= -c credential.helper="$helper" clone -q "$url" "$STATE/mirror"
fi
git -C "$STATE/mirror" remote set-url origin "$url"
git -C "$STATE/mirror" config --local credential.useHttpPath true
git -C "$STATE/mirror" config --local --replace-all credential.helper ""
git -C "$STATE/mirror" config --local --add credential.helper "$helper"
write_config "$(git -C "$STATE/mirror" symbolic-ref --short HEAD)"

git config --global core.hooksPath "$STATE/hooks"

echo "Installed. Commits on this machine are now mirrored to $url as empty 'activity' commits by $email."
