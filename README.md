# gsl-tools

Small command-line tools for Graystone Labs. `make install` links every executable in `bin/` into `~/.local/bin`.

- `gsl-rebase [--cwd DIR] [--auto-cleanup] [--dry-run]` fetches checkouts at and below a directory, rebases eligible clean feature branches onto their tracked remote's latest `main`, and pushes the exact tracked branch with an explicit force-with-lease. It skips dirty or active checkouts, branches without an unambiguous same-named upstream, protected/default branches, and branches whose remote tip is not already in local history. A conflict is resolved only by a matching recorded `rerere` resolution; otherwise the rebase is aborted. Set repeatable `gsl.protectedBranch` Git config values to shell-style branch patterns for additional protected branches.
- `gsl-tidy [--cwd DIR] [--auto-cleanup] [--dry-run]` does the housekeeping around that: it removes linked worktrees that are clean and whose branch is merged into the default branch, prunes worktree registrations whose directory is gone, and then runs `gsl-rebase`. Worktrees that are dirty, locked, detached, or unmerged stay. So does a branch that is only an ancestor of the default branch, because Git cannot tell a fresh branch from a fast-forward merge; only a real merge commit or a merged pull request counts as proof. Merged means Git ancestry or, with an authenticated `gh`, a merged GitHub.com pull request for the exact branch tip, so squash merges are recognized.

- `gsl-install-commit-msg-hook [--cwd DIR] [--dry-run]` installs a per-repository `commit-msg` hook that runs the repository-local Commitlint config. Run it only when policy files and dependencies are present in every linked worktree; it refuses incomplete worktrees, custom hook paths, and unmanaged hooks.

- `gsl-sync [--cwd DIR] [--dry-run] [--enable-policy-sync] [--enable-hook-installation] [--enable-ruleset]` selects policy synchronization, local hook installation, and GitHub ruleset activation independently. Combine action flags to run only those selected actions in policy, hook, ruleset order; with no action flags, `gsl-sync` opens the interactive menu.

The cleanup tools ask before deleting when a terminal is available, report only when there is none, and delete without asking only with `--auto-cleanup`. Eligible rebases and leased pushes run without approval. `--dry-run` fetches and reports but does not rebase, push, or delete.

## Commit policy setup

Set up the target repository with exact `@commitlint/cli` and `@commitlint/config-conventional` dev dependencies, a `"lint:commits": "commitlint"` package script, and a committed npm or pnpm lockfile. For pnpm, pin `packageManager` in `package.json`. The generated workflow uses the declared package manager and runs `test:commits` if the target defines it.

Run `gsl-sync --cwd /path/to/repo --dry-run` and use [gum](https://github.com/charmbracelet/gum) to select steps. Use `--enable-policy-sync` or `--enable-hook-installation` to select either local action without the menu, or combine them with `--enable-ruleset`. The tool runs only selected actions and does not select prerequisite actions for you. With no action flags, the interactive menu remains available; without a terminal, pass at least one action flag. The workflow uses the local `origin/HEAD` unless you specify `--branch`. Use `--config-only` to refresh the policy without replacing a repo-specific workflow. Use `--replace` only after reviewing differences. These options require policy synchronization to be selected. The tool preserves local changes and refuses to replace untracked files or write through symlinks. Resolve competing Commitlint configs before syncing. Install dependencies in every linked worktree before installing the hook.

Use `gsl-sync --cwd /path/to/repo --enable-policy-sync --enable-hook-installation --enable-ruleset` to run all three actions in order. Add `--dry-run` to preview without writes. If the GitHub step fails, completed local steps stay in place.

Use `gsl-sync --cwd /path/to/repo --enable-ruleset` to activate the ruleset without local changes. This requires an authenticated `gh` CLI with repository administration access and ruleset support on the repository's GitHub plan. The `origin` fetch and push URLs must identify the same GitHub.com repo. The workflow must be active on GitHub, and GitHub must link a passing `commit-messages` run from the last seven days to a pull request targeting the default branch. If the run is no longer linked, run the check on an open pull request. The command activates a matching imported ruleset or creates it if absent. It does not replace customized or inherited rulesets.

For manual setup, import [the disabled ruleset JSON](templates/commit-messages-ruleset.json) under **Settings → Rules → Rulesets**, then enable it when the check is ready. It does not grant a Dependabot bypass.

## Tests

Shared Git helpers live in `lib/gsl-git.sh`. Run `npm ci --ignore-scripts` and `npm run test:commits` for the Commitlint policy and stamp tool. Run `make test` for the shell tool regression suites. CI uses the same target.
