#!/bin/bash
# Exercise gsl-tidy and gsl-rebase on disposable repositories. Run: tests/gsl-tidy.test.sh

set -euo pipefail

root=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(cd -P -- "$(mktemp -d)" && pwd)
trap 'rm -rf "$tmp"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid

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
absent() { [[ ! -e "$1" ]]; }
present() { [[ -d "$1" ]]; }
registered() { git -C "$app" worktree list --porcelain | grep -Fxq "worktree $1"; }
unregistered() { ! registered "$1"; }
local_branch() { git -C "$app" show-ref --verify --quiet "refs/heads/$1"; }
remote_branch() { git --git-dir="$tmp/origin.git" show-ref --verify --quiet "refs/heads/$1"; }
no_local_branch() { ! local_branch "$1"; }
no_remote_branch() { ! remote_branch "$1"; }

git init -q --bare -b main "$tmp/origin.git"
mkdir "$tmp/scan"
git clone -q "$tmp/origin.git" "$tmp/scan/app" 2>/dev/null
app=$tmp/scan/app
git -C "$app" checkout -q -b main
echo base > "$app/file"
git -C "$app" add file
git -C "$app" commit -q -m base
git -C "$app" push -q -u origin main

topic() {
    git -C "$app" checkout -q -b "$1" main
    echo "$1" > "$app/$2"
    git -C "$app" add "$2"
    git -C "$app" commit -q -m "$1"
    git -C "$app" push -q origin "$1"
    git -C "$app" checkout -q main
}
merge_topic() {
    git -C "$app" merge -q --no-ff -m "merge $1" "$1"
}

for name in merged dirty locked gone; do topic "feat/$name" "$name.txt"; done
topic feat/open open.txt
for name in merged dirty locked gone; do merge_topic "feat/$name"; done
git -C "$app" push -q origin main
git -C "$app" worktree add -q "$tmp/scan/wt-merged" feat/merged
git -C "$app" worktree add -q "$tmp/scan/wt-dirty" feat/dirty
git -C "$app" worktree add -q "$tmp/scan/wt-locked" feat/locked
git -C "$app" worktree lock "$tmp/scan/wt-locked"
git -C "$app" worktree add -q "$tmp/scan/wt-gone" feat/gone
git -C "$app" worktree add -q "$tmp/scan/wt-open" feat/open
git -C "$app" worktree add -q --detach "$tmp/scan/wt-detached" main
git -C "$app" worktree add -q -b feat/fresh "$tmp/scan/wt-fresh" main
topic feat/forwarded forwarded.txt
git -C "$app" merge -q --ff-only feat/forwarded
git -C "$app" push -q origin main
git -C "$app" worktree add -q "$tmp/scan/wt-forwarded" feat/forwarded
echo scratch > "$tmp/scan/wt-dirty/untracked.txt"
rm -rf "$tmp/scan/wt-gone"

"$root/bin/gsl-tidy" --cwd "$tmp/scan" --dry-run > "$tmp/dry.out" 2>&1 </dev/null
check 'dry run reports the merged worktree' grep -q 'Merged worktree: .*wt-merged' "$tmp/dry.out"
check 'dry run reports the stale registration' grep -q 'Stale worktree registration: .*wt-gone' "$tmp/dry.out"
check 'dry run removes nothing' present "$tmp/scan/wt-merged"
check 'dry run keeps registrations' registered "$tmp/scan/wt-gone"
check 'dry run keeps branches' remote_branch feat/merged

"$root/bin/gsl-tidy" --cwd "$tmp/scan" --auto-cleanup > "$tmp/run.out" 2>&1 </dev/null
check 'removes the merged worktree' absent "$tmp/scan/wt-merged"
check 'keeps the detached worktree' present "$tmp/scan/wt-detached"
check 'keeps a fresh branch that is an ancestor of main' present "$tmp/scan/wt-fresh"
check 'keeps a fast-forwarded branch it cannot tell from a fresh one' present "$tmp/scan/wt-forwarded"
check 'prunes the stale registration' unregistered "$tmp/scan/wt-gone"
check 'keeps the dirty worktree' present "$tmp/scan/wt-dirty"
check 'keeps the locked worktree' present "$tmp/scan/wt-locked"
check 'keeps the unmerged worktree' present "$tmp/scan/wt-open"
check 'deletes the merged local branch afterwards' no_local_branch feat/merged
check 'deletes the merged remote branch afterwards' no_remote_branch feat/merged
check 'deletes the branch of the pruned worktree' no_local_branch feat/gone
check 'keeps the branch of the dirty worktree' local_branch feat/dirty
check 'keeps the unmerged branch' remote_branch feat/open
check 'never touches the default branch' remote_branch main

"$root/bin/gsl-tidy" --cwd "$tmp/scan" --auto-cleanup > "$tmp/again.out" 2>&1 </dev/null
check 'a second run changes nothing' present "$tmp/scan/wt-open"

# gsl-rebase shares its merge detection with gsl-tidy, so cover it too. GSL_REBASE can point at
# another build of the script to compare behavior.
rebase=${GSL_REBASE:-$root/bin/gsl-rebase}
git init -q --bare -b main "$tmp/origin2.git"
mkdir "$tmp/scan2"
git clone -q "$tmp/origin2.git" "$tmp/scan2/lib" 2>/dev/null
lib=$tmp/scan2/lib
git -C "$lib" checkout -q -b main
echo one > "$lib/file"
git -C "$lib" add file
git -C "$lib" commit -q -m one
git -C "$lib" push -q -u origin main
git -C "$lib" checkout -q -b feat/done main
echo done > "$lib/done.txt"
git -C "$lib" add done.txt
git -C "$lib" commit -q -m done
git -C "$lib" push -q origin feat/done
git -C "$lib" checkout -q -b feat/wip main
echo wip > "$lib/wip.txt"
git -C "$lib" add wip.txt
git -C "$lib" commit -q -m wip
git -C "$lib" push -q origin feat/wip
git -C "$lib" checkout -q main
git -C "$lib" merge -q --no-ff -m 'merge done' feat/done
git -C "$lib" push -q origin main
git clone -q "$tmp/origin2.git" "$tmp/other" 2>/dev/null
echo upstream > "$tmp/other/upstream.txt"
git -C "$tmp/other" add upstream.txt
git -C "$tmp/other" commit -q -m upstream
git -C "$tmp/other" push -q origin main
lib_branch() { git -C "$lib" show-ref --verify --quiet "refs/heads/$1"; }
lib_remote() { git --git-dir="$tmp/origin2.git" show-ref --verify --quiet "refs/heads/$1"; }
has_upstream() { git -C "$lib" cat-file -e HEAD:upstream.txt 2>/dev/null; }

"$rebase" --cwd "$tmp/scan2" --dry-run > /dev/null 2>&1 </dev/null
check 'gsl-rebase dry run keeps merged branches' lib_remote feat/done
check 'gsl-rebase dry run does not rebase' bash -c '! git -C "$1" cat-file -e HEAD:upstream.txt 2>/dev/null' _ "$lib"
"$rebase" --cwd "$tmp/scan2" > /dev/null 2>&1 </dev/null
check 'gsl-rebase without a terminal does not delete' lib_remote feat/done
check 'gsl-rebase rebases onto the upstream' has_upstream
"$rebase" --cwd "$tmp/scan2" --auto-cleanup > /dev/null 2>&1 </dev/null
check 'gsl-rebase deletes the merged local branch' bash -c '! git -C "$1" show-ref --verify --quiet refs/heads/feat/done' _ "$lib"
check 'gsl-rebase deletes the merged remote branch' bash -c '! git --git-dir="$1" show-ref --verify --quiet refs/heads/feat/done' _ "$tmp/origin2.git"
check 'gsl-rebase keeps the unmerged branch' lib_remote feat/wip

# Installed copies are symlinks, so the tools must find lib/ through them.
mkdir "$tmp/bin"
DEST_DIR="$tmp/bin" "$root/setup.sh" > /dev/null
check 'installs gsl-tidy as a symlink' test -L "$tmp/bin/gsl-tidy"
check 'gsl-tidy runs through its symlink' bash -c 'cd / && "$1" --help | grep -q "^Usage: gsl-tidy"' _ "$tmp/bin/gsl-tidy"
check 'gsl-rebase runs through its symlink' bash -c 'cd / && "$1" --dry-run --cwd "$2" >/dev/null 2>&1' _ "$tmp/bin/gsl-rebase" "$tmp/scan2"

printf '\n'
if (( failures )); then
    printf '%d check(s) failed. Output of the cleanup run:\n' "$failures"
    cat "$tmp/run.out"
    exit 1
fi
printf 'All checks passed.\n'
