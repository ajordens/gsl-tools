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
git -C "$lib" push -q -u origin feat/wip
git -C "$lib" checkout -q main
git -C "$lib" merge -q --no-ff -m 'merge done' feat/done
git -C "$lib" push -q origin main
git clone -q "$tmp/origin2.git" "$tmp/other" 2>/dev/null
echo upstream > "$tmp/other/upstream.txt"
git -C "$tmp/other" add upstream.txt
git -C "$tmp/other" commit -q -m upstream
git -C "$tmp/other" push -q origin main
git -C "$lib" checkout -q feat/wip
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
check 'gsl-rebase pushes the rebased feature tip' bash -c 'test "$(git -C "$1" rev-parse HEAD)" = "$(git --git-dir="$2" rev-parse refs/heads/feat/wip)"' _ "$lib" "$tmp/origin2.git"

make_push_fixture() {
    local fixture=$tmp/$1 app
    local branch=$2
    mkdir -p "$fixture/scan"
    git init -q --bare -b main "$fixture/origin.git"
    git clone -q "$fixture/origin.git" "$fixture/scan/app" 2>/dev/null
    app=$fixture/scan/app
    git -C "$app" checkout -q -b main
    printf 'base\n' > "$app/shared.txt"
    git -C "$app" add shared.txt
    git -C "$app" commit -q -m base
    git -C "$app" push -q -u origin main
    git -C "$app" checkout -q -b "$branch" main
    printf 'feature\n' > "$app/feature.txt"
    git -C "$app" add feature.txt
    git -C "$app" commit -q -m feature
    git -C "$app" push -q -u origin "$branch"
    printf '%s\n' "$app"
}
advance_main() {
    local app=$1 path=$2 content=$3 fixture=${1%/scan/app} other
    other=$fixture/other
    git clone -q "$fixture/origin.git" "$other" 2>/dev/null
    git -C "$other" checkout -q main
    mkdir -p "$(dirname -- "$other/$path")"
    printf '%s\n' "$content" > "$other/$path"
    git -C "$other" add "$path"
    git -C "$other" commit -q -m upstream
    git -C "$other" push -q origin main
}
remote_tip() { git --git-dir="$1" rev-parse "refs/heads/$2"; }
local_tip() { git -C "$1" rev-parse HEAD; }

# `gsl-tidy` rebases an eligible branch onto latest main and pushes it without approval.
clean_app=$(make_push_fixture rebase-clean feat/clean)
advance_main "$clean_app" upstream.txt latest
clean_origin=${clean_app%/scan/app}/origin.git
"$root/bin/gsl-tidy" --cwd "${clean_app%/app}" > "$tmp/rebase-clean.out" 2>&1 </dev/null
clean_after=$(local_tip "$clean_app")
check 'gsl-tidy rebases a clean feature branch onto latest main' bash -c 'git -C "$1" cat-file -e HEAD:upstream.txt' _ "$clean_app"
check 'gsl-tidy pushes the rebased feature branch' test "$(remote_tip "$clean_origin" feat/clean)" = "$clean_after"
check 'gsl-tidy preserves the feature changes' bash -c 'test "$(git -C "$1" show HEAD:feature.txt)" = feature' _ "$clean_app"
check 'gsl-tidy reports the automatic leased push' grep -q 'Pushing feat/clean to origin with a force-with-lease' "$tmp/rebase-clean.out"

# A conflict without a recorded rerere resolution must abort the rebase and preserve both sides.
conflict_app=$(make_push_fixture rebase-conflict feat/conflict)
printf 'feature version\n' > "$conflict_app/shared.txt"
git -C "$conflict_app" add shared.txt
git -C "$conflict_app" commit -q -m 'change shared file on feature'
git -C "$conflict_app" push -q origin feat/conflict
advance_main "$conflict_app" shared.txt 'main version'
conflict_origin=${conflict_app%/scan/app}/origin.git
conflict_before=$(local_tip "$conflict_app")
conflict_remote_before=$(remote_tip "$conflict_origin" feat/conflict)
if "$root/bin/gsl-tidy" --cwd "${conflict_app%/app}" > "$tmp/rebase-conflict.out" 2>&1 </dev/null; then
    conflict_status=0
else
    conflict_status=$?
fi
check 'unresolved conflict makes gsl-tidy fail' test "$conflict_status" -ne 0
check 'unresolved conflict aborts to the original checkout tip' test "$(local_tip "$conflict_app")" = "$conflict_before"
check 'unresolved conflict leaves the original checkout clean' bash -c 'test -z "$(git -C "$1" status --porcelain)"' _ "$conflict_app"
check 'unresolved conflict restores the original file' bash -c 'test "$(git -C "$1" show HEAD:shared.txt)" = "feature version"' _ "$conflict_app"
check 'unresolved conflict leaves the remote feature tip unchanged' test "$(remote_tip "$conflict_origin" feat/conflict)" = "$conflict_remote_before"
check 'unresolved conflict is reported as aborted' grep -q 'Rebase failed and was aborted; checkout is unchanged' "$tmp/rebase-conflict.out"

# A resolution recorded for the exact conflict is reused; no side is selected blindly.
rerere_app=$(make_push_fixture rebase-rerere feat/rerere)
printf 'feature version\n' > "$rerere_app/shared.txt"
git -C "$rerere_app" add shared.txt
git -C "$rerere_app" commit -q -m 'change shared file on feature'
git -C "$rerere_app" push -q origin feat/rerere
advance_main "$rerere_app" shared.txt 'main version'
git -C "$rerere_app" fetch -q origin
if git -C "$rerere_app" -c rerere.enabled=true rebase --no-autostash --no-update-refs --rebase-merges origin/main > "$tmp/rerere-seed.out" 2>&1; then
    printf 'FAIL expected fixture rebase to conflict while recording rerere\n'
    exit 1
fi
printf 'safe combined resolution\n' > "$rerere_app/shared.txt"
git -C "$rerere_app" add shared.txt
git -C "$rerere_app" -c rerere.enabled=true rerere > /dev/null 2>&1
git -C "$rerere_app" rebase --abort
rerere_origin=${rerere_app%/scan/app}/origin.git
"$root/bin/gsl-tidy" --cwd "${rerere_app%/app}" > "$tmp/rebase-rerere.out" 2>&1 </dev/null
check 'matching recorded rerere resolution is applied automatically' bash -c 'test "$(git -C "$1" show HEAD:shared.txt)" = "safe combined resolution"' _ "$rerere_app"
check 'rerere-resolved rebase is pushed' test "$(remote_tip "$rerere_origin" feat/rerere)" = "$(local_tip "$rerere_app")"

# Advance the remote inside pre-push, after the script records its lease value.
race_app=$(make_push_fixture rebase-race feat/race)
advance_main "$race_app" upstream.txt latest
race_fixture=${race_app%/scan/app}
race_origin=$race_fixture/origin.git
race_clone=$race_fixture/racer
git clone -q "$race_origin" "$race_clone" 2>/dev/null
git -C "$race_clone" fetch -q origin feat/race:refs/heads/feat/race
git -C "$race_clone" checkout -q feat/race
printf 'concurrent\n' > "$race_clone/concurrent.txt"
git -C "$race_clone" add concurrent.txt
git -C "$race_clone" commit -q -m concurrent
git -C "$race_clone" config push.default current
race_tip=$(local_tip "$race_clone")
printf '#!/bin/sh\ngit -C "$GSL_RACE_REPO" push -q origin HEAD:refs/heads/feat/race\n' > "$race_app/.git/hooks/pre-push"
chmod +x "$race_app/.git/hooks/pre-push"
if GSL_RACE_REPO="$race_clone" "$root/bin/gsl-tidy" --cwd "${race_app%/app}" > "$tmp/rebase-race.out" 2>&1 </dev/null; then
    race_status=0
else
    race_status=$?
fi
check 'concurrent remote movement rejects the lease push' test "$race_status" -ne 0
check 'lease rejection preserves the concurrent remote commit' test "$(remote_tip "$race_origin" feat/race)" = "$race_tip"
check 'lease rejection is reported without overwriting the remote' grep -q 'Push rejected or failed; refs/heads/feat/race was not overwritten' "$tmp/rebase-race.out"

# The rebase path fails closed for dirty or active checkouts and ambiguous/protected tracking.
dirty_app=$(make_push_fixture rebase-dirty feat/dirty)
dirty_before=$(local_tip "$dirty_app")
dirty_remote=$(remote_tip "${dirty_app%/scan/app}/origin.git" feat/dirty)
printf 'scratch\n' > "$dirty_app/untracked.txt"
"$rebase" --cwd "${dirty_app%/app}" > "$tmp/rebase-dirty.out" 2>&1 </dev/null
check 'dirty checkout is skipped without changing its branch' test "$(local_tip "$dirty_app")" = "$dirty_before"
check 'dirty checkout is reported' grep -q 'Skip checkout: dirty worktree' "$tmp/rebase-dirty.out"
check 'dirty checkout does not push' test "$(remote_tip "${dirty_app%/scan/app}/origin.git" feat/dirty)" = "$dirty_remote"

active_app=$(make_push_fixture rebase-active feat/active)
active_before=$(local_tip "$active_app")
active_git_dir=$(git -C "$active_app" rev-parse --absolute-git-dir)
mkdir -p "$active_git_dir/rebase-merge"
"$rebase" --cwd "${active_app%/app}" > "$tmp/rebase-active.out" 2>&1 </dev/null
check 'in-progress Git operation is skipped' grep -q 'Skip checkout: Git operation or lock in progress' "$tmp/rebase-active.out"
check 'in-progress Git operation leaves branch unchanged' test "$(local_tip "$active_app")" = "$active_before"
rm -rf "$active_git_dir/rebase-merge"

locked_app=$(make_push_fixture rebase-locked feat/locked)
locked_fixture=${locked_app%/scan/app}
locked_worktree=$locked_fixture/scan/wt-locked
git -C "$locked_app" worktree add -q -b feat/locked-wt "$locked_worktree" main
git -C "$locked_app" worktree lock "$locked_worktree"
locked_before=$(local_tip "$locked_worktree")
"$rebase" --cwd "$locked_fixture/scan" > "$tmp/rebase-locked.out" 2>&1 </dev/null
check 'locked worktree is skipped' grep -q 'Skip checkout: worktree is locked' "$tmp/rebase-locked.out"
check 'locked worktree branch is unchanged' test "$(local_tip "$locked_worktree")" = "$locked_before"

git -C "$locked_app" worktree unlock "$locked_worktree"
ambiguous_app=$(make_push_fixture rebase-ambiguous feat/ambiguous)
ambiguous_before=$(local_tip "$ambiguous_app")
git -C "$ambiguous_app" config --add branch.feat/ambiguous.remote mirror
"$rebase" --cwd "${ambiguous_app%/app}" > "$tmp/rebase-ambiguous.out" 2>&1 </dev/null
check 'ambiguous upstream remote is skipped' grep -q 'no unambiguous upstream remote' "$tmp/rebase-ambiguous.out"
check 'ambiguous upstream does not change local branch' test "$(local_tip "$ambiguous_app")" = "$ambiguous_before"

protected_app=$(make_push_fixture rebase-protected protected/release)
protected_before=$(local_tip "$protected_app")
git -C "$protected_app" config --add gsl.protectedBranch 'protected/*'
"$rebase" --cwd "${protected_app%/app}" > "$tmp/rebase-protected.out" 2>&1 </dev/null
check 'configured protected branch is skipped' grep -q 'protected branch' "$tmp/rebase-protected.out"
check 'configured protected branch is unchanged' test "$(local_tip "$protected_app")" = "$protected_before"

default_app=$(make_push_fixture rebase-default feat/default)
git -C "$default_app" checkout -q main
default_before=$(local_tip "$default_app")
advance_main "$default_app" upstream.txt latest
"$rebase" --cwd "${default_app%/app}" > "$tmp/rebase-default.out" 2>&1 </dev/null
check 'default branch is skipped even when behind remote main' grep -q 'main is a protected branch' "$tmp/rebase-default.out"
check 'default branch checkout is unchanged' test "$(local_tip "$default_app")" = "$default_before"

remote_only_app=$(make_push_fixture rebase-remote-only feat/remote-only)
remote_only_fixture=${remote_only_app%/scan/app}
remote_only_clone=$remote_only_fixture/other
remote_only_before=$(local_tip "$remote_only_app")
git clone -q "$remote_only_fixture/origin.git" "$remote_only_clone" 2>/dev/null
git -C "$remote_only_clone" fetch -q origin feat/remote-only:refs/heads/feat/remote-only
git -C "$remote_only_clone" checkout -q feat/remote-only
printf 'remote only\n' > "$remote_only_clone/remote-only.txt"
git -C "$remote_only_clone" add remote-only.txt
git -C "$remote_only_clone" commit -q -m 'remote-only commit'
git -C "$remote_only_clone" push -q origin HEAD:refs/heads/feat/remote-only
remote_only_tip=$(local_tip "$remote_only_clone")
"$rebase" --cwd "${remote_only_app%/app}" > "$tmp/rebase-remote-only.out" 2>&1 </dev/null
check 'remote-only commits cause a safe skip' grep -q 'contains commits not present in local' "$tmp/rebase-remote-only.out"
check 'remote-only skip preserves local history' test "$(local_tip "$remote_only_app")" = "$remote_only_before"
check 'remote-only skip preserves remote history' test "$(remote_tip "$remote_only_fixture/origin.git" feat/remote-only)" = "$remote_only_tip"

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
