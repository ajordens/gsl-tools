# gsl-rebase and gsl-tidy decomposition plan

This plan defines behavior-preserving source seams for a later refactor. It does not authorize or include production source decomposition in GSL-63. Preserve command-line flags, output and exit contracts, force-with-lease behavior, dirty-update recovery, merge-proof revalidation, conservative cleanup, and worktree rollback.

## Proposed `bin/gsl-rebase` seams

| Module seam | Inputs | Outputs | Boundary |
| --- | --- | --- | --- |
| CLI and scan coordinator (`bin/gsl-rebase`) | Arguments, environment, scan directory | Existing stdout/stderr, exit status, ordered checkout operations | Keep argument parsing, Git environment clearing, discovery, and final aggregation in the coordinator. |
| Remote snapshot and merge evidence (`lib/gsl-git.sh`, or a focused replacement) | Repository, remote configuration, branch name and exact tip | Remote/default/base/fetch/push snapshot; ancestry or exact merged-PR evidence; success, skip, or error status | Keep remote resolution, exact-tip proof, and snapshot revalidation together so a stale lookup cannot authorize a later action. |
| Checkout eligibility and update dispatch | Checkout path, branch/tip, worktree lock state, remote snapshot, dirty policy | Skip reason or a typed update outcome and status | Keep identity, operation, lock, protected-branch, and local-versus-remote divergence checks before any mutation. |
| Dirty update transaction (`lib/gsl-rebase-dirty.sh`) | One eligible dirty checkout, expected branch/tip, target base, stash policy | Updated local checkout, unchanged checkout, or a recovery record with exact stash identity | Keep snapshot capture, lock acquisition, stash identity, rebase/abort, restore, verification, and signal recovery in one transaction boundary. Never split recovery from the update that owns it. |
| Clean push and branch cleanup | Checkout and exact branch tip, expected remote tip, remote snapshot, merge evidence | Leased push, verified deletion, safe skip, or error status | Keep `--force-with-lease`, exact-tip merge proof, final snapshot validation, worktree occupancy checks, and deletion together. Do not make proof and deletion separate caller-controlled steps. |

## Proposed `bin/gsl-tidy` seams

| Module seam | Inputs | Outputs | Boundary |
| --- | --- | --- | --- |
| CLI, repository discovery, and fetch coordinator (`bin/gsl-tidy`) | Arguments and scan directory | Existing messages and exit status; one fetch and cleanup call per discovered primary checkout | Keep option handling, discovery order, fetch policy, and `gsl-rebase` delegation in the coordinator. |
| Worktree inventory and registration checks | Git `worktree list --porcelain -z` stream and common Git directory | NUL-delimited records containing path, branch, tip, and flags; fail-closed status on incomplete inventory | Keep path identity and registration snapshots lossless. Never round-trip paths through newline or delimiter-separated shell variables. |
| Merged-worktree removal transaction | Path, branch, tip, registration snapshot, remote snapshot, merge evidence | Removed worktree or kept-with-reason outcome | Keep merge evidence, remote revalidation, dirty/index/lock checks, final registration check, and `git worktree remove` together. |
| Stale-registration removal transaction | Missing checkout path, matching Git admin directory, branch/tip, absence proof | Removed registration or restored/preserved registration and error status | Keep admin-directory move-aside, last safety check, intact-copy handling, and rollback cohesive. A failed cleanup must not strand partial metadata. |
| Kept-branch handoff | Common Git directory and branch names retained by tidy | Exact records consumed by `gsl-rebase` | Keep the producer and consumer format explicit and compatible; do not let an inventory or write failure permit branch deletion. |

## Test suites and behavior contracts

`tests/gsl-rebase-update.test.sh` covers clean and dirty checkout updates, dry-run behavior, conflicts and rerere, branch leases, remote movement during push, staged/unstaged/untracked restoration, exact stash identity, interruption at stash/update/restore boundaries, and no-push behavior for dirty updates. Keep dirty-update recovery tests together because each pins one part of a single transaction and its recovery contract.

`tests/gsl-tidy-cleanup.test.sh` covers merged, detached, fresh, fast-forwarded, dirty, locked, and unmerged worktrees; stale registration cleanup; evidence and registration changes during lookup; branch-use checks; remote deletion leases and URL validation; and rollback after failed purge. Keep merge-proof revalidation with cleanup, and keep moved-aside registration removal with rollback. Keep race and failure-injection fixtures in the behavior suite that owns the corresponding transaction.

`tests/lib/gsl-test-support.sh` supplies only disposable Git identity/setup, assertion reporting, and small common worktree/branch fixture helpers. Suite-specific remote mutation, hook, recovery, and failure-injection helpers remain local to the suites that use them.

The decomposition must preserve these existing behavior checks without weakening assertions: the clean rebase and `--force-with-lease` race; dirty update stage/unstaged/untracked restoration and exact recovery reference; stash/update/restore interruption; exact merged-tip proof and stale-proof rejection; last-moment worktree lock/registration checks; stale-admin rollback and partial-removal handling; branch occupancy and remote URL checks; and unusual valid worktree paths. Run `bash -n` on every changed Bash file, `tests/gsl-rebase-update.test.sh`, `tests/gsl-tidy-cleanup.test.sh`, and `tests/gsl-commit-msg-hook.test.sh` under Bash 3.2 where available.

## Scope of later source work

Implement source extraction only after this plan is reviewed. Move one seam at a time, keep public scripts as stable CLI entry points, and run the mapped disposable-repository tests after each extraction. No source extraction is part of this plan/test PR.
