#!/bin/sh
# End-to-end tests. Each test gets a fresh fake HOME ("machine") and a local
# bare repo standing in for the private GitHub mirror.
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

EMPTY_TREE=4b825dc642cb6eb9a060e54bf8d69288fbee4904
LINKED=me@example.com
TOKEN=github_pat_TESTTOKEN123
URL=https://github.com/acct/mirror.git
passed=0
failed=0

export GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_CONFIG_GLOBAL \
  GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_AUTHOR_DATE \
  GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL GIT_COMMITTER_DATE 2>/dev/null

check() { # check <label> <expected> <actual>
  if [ "$2" = "$3" ]; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    printf 'FAIL [%s] %s\n  expected: %s\n  actual:   %s\n' "$CASE" "$1" "$2" "$3"
  fi
}

machine() { # machine <name>: switch to (and create if needed) a fake HOME
  HOME=$T/$1
  export HOME
  if [ ! -d "$HOME" ]; then
    mkdir -p "$HOME"
    git config --global user.name Dev
    git config --global user.email dev@work.example
    git config --global init.defaultBranch main
    # stand-in for GitHub: the mirror address resolves to the local bare repo
    git config --global url."$T/".insteadOf https://github.com/acct/
  fi
  STATE=$HOME/.commit-activity-sync
}

install() { sh "$ROOT/install.sh" --token "$TOKEN" "$URL" "$LINKED" >/dev/null 2>&1; }

offered_password() { # offered_password <host> <path>: what git would send there
  printf 'protocol=https\nhost=%s\npath=%s\n\n' "$1" "$2" |
    GIT_TERMINAL_PROMPT=0 git -C "$STATE/mirror" credential fill 2>/dev/null | grep '^password='
}

begin() { # begin <case name>: fresh mirror + one installed machine
  CASE=$1
  T=$TMP/$1
  mkdir -p "$T"
  BARE=$T/mirror.git
  git init -q --bare -b main "$BARE"
  machine a
  install
}

settle() { # wait for the background worker to finish
  n=0
  while [ -e "$STATE/queue" ] || [ -e "$STATE/queue.work" ] || [ -d "$STATE/lock" ]; do
    n=$((n + 1))
    [ "$n" -gt 150 ] && { echo "settle timed out in $CASE"; return 1; }
    sleep 0.1
  done
}

repo() { # repo <name>: create a scratch work repo and cd into it
  mkdir -p "$T/$1"
  cd "$T/$1" || exit 1
  git init -q
}

commit() { # commit <file> [git commit args...]
  f=$1
  shift
  echo "secret content $f" >"$f"
  git add "$f"
  git commit -q -m "secret message $f" "$@"
}

remote_count() { git --git-dir="$BARE" rev-list --count main 2>/dev/null || echo 0; }
local_count() { git -C "$STATE/mirror" rev-list --count HEAD 2>/dev/null || echo 0; }

# ---------------------------------------------------------------------------

begin mirrors_commit
repo work
GIT_AUTHOR_DATE='2024-03-05T10:11:12+02:00' commit a.txt
settle
check "one commit reaches the mirror" 1 "$(remote_count)"
check "author date is preserved" 2024-03-05T10:11:12+02:00 "$(git --git-dir="$BARE" log -1 --format=%aI main 2>&1)"
check "message is fixed" activity "$(git --git-dir="$BARE" log -1 --format=%B main 2>&1 | tr -d '\n')"
check "tree is empty" "$EMPTY_TREE" "$(git --git-dir="$BARE" log -1 --format=%T main 2>&1)"
check "author is the linked email" "$LINKED" "$(git --git-dir="$BARE" log -1 --format=%ae main 2>&1)"
check "committer is the linked email" "$LINKED" "$(git --git-dir="$BARE" log -1 --format=%ce main 2>&1)"
check "no source content in mirror history" 0 "$(git --git-dir="$BARE" log --all -p --format=fuller 2>/dev/null | grep -c -e secret -e a.txt -e dev@work)"
check "no repo path in local state" 0 "$(cat "$STATE/seen" "$STATE/config" 2>/dev/null | grep -c work)"

begin amend_not_counted
repo work
commit a.txt
settle
commit b.txt --amend
settle
check "amend adds nothing" 1 "$(remote_count)"

begin rebase_not_counted
repo work
commit a.txt
git checkout -q -b feature
GIT_AUTHOR_DATE='2024-01-01T08:00:00+00:00' commit b.txt
GIT_AUTHOR_DATE='2024-01-02T08:00:00+00:00' commit c.txt
git checkout -q main
GIT_AUTHOR_DATE='2024-01-03T08:00:00+00:00' commit d.txt
settle
check "four real commits" 4 "$(remote_count)"
git checkout -q feature
git rebase -q main >/dev/null 2>&1
settle
check "rebase adds nothing" 4 "$(remote_count)"

begin rapid_commits_each_counted_once
repo work
i=0
while [ "$i" -lt 12 ]; do
  i=$((i + 1))
  GIT_AUTHOR_DATE="2024-04-01T08:00:$((i + 10))+00:00" commit "f$i.txt"
done
settle
check "twelve commits, twelve mirror commits" 12 "$(remote_count)"

begin stale_lock_is_recovered
mkdir "$STATE/lock"
echo 999999 >"$STATE/lock/pid" # no such process
repo work
commit a.txt
settle
check "recorded despite a dead worker's lock" 1 "$(remote_count)"

begin same_second_two_repos
repo one
GIT_AUTHOR_DATE='2024-05-05T05:05:05+00:00' commit a.txt
repo two
GIT_AUTHOR_DATE='2024-05-05T05:05:05+00:00' commit a.txt
settle
check "both repos count" 2 "$(remote_count)"

begin github_linked_email_skipped
repo work
git remote add origin git@github.com:someone/something.git
commit a.txt --author="Me <ME@example.com>"
settle
check "already counted by GitHub" 0 "$(remote_count)"

begin github_unlinked_email_recorded
repo work
git remote add origin https://github.com/someone/something.git
commit a.txt
settle
check "work email on GitHub still recorded" 1 "$(remote_count)"

begin repo_pre_commit_still_blocks
repo work
printf '#!/bin/sh\nexit 1\n' >.git/hooks/pre-commit
chmod +x .git/hooks/pre-commit
commit a.txt 2>/dev/null
check "commit was rejected" 0 "$(git rev-list --count --all)"

begin repo_post_commit_still_runs
repo work
printf '#!/bin/sh\ntouch "%s"\n' "$T/ran" >.git/hooks/post-commit
chmod +x .git/hooks/post-commit
commit a.txt
settle
check "repo hook ran" yes "$([ -e "$T/ran" ] && echo yes || echo no)"
check "activity still recorded" 1 "$(remote_count)"

begin hook_args_and_stdin_forwarded
repo work
printf '#!/bin/sh\necho "$1" >"%s"\n' "$T/args" >.git/hooks/commit-msg
chmod +x .git/hooks/commit-msg
commit a.txt
check "commit-msg got its argument" .git/COMMIT_EDITMSG "$(cat "$T/args" 2>/dev/null)"

begin signing_config_does_not_break_mirror
git config --global commit.gpgsign true
git config --global gpg.program false
repo work
commit a.txt --no-gpg-sign
settle
check "mirror commit made unsigned" 1 "$(remote_count)"

begin inherited_identity_env_ignored
repo work
GIT_AUTHOR_NAME=Agent GIT_AUTHOR_EMAIL=agent@work.example \
  GIT_COMMITTER_NAME=Agent GIT_COMMITTER_EMAIL=agent@work.example commit a.txt
settle
check "mirror author" "$LINKED" "$(git --git-dir="$BARE" log -1 --format=%ae main 2>&1)"
check "mirror committer" "$LINKED" "$(git --git-dir="$BARE" log -1 --format=%ce main 2>&1)"

begin offline_then_online
repo work
git -C "$STATE/mirror" remote set-url origin "$T/nowhere.git"
GIT_AUTHOR_DATE='2024-06-01T08:00:00+00:00' commit a.txt
settle
check "kept locally while offline" 1 "$(local_count)"
check "nothing pushed while offline" 0 "$(remote_count)"
git -C "$STATE/mirror" remote set-url origin "$BARE"
GIT_AUTHOR_DATE='2024-06-02T08:00:00+00:00' commit b.txt
settle
check "both pushed once back online" 2 "$(remote_count)"

begin two_machines
repo work-a
git -C "$STATE/mirror" remote set-url origin "$T/nowhere.git"
GIT_AUTHOR_DATE='2024-02-01T08:00:00+00:00' commit a.txt
settle
machine b
install
repo work-b
GIT_AUTHOR_DATE='2024-02-02T08:00:00+00:00' commit a.txt
settle
check "machine b pushed" 1 "$(remote_count)"
machine a
git -C "$STATE/mirror" remote set-url origin "$BARE"
cd "$T/work-a" || exit 1
GIT_AUTHOR_DATE='2024-02-03T08:00:00+00:00' commit b.txt
settle
check "all three land" 3 "$(remote_count)"
check "dates survive the rebase" "2024-02-01 2024-02-02 2024-02-03" \
  "$(git --git-dir="$BARE" log --format=%as main | sort | tr '\n' ' ' | sed 's/ $//')"
check "trees still empty" "$EMPTY_TREE" "$(git --git-dir="$BARE" log --format=%T main | sort -u)"

begin mirror_with_existing_history
# a GitHub repo created with a README is not empty
machine seed
git clone -q "$BARE" "$T/seedclone" 2>/dev/null
( cd "$T/seedclone" && echo hi >README.md && git add README.md && git commit -q -m init && git push -q origin HEAD:main ) >/dev/null 2>&1
machine c
install
repo work
commit a.txt
settle
check "added on top of existing history" 2 "$(remote_count)"

begin token_is_stored_privately
check "token file is private" 600 "$(stat -f %Lp "$STATE/token" 2>/dev/null || stat -c %a "$STATE/token" 2>/dev/null)"
check "token not in config files" 0 "$(cat "$STATE/config" "$STATE/mirror/.git/config" "$HOME/.gitconfig" | grep -c "$TOKEN")"
repo work
commit a.txt
settle
check "token not in mirror history" 0 "$(git --git-dir="$BARE" log --all --format=fuller | grep -c github_pat)"

begin token_only_offered_for_the_mirror_repo
check "offered for the mirror repo" "password=$TOKEN" "$(offered_password github.com acct/mirror.git)"
check "not offered for another repo" "" "$(offered_password github.com acct/other.git)"
check "not offered for another owner" "" "$(offered_password github.com someone/mirror.git)"
check "not offered for another host" "" "$(offered_password gitlab.com acct/mirror.git)"

begin token_ready_before_first_clone
# the first clone is the first thing that needs the token, so git must already
# be offered it at that moment; a wrapper around git checks exactly then
machine first
real_git=$(command -v git)
mkdir "$T/bin"
cat >"$T/bin/git" <<WRAPPER
#!/bin/sh
case " \$* " in *" clone "*)
  printf 'protocol=https\nhost=github.com\npath=acct/mirror.git\n\n' |
    sh "\$HOME/.commit-activity-sync/lib/credential.sh" get >"$T/at-clone" 2>&1 ;;
esac
exec "$real_git" "\$@"
WRAPPER
chmod +x "$T/bin/git"
PATH="$T/bin:$PATH" sh "$ROOT/install.sh" --token "$TOKEN" "$URL" "$LINKED" >/dev/null 2>&1
check "token offered at clone time" "password=$TOKEN" "$(grep '^password=' "$T/at-clone" 2>/dev/null)"

begin token_from_environment
machine env
COMMIT_ACTIVITY_SYNC_TOKEN=github_pat_FROMENV sh "$ROOT/install.sh" "$URL" "$LINKED" >/dev/null 2>&1
check "token stored from env" github_pat_FROMENV "$(cat "$STATE/token" 2>/dev/null)"

begin ssh_address_becomes_https
machine ssh
sh "$ROOT/install.sh" --token "$TOKEN" git@github.com:acct/mirror.git "$LINKED" >/dev/null 2>&1
check "install succeeds" 0 "$?"
check "origin uses https" "$URL" "$(git -C "$STATE/mirror" config remote.origin.url)"

begin reinstall_replaces_token
sh "$ROOT/install.sh" --token github_pat_ROTATED "$URL" "$LINKED" >/dev/null 2>&1
check "new token is offered" password=github_pat_ROTATED "$(offered_password github.com acct/mirror.git)"

begin install_requires_a_token
machine none
sh "$ROOT/install.sh" "$URL" "$LINKED" >/dev/null 2>&1
check "refused without a token" 2 "$?"
check "nothing installed" "" "$(git config --global core.hooksPath)"

begin install_requires_a_fine_grained_token
machine classic
sh "$ROOT/install.sh" --token ghp_classicTokenValue "$URL" "$LINKED" >/dev/null 2>&1
check "classic token refused" 2 "$?"
check "nothing installed" "" "$(git config --global core.hooksPath)"
check "refused token not kept" no "$([ -e "$STATE/token" ] && echo yes || echo no)"

begin install_requires_a_github_repo
machine other
sh "$ROOT/install.sh" --token "$TOKEN" https://gitlab.com/acct/mirror.git "$LINKED" >/dev/null 2>&1
check "other host refused" 2 "$?"
sh "$ROOT/install.sh" --token "$TOKEN" "$BARE" "$LINKED" >/dev/null 2>&1
check "local path refused" 2 "$?"
sh "$ROOT/install.sh" --token "$TOKEN" https://github.com/acct "$LINKED" >/dev/null 2>&1
check "address without a repo refused" 2 "$?"
check "nothing installed" "" "$(git config --global core.hooksPath)"

begin install_refuses_foreign_hookspath
machine fresh
git config --global core.hooksPath /somewhere/else
install
check "install exits non-zero" 1 "$?"
check "hooksPath untouched" /somewhere/else "$(git config --global core.hooksPath)"

begin install_is_idempotent
salt=$(grep SALT "$STATE/config")
install
check "second install succeeds" 0 "$?"
check "salt kept" "$salt" "$(grep SALT "$STATE/config")"

begin uninstall
sh "$ROOT/uninstall.sh" >/dev/null 2>&1
check "hooksPath removed" "" "$(git config --global core.hooksPath)"
check "state kept by default" yes "$([ -d "$STATE" ] && echo yes || echo no)"
repo work
commit a.txt
check "no longer recorded" 0 "$(remote_count)"
install
sh "$ROOT/uninstall.sh" --purge >/dev/null 2>&1
check "purge removes state" no "$([ -d "$STATE" ] && echo yes || echo no)"

# ---------------------------------------------------------------------------

echo "passed: $passed  failed: $failed"
[ "$failed" -eq 0 ]
