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
2. Create a **fine-grained personal access token** (GitHub → Settings → Developer settings → Fine-grained tokens):
   - Repository access: **Only select repositories** → the mirror repo.
   - Permissions: **Contents: Read and write**. Nothing else.
3. On GitHub, open Settings → Profile → Contributions and turn on **Include private contributions on my profile**.
4. On each machine:

   ```sh
   git clone git@github.com:Arskan17/commit-activity-sync.git
   sh commit-activity-sync/install.sh --token <github_pat_...> https://github.com/<you>/activity-mirror <github-email> [more-github-emails...]
   ```

   - `<github-email>` must be linked to your GitHub account (your `…@users.noreply.github.com` address works). Mirror commits are authored with it.
   - List any further emails linked to your GitHub account after it; see "What is skipped".

The clone can be deleted afterwards; the installer copies what it needs. Re-running the installer is safe, and is how you replace an expired token.

### What the installer accepts

The installer refuses anything else, and installs nothing when it refuses:

- **A fine-grained token only.** It must start with `github_pat_`. Classic tokens (`ghp_…`) are rejected, and there is no SSH-key or credential-helper fallback, because neither can be limited to one repo.
- **One repo on github.com only.** The mirror must be given as `https://github.com/<owner>/<repo>` (the `git@github.com:<owner>/<repo>` form is accepted and converted). Other hosts and local paths are rejected.

### How the token is handled

- It is stored in `~/.commit-activity-sync/token`, readable only by you, and is not written to any git config.
- Only the mirror clone uses it, and only for the mirror repo's exact address. Git is not offered the token for any other repo or host, and your other repos never see it.
- To keep it out of your shell history, pass it as `COMMIT_ACTIVITY_SYNC_TOKEN=<github_pat_...>` in the environment instead of `--token`.
- The installer cannot check how the token is scoped on GitHub's side; limiting it to the mirror repo in step 2 is up to you.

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
