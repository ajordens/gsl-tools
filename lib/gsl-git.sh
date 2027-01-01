# Shared helpers for the gsl Git tools. Source this file; do not execute it.
#
# confirm_delete reads the caller's dry_run, auto_cleanup, and interactive variables and file
# descriptor 3 (the terminal). A cancelled prompt exits the repository subprocess with status 130.
# remote_base sets the caller's remote, default, base, fetch_url, push_url, github_repo, and snapshot variables.

confirm_delete() {
    local answer status
    if "$dry_run"; then
        return 1
    elif "$auto_cleanup"; then
        return 0
    elif ! "$interactive"; then
        return 1
    elif command -v gum >/dev/null 2>&1 && [[ -t 2 ]]; then
        gum confirm --default=false "Delete $1?" <&3 >&2
        status=$?
        (( status != 130 )) || exit 130
        return "$status"
    else
        printf 'Delete %s? [y/N] ' "$1" >&2
        IFS= read -r answer <&3 && [[ "$answer" == [yY] || "$answer" == [yY][eE][sS] ]]
    fi
}

operation_in_progress() {
    local marker path
    for marker in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD sequencer BISECT_START; do
        path=$(git rev-parse --git-path "$marker") || return 0
        [[ ! -e "$path" ]] || return 0
    done
    return 1
}

git_operation_active() {
    local marker path
    operation_in_progress && return 0
    for marker in index.lock HEAD.lock packed-refs.lock shallow.lock config.lock; do
        path=$(git rev-parse --git-path "$marker") || return 0
        [[ ! -e "$path" ]] || return 0
    done
    return 1
}

# Print the physical path of the Git directory shared by a repository's worktrees.
common_git_dir() (
    local dir
    dir=$(git rev-parse --git-common-dir && printf '.') || return 1
    dir=${dir%$'\n.'}
    cd -P -- "$dir" && pwd -P
)

# Require a primary checkout with its own Git directory, not a subdirectory, linked worktree,
# or a Git directory that redirects to another repository. Caller is in physical directory $1.
is_primary_repo_root() {
    local top common
    [[ -d .git && ! -L .git ]] || return 1
    top=$(git rev-parse --show-toplevel && printf '.') || return 1
    common=$(common_git_dir && printf '.') || return 1
    [[ ${top%$'\n.'} == "$1" && ${common%$'\n.'} == "${1%/}/.git" ]]
}

# Emit absolute, physical checkout paths as NUL-delimited records after validating every operand.
exact_repo_roots() (
    local path root physical seen roots=()
    cd -P -- . || return 1
    for path in "$@"; do
        root=$(cd -L -- "$path" && pwd -L && printf '.') || return 1
        physical=$(cd -P -- "$path" && pwd -P && printf '.') || return 1
        # In particular, a path passed from tidy to rebase must not redirect between phases.
        if [[ "$root" != "$physical" ]]; then
            printf 'Repository root resolves through a different path: %q\n' "$path" >&2
            return 1
        fi
        root=${root%$'\n.'}
        if ! (cd -P -- "$root" && is_primary_repo_root "$root"); then
            printf 'Not a primary Git checkout root: %q\n' "$path" >&2
            return 1
        fi
        for seen in "${roots[@]}"; do
            if [[ "$root" == "$seen" || "$root" -ef "$seen" ]]; then
                printf 'Duplicate repository root: %q\n' "$path" >&2
                return 1
            fi
        done
        roots+=("$root")
    done
    if (( $# == 0 )); then
        return 1
    fi
    printf '%s\0' "${roots[@]}"
)

# Resolve the remote, its default branch and tip, and the GitHub repository for the repository in
# the current directory. Returns 0 on success, 2 when cleanup should be skipped (a message is
# printed), and 1 on error.
remote_base() {
    local remotes tip ref
    remote='' default='' base='' github_repo='' snapshot='' fetch_url='' push_url=''
    remotes=$(git remote) || return 1
    case $'\n'"$remotes"$'\n' in
        *$'\norigin\n'*) remote=origin ;;
        *) remote=$remotes ;;
    esac
    if [[ -z "$remote" || "$remote" == *$'\n'* ]]; then
        printf 'Skip cleanup: no origin or sole remote.\n'
        return 2
    fi

    snapshot=$(git ls-remote --symref -- "$remote" HEAD 'refs/heads/*') || return 1
    while IFS=$'\t' read -r tip ref; do
        [[ "$ref" == HEAD ]] || continue
        case "$tip" in
            'ref: refs/heads/'*) default=${tip#ref: refs/heads/} ;;
            *) base=$tip ;;
        esac
    done <<< "$snapshot"
    if [[ -z "$default" || -z "$base" ]] || ! git cat-file -e "$base^{commit}" 2>/dev/null; then
        printf 'Skip cleanup: no fetched default branch for %s.\n' "$remote"
        return 2
    fi

    fetch_url=$(git remote get-url --all -- "$remote") || return 1
    push_url=$(git remote get-url --push --all -- "$remote") || return 1
    if command -v gh >/dev/null 2>&1 &&
        [[ "$fetch_url" =~ ^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)([a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+)$ ]]; then
        github_repo=${BASH_REMATCH[2]%.git}
    fi
}

# Succeed only while a fresh read of the remote matches the caller's remote_base variables. Call it
# after a pull request lookup, because the default branch or URLs can move during the lookup.
remote_unchanged() {
    local seen="$remote $default $base"$'\n'"$fetch_url"$'\n'"$push_url"
    local remote default base github_repo snapshot fetch_url push_url
    remote_base </dev/null >&2 &&
        [[ "$seen" == "$remote $default $base"$'\n'"$fetch_url"$'\n'"$push_url" ]]
}

merge_evidence() {
    local base=$1 default=$2 github_repo=$3 branch=$4 tip=$5 matches head merge
    if git cat-file -e "$tip^{commit}" 2>/dev/null &&
        git --no-replace-objects merge-base --is-ancestor "$tip" "$base"; then
        printf 'Git ancestry\n'
        return 0
    fi
    [[ -n "$github_repo" ]] || return 1

    # Require both the exact PR head and a merge commit still on the default branch.
    if ! matches=$(GH_PROMPT_DISABLED=1 gh api --hostname github.com --paginate --method GET \
        "repos/$github_repo/pulls" -f state=closed -f base="$default" \
        -f head="${github_repo%%/*}:$branch" -F per_page=100 \
        --jq '.[] | select(.merged_at and .merge_commit_sha and .head.repo and
            ((.head.repo.full_name | ascii_downcase) == (.base.repo.full_name | ascii_downcase))) |
            [.head.sha, .merge_commit_sha] | @tsv'); then
        printf 'Could not verify GitHub PRs for %s.\n' "$branch" >&2
        return 1
    fi

    while IFS=$'\t' read -r head merge; do
        if [[ "$head" == "$tip" && "$merge" =~ ^[0-9a-f]{40}$ ]] &&
            git --no-replace-objects merge-base --is-ancestor "$merge" "$base" 2>/dev/null; then
            printf 'GitHub merged PR\n'
            return 0
        fi
    done <<< "$matches"
    return 1
}
