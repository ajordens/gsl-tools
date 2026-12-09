# Contributing

Open a focused pull request against `main`. Describe what changed, why it matters, and how you verified it. For Bash changes, run `bash -n` on the modified scripts. Use disposable repositories to test behavior that rebases or deletes branches.

## Commit messages

Use [Conventional Commits](https://www.conventionalcommits.org/) for commit messages and PR titles: `type(scope): summary`. The scope is optional. Use `feat` for a new capability, `fix` for a bug fix, and `docs` for a documentation-only change. Write the summary as an imperative and keep each line of the commit message under 120 characters.

```text
feat(gsl-rebase): add a scan directory option
fix(gsl-rebase): skip branches checked out in linked worktrees
```

Use the commit body to explain why the change was made when the subject is not enough. Break at sentence boundaries where possible, or at clause or phrase boundaries for longer sentences. Do not add `Co-authored-by:` trailers. Put test commands and results in the PR description.

The `commit-messages` check runs on pull requests and pushes to `main`. It checks subject syntax, line length, and trailers. Review line breaks for readability yourself.

## Merging pull requests

Use GitHub's **Squash and merge** so each PR adds exactly one commit to `main`. Do not use **Create a merge commit** or **Rebase and merge**. Contributors can keep multiple commits on a PR branch during review.

Use the PR title verbatim as the squash commit subject. If the title does not follow Conventional Commits, fix it before merging.

When the subject alone is not enough, use the relevant details from the PR description to explain what changed and why. Keep any breaking-change notes. Leave verification details in the PR and remove the auto-generated list of intermediate commits. Before merging, check the squash message for lines of 120 characters or more and remove any `Co-authored-by:` trailers that GitHub added.
