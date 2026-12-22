# Contributing

Open a focused pull request against `main`. Describe what changed, why it matters, and how you verified it. For Bash changes, run `bash -n` on modified scripts and both `tests/gsl-tidy.test.sh` and `tests/gsl-commit-msg-hook.test.sh`. Use disposable repositories to test behavior that rebases or deletes branches.

## Commit messages

Use [Conventional Commits](https://www.conventionalcommits.org/) for commit messages and PR titles: `type(scope): summary`. The scope is optional. Use `feat` for a new capability, `fix` for a bug fix, and `docs` for a documentation-only change. Write the summary as an imperative and keep every raw message line under 120 characters, including URLs and trailers. Never add a `Co-authored-by` trailer in any casing.

```text
feat(gsl-rebase): add a scan directory option
fix(gsl-rebase): skip branches checked out in linked worktrees
```

Use the commit body to explain why the change was made when the subject is not enough. Put test commands and results in the PR description. Run `npm ci --ignore-scripts` in every linked worktree that has the policy config, then run `gsl-install-commit-msg-hook`. It refuses incomplete worktrees, custom hook paths, and unmanaged hooks.

## Merging pull requests

Use GitHub's **Squash and merge** so each PR adds exactly one commit to `main`. Do not use **Create a merge commit** or **Rebase and merge**. Contributors can keep multiple commits on a PR branch during review.

Use the PR title verbatim as the squash commit subject. If the title does not follow Conventional Commits, fix it before merging. Check the rendered squash message for overlong lines. Remove co-author trailers other than the exact Dependabot trailer GitHub adds when squash-merging its updates.

When the subject alone is not enough, use the relevant details from the PR description to explain what changed and why. Keep any breaking-change notes. Leave verification details in the PR and remove the auto-generated list of intermediate commits.
