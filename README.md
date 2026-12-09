# gsl-tools

Small command-line tools for Graystone Labs. `./setup.sh` links every executable in `bin/` into `~/.local/bin`.

- `gsl-rebase [--cwd DIR] [--auto-cleanup] [--dry-run]` fetches and prunes every Git checkout at and below a directory, rebases each clean checkout onto its upstream, and deletes verified merged local and remote branches.
- `gsl-tidy [--cwd DIR] [--auto-cleanup] [--dry-run]` does the housekeeping around that: it removes linked worktrees that are clean and whose branch is merged into the default branch, prunes worktree registrations whose directory is gone, and then runs `gsl-rebase`. Worktrees that are dirty, locked, detached, or unmerged stay. So does a branch that is only an ancestor of the default branch, because Git cannot tell a fresh branch from a fast-forward merge; only a real merge commit or a merged pull request counts as proof. Merged means Git ancestry or, with an authenticated `gh`, a merged GitHub.com pull request for the exact branch tip, so squash merges are recognized.

- `gsl-install-commit-msg-hook [--cwd DIR] [--dry-run]` installs a per-repository `commit-msg` hook that runs the repository-local Commitlint config. Run it only when policy files and dependencies are present in every linked worktree; it refuses incomplete worktrees, custom hook paths, and unmanaged hooks.

The cleanup tools ask before deleting when a terminal is available, report only when there is none, and delete without asking only with `--auto-cleanup`. `--dry-run` changes nothing.

Shared Git helpers live in `lib/gsl-git.sh`. Run `tests/gsl-tidy.test.sh` and `tests/gsl-commit-msg-hook.test.sh` to test the tools on disposable repositories.
