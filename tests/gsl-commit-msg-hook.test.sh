#!/bin/bash
# Exercise the Commitlint hook installer on disposable repositories.

set -euo pipefail

root=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(cd -P -- "$(mktemp -d)" && pwd)
trap 'rm -rf "$tmp"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid

installer=$root/bin/gsl-install-commit-msg-hook
failures=0

check() {
    local name=$1
    shift
    if "$@"; then
        printf 'ok   %s\n' "$name"
    else
        printf 'FAIL %s\n' "$name"
        failures=$((failures + 1))
    fi
}

repo_init() {
    local repo=$1
    git init -q "$repo"
    git -C "$repo" config user.name Test
    git -C "$repo" config user.email test@example.invalid
}

policy_files() {
    local repo=$1
    mkdir -p "$repo/node_modules/.bin"
    : > "$repo/commitlint.config.mjs"
    cat > "$repo/node_modules/.bin/commitlint" <<'SH'
#!/bin/sh
if [ "$#" -ne 2 ] || [ "$1" != --edit ]; then
    exit 2
fi
printf '%s\n' "$@" > "$COMMITLINT_ARGS_FILE"
if grep -Fq 'reject-hook' "$2"; then
    exit 1
fi
exit 0
SH
    chmod +x "$repo/node_modules/.bin/commitlint"
}

repo_with_commitlint() {
    repo_init "$1"
    policy_files "$1"
}

hook_path() {
    local path
    path=$(git -C "$1" rev-parse --git-path hooks/commit-msg)
    [[ "$path" == /* ]] || path=$1/$path
    printf '%s\n' "$path"
}

repo=$tmp/repo
repo_with_commitlint "$repo"
COMMITLINT_ARGS_FILE=$tmp/commitlint-args
export COMMITLINT_ARGS_FILE
"$installer" --cwd "$repo" > "$tmp/install.out"
hook=$(hook_path "$repo")
check 'installs an executable commit-msg hook' test -x "$hook"
check 'hook copy is independent of the installer symlink' test ! -L "$hook"
check 'reinstall refreshes the managed hook' "$installer" --cwd "$repo"

printf 'valid\n' > "$repo/valid.txt"
git -C "$repo" add valid.txt
check 'passes the commit message file to Commitlint' git -C "$repo" commit -q -m 'feat: valid hook message'
check 'invokes Commitlint with --edit and a message file' grep -Fqx -- '--edit' "$COMMITLINT_ARGS_FILE"

printf 'invalid\n' > "$repo/invalid.txt"
git -C "$repo" add invalid.txt
before=$(git -C "$repo" rev-parse HEAD)
if git -C "$repo" commit -m 'feat: reject-hook message' >"$tmp/commit.out" 2>&1; then
    printf 'FAIL propagates Commitlint rejection\n'
    failures=$((failures + 1))
else
    check 'leaves HEAD unchanged when Commitlint rejects a message' test "$(git -C "$repo" rev-parse HEAD)" = "$before"
fi

repo_missing=$tmp/repo-missing-commitlint
repo_init "$repo_missing"
if "$installer" --cwd "$repo_missing" >"$tmp/missing.out" 2>&1; then
    printf 'FAIL refuses to install without Commitlint config and dependencies\n'
    failures=$((failures + 1))
else
    check 'does not install a partial hook without Commitlint' test ! -e "$(hook_path "$repo_missing")"
fi

repo_existing=$tmp/repo-existing-hook
repo_with_commitlint "$repo_existing"
hook_existing=$(hook_path "$repo_existing")
mkdir -p "$(dirname -- "$hook_existing")"
printf '#!/bin/sh\n# Managed by gsl-tools: commit-msg line limit\nexit 0\n' > "$hook_existing"
chmod +x "$hook_existing"
"$installer" --cwd "$repo_existing" > "$tmp/refresh.out"
check 'refreshes the previously managed hook' grep -Fqx '# Managed by gsl-tools: commit-msg Commitlint' "$hook_existing"

repo_unmanaged=$tmp/repo-unmanaged-hook
repo_with_commitlint "$repo_unmanaged"
hook_unmanaged=$(hook_path "$repo_unmanaged")
mkdir -p "$(dirname -- "$hook_unmanaged")"
printf '#!/bin/sh\nexit 0\n' > "$hook_unmanaged"
chmod +x "$hook_unmanaged"
cp "$hook_unmanaged" "$tmp/unmanaged-before"
if "$installer" --cwd "$repo_unmanaged" >"$tmp/unmanaged.out" 2>&1; then
    printf 'FAIL refuses to replace an unmanaged hook\n'
    failures=$((failures + 1))
else
    check 'refuses to replace an unmanaged hook' cmp -s "$hook_unmanaged" "$tmp/unmanaged-before"
fi

repo_custom=$tmp/repo-custom-hooks
repo_with_commitlint "$repo_custom"
git -C "$repo_custom" config core.hooksPath .custom-hooks
if "$installer" --cwd "$repo_custom" >"$tmp/custom.out" 2>&1; then
    printf 'FAIL refuses a custom hooksPath\n'
    failures=$((failures + 1))
else
    check 'does not write the default hook with a custom hooksPath' test ! -e "$(hook_path "$repo_custom")"
    check 'does not write into a custom hooksPath' test ! -e "$repo_custom/.custom-hooks/commit-msg"
fi

repo_worktree=$tmp/repo-with-unconfigured-worktree
repo_init "$repo_worktree"
git -C "$repo_worktree" commit --allow-empty -q -m 'chore: initialize worktree fixture'
linked_worktree=$tmp/repo-without-policy
git -C "$repo_worktree" worktree add -q --detach "$linked_worktree" HEAD
mkdir -p "$repo_worktree/node_modules/.bin"
: > "$repo_worktree/commitlint.config.mjs"
printf '#!/bin/sh\nexit 0\n' > "$repo_worktree/node_modules/.bin/commitlint"
chmod +x "$repo_worktree/node_modules/.bin/commitlint"
if "$installer" --cwd "$repo_worktree" >"$tmp/incomplete-worktree.out" 2>&1; then
    printf 'FAIL refuses to install when a linked worktree lacks policy files\n'
    failures=$((failures + 1))
else
    check 'does not install a partial hook with an unconfigured linked worktree' test ! -e "$(hook_path "$repo_worktree")"
fi

repo_dry=$tmp/repo-dry-run
repo_with_commitlint "$repo_dry"
"$installer" --cwd "$repo_dry" --dry-run > "$tmp/dry-run.out"
check 'dry run leaves hooks uninstalled' test ! -e "$(hook_path "$repo_dry")"

repo_unusual=$tmp/repo-with-unusual-worktree
repo_with_commitlint "$repo_unusual"
git -C "$repo_unusual" commit --allow-empty -q -m 'chore: initialize unusual worktree fixture'
unusual_worktree=$tmp/$'worktree\nwith\037separator'
git -C "$repo_unusual" worktree add -q -b unusual "$unusual_worktree" HEAD
policy_files "$unusual_worktree"
"$installer" --cwd "$repo_unusual" > "$tmp/unusual-worktree.out"
check 'installer accepts linked worktree paths with newline and unit separator' test -x "$(hook_path "$repo_unusual")"

mkdir "$tmp/race-bin"
cat > "$tmp/race-bin/cp" <<'SH'
#!/bin/sh
real_cp=${GSL_REAL_CP:?}
"$real_cp" "$@" || exit
case "${2:-}" in
    "$GSL_RACE_HOOK".tmp.*)
        case "${GSL_RACE_MODE:-}" in
            new|changed)
                "$real_cp" "$GSL_RACE_SOURCE" "$GSL_RACE_HOOK" || exit
                chmod 755 "$GSL_RACE_HOOK"
                ;;
            signal) kill -"$GSL_SIGNAL" "$PPID" ;;
        esac
        ;;
esac
SH
chmod +x "$tmp/race-bin/cp"
real_cp=$(command -v cp)
repo_race_new=$tmp/repo-race-new-hook
repo_with_commitlint "$repo_race_new"
race_hook=$(hook_path "$repo_race_new")
race_source=$tmp/concurrent-hook
printf '#!/bin/sh\n# concurrent unmanaged hook\nexit 0\n' > "$race_source"
if GSL_REAL_CP=$real_cp GSL_RACE_MODE=new GSL_RACE_HOOK=$race_hook GSL_RACE_SOURCE=$race_source \
    PATH="$tmp/race-bin:$PATH" "$installer" --cwd "$repo_race_new" > "$tmp/race-new.out" 2>&1; then
    race_new_status=0
else
    race_new_status=$?
fi
check 'new concurrent unmanaged hook makes installation fail' test "$race_new_status" -ne 0
check 'new concurrent unmanaged hook remains unchanged' cmp -s "$race_hook" "$race_source"

repo_race_changed=$tmp/repo-race-changed-hook
repo_with_commitlint "$repo_race_changed"
race_hook=$(hook_path "$repo_race_changed")
mkdir -p "$(dirname -- "$race_hook")"
printf '#!/bin/sh\n# Managed by gsl-tools: commit-msg Commitlint\nexit 0\n' > "$race_hook"
chmod 755 "$race_hook"
printf '#!/bin/sh\n# changed unmanaged hook\nexit 0\n' > "$race_source"
if GSL_REAL_CP=$real_cp GSL_RACE_MODE=changed GSL_RACE_HOOK=$race_hook GSL_RACE_SOURCE=$race_source \
    PATH="$tmp/race-bin:$PATH" "$installer" --cwd "$repo_race_changed" > "$tmp/race-changed.out" 2>&1; then
    race_changed_status=0
else
    race_changed_status=$?
fi
check 'managed hook changed during installation makes refresh fail' test "$race_changed_status" -ne 0
check 'changed unmanaged hook remains unchanged after failed refresh' cmp -s "$race_hook" "$race_source"

for signal in HUP INT TERM; do
    repo_signal=$tmp/repo-signal-$signal
    repo_with_commitlint "$repo_signal"
    if GSL_REAL_CP=$real_cp GSL_RACE_MODE=signal GSL_SIGNAL=$signal GSL_RACE_HOOK="$(hook_path "$repo_signal")" \
        PATH="$tmp/race-bin:$PATH" "$installer" --cwd "$repo_signal" > "$tmp/signal-$signal.out" 2>&1; then
        signal_status=0
    else
        signal_status=$?
    fi
    check "$signal cancellation exits nonzero" test "$signal_status" -ne 0
    check "$signal cancellation does not install the hook" test ! -e "$(hook_path "$repo_signal")"
done

mkdir "$tmp/bin"
DEST_DIR="$tmp/bin" "$root/setup.sh" > /dev/null
check 'setup links the per-repository installer' test -L "$tmp/bin/gsl-install-commit-msg-hook"
check 'setup links the Commitlint hook runner' test -L "$tmp/bin/gsl-commit-msg-hook"
repo_link=$tmp/repo-through-symlink
repo_with_commitlint "$repo_link"
PATH="$tmp/bin:$PATH" gsl-install-commit-msg-hook --cwd "$repo_link" > "$tmp/link-install.out"
check 'installer works through the setup symlink' test -x "$(hook_path "$repo_link")"

printf '\n'
if (( failures )); then
    printf '%d check(s) failed.\n' "$failures"
    exit 1
fi
printf 'All checks passed.\n'
