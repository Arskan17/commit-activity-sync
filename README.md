# commit-activity-sync

Show the commits you make anywhere (any machine, any git host) on your GitHub contribution graph, without publishing anything about them.

A global git `post-commit` hook records each commit as an **empty commit** with the same timestamp in a private "mirror" repo on your GitHub account. Nothing else leaves the machine.

## What is and is not mirrored

| Mirrored | Never mirrored |
|---|---|
| The commit's author date and time zone | Code, diffs, file names |
| | Commit message (always replaced by `activity`) |
| | Repo name, path, remote URL, branch |
| | The email you committed with |

Local state lives in `~/.commit-activity-sync/`. The `seen` file there holds salted hashes only and is never pushed.

## Setup

1. Create a **private** repo on GitHub to act as the mirror, for example `activity-mirror`. It can be empty.
2. On GitHub, open Settings → Profile → Contributions and turn on **Include private contributions on my profile**.
3. On each machine:

   ```sh
   git clone git@github.com:Arskan17/commit-activity-sync.git
   sh commit-activity-sync/install.sh [--token <access-token>] git@github.com:<you>/activity-mirror.git <github-email> [more-github-emails...]
   ```

   - `<github-email>` must be linked to your GitHub account (your `…@users.noreply.github.com` address works). Mirror commits are authored with it.
   - List any further emails linked to your GitHub account after it; see "What is skipped".

The clone can be deleted afterwards; the installer copies what it needs. Re-running the installer is safe.

The machine needs push access to the mirror without a prompt, because pushing happens in the background. Either rely on an SSH key or credential helper already on the machine, or pass an access token.

### Using an access token

```sh
sh commit-activity-sync/install.sh --token <access-token> git@github.com:<you>/activity-mirror.git <github-email>
```

- Use a fine-grained token limited to the mirror repo, with **Contents: Read and write** and nothing else.
- The token is stored in `~/.commit-activity-sync/token`, readable only by you, and is used for the mirror clone only. It is not written to any git config and your other repos never see it.
- An SSH-style mirror address is switched to its `https://` form, because tokens only work over HTTPS.
- To keep the token out of your shell history, pass it as `COMMIT_ACTIVITY_SYNC_TOKEN=<access-token>` in the environment instead of `--token`.
- To replace an expired token, re-run the installer with the new one.

## How it behaves

- Works for commits from the terminal, IDE git clients and coding agents, in every repo on the machine.
- Your commit is never slowed down or blocked: the hook appends one line to a local queue and a background process does the rest.
- Offline commits are kept in the local mirror clone and pushed after the next commit made while online.
- Several machines can push to the same mirror; a machine that is behind rebases its empty commits and retries.

### What is skipped

- **Amends, rebases and cherry-picks.** They keep the original author date, so they are recognised and not counted again.
- **Commits GitHub already counts:** commits in a repo with a `github.com` remote, made with one of the emails you passed to the installer.

### Your existing hooks keep working

A global `core.hooksPath` makes git ignore each repo's `.git/hooks`. To undo that side effect, every hook in the global folder forwards to the repo's own hook of the same name, with the same arguments and stdin.

## Limits

- **Repos with their own `core.hooksPath`** (Husky and similar) bypass the global hook. Add this line to that repo's `post-commit` hook (for Husky: `.husky/post-commit`):

  ```sh
  sh ~/.commit-activity-sync/lib/record.sh
  ```

- Two commits in the same repo within the same second, by the same author, count once.
- `git commit --amend --reset-author` counts as a new commit, because it changes the author date.
- Commits made before installation are not mirrored.
- Exact commit times are mirrored, not just the day. Keep the mirror private if that matters.
- If a global `core.hooksPath` is already set, the installer stops rather than replace it.
- A repo's `reference-transaction` hook is not forwarded.

## Uninstall

```sh
sh uninstall.sh           # remove the global hook, keep local state
sh uninstall.sh --purge   # also delete ~/.commit-activity-sync
```

## Tests

```sh
sh tests/run.sh
```

The tests use throwaway home directories and a local bare repo as the mirror; they do not touch your git config or the network.
