# gsl-tools

Small command-line tools for Graystone Labs. `./setup.sh` links every executable in `bin/` into `~/.local/bin`.

- `gsl-rebase [--cwd DIR] [--auto-cleanup] [--dry-run]` fetches and prunes every Git checkout at and below a directory, rebases each clean checkout onto its upstream, and deletes verified merged local and remote branches.
- `gsl-tidy [--cwd DIR] [--auto-cleanup] [--dry-run]` does the housekeeping around that: it removes linked worktrees that are clean and whose branch is merged into the default branch, prunes worktree registrations whose directory is gone, and then runs `gsl-rebase`. Worktrees that are dirty, locked, detached, or unmerged stay. So does a branch that is only an ancestor of the default branch, because Git cannot tell a fresh branch from a fast-forward merge; only a real merge commit or a merged pull request counts as proof. Merged means Git ancestry or, with an authenticated `gh`, a merged GitHub.com pull request for the exact branch tip, so squash merges are recognized.

- `gsl-install-commit-msg-hook [--cwd DIR] [--dry-run]` installs a per-repository `commit-msg` hook that runs the repository-local Commitlint config. Run it only when policy files and dependencies are present in every linked worktree; it refuses incomplete worktrees, custom hook paths, and unmanaged hooks.

- `gsl-sync-commit-policy [--cwd DIR] [--branch BRANCH] [--config-only] [--dry-run] [--replace] [--install-hook]` copies the canonical Commitlint config and renders the commit-message workflow for the target repository. It uses the local `origin/HEAD` unless you specify `--branch`. It does not change GitHub settings.

The cleanup tools ask before deleting when a terminal is available, report only when there is none, and delete without asking only with `--auto-cleanup`. `--dry-run` changes nothing.

## Commit policy setup

Set up the target repository with exact `@commitlint/cli` and `@commitlint/config-conventional` dev dependencies, a `"lint:commits": "commitlint"` package script, and a committed npm or pnpm lockfile. For pnpm, pin `packageManager` in `package.json`. The generated workflow uses the declared package manager and runs `test:commits` if the target defines it.

Run `gsl-sync-commit-policy --cwd /path/to/repo --dry-run` first. Omit `--dry-run` to write the files. For repos with an existing workflow, use `--config-only` to refresh just the policy. Use `--replace` only after reviewing differences. The tool preserves local changes and refuses to replace untracked files or write through symlinks. Resolve competing Commitlint configs before stamping. Install the hook with `--install-hook` or run `gsl-install-commit-msg-hook` separately after installing dependencies in every linked worktree.

To require the check, import [the ruleset JSON](templates/commit-messages-ruleset.json) under **Settings → Rules → Rulesets** where GitHub supports it. The template is disabled on import. Confirm that GitHub Actions has reported `commit-messages` on a pull request targeting the default branch, then review and enable the ruleset. It does not grant a Dependabot bypass.

## Tests

Shared Git helpers live in `lib/gsl-git.sh`. Run `npm ci --ignore-scripts` and `npm run test:commits` for the Commitlint policy and stamp tool. Run `tests/gsl-tidy.test.sh` and `tests/gsl-commit-msg-hook.test.sh` for the shell tools.
