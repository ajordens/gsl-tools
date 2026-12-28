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
registered() {
    local record
    while IFS= read -r -d '' record; do
        [[ "$record" == "worktree $1" ]] && return 0
    done < <(git -C "$app" worktree list --porcelain -z)
    return 1
}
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

for name in merged dirty locked gone recovery; do topic "feat/$name" "$name.txt"; done
topic feat/open open.txt
for name in merged dirty locked gone recovery; do merge_topic "feat/$name"; done
git -C "$app" push -q origin main
git -C "$app" worktree add -q "$tmp/scan/wt-merged" feat/merged
git -C "$app" worktree add -q "$tmp/scan/wt-recovery" feat/recovery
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
recovery_git_dir=$(git -C "$tmp/scan/wt-recovery" rev-parse --absolute-git-dir)
mkdir "$recovery_git_dir/gsl-rebase-stash-dirty.lock"
printf 'phase=rebasing\nid=recovery-test\nmessage=gsl-rebase-stash-dirty:recovery-test\n' \
    > "$recovery_git_dir/gsl-rebase-stash-dirty.lock/state"

if "$root/bin/gsl-tidy" --cwd "$tmp/scan" --auto-cleanup > "$tmp/run.out" 2>&1 </dev/null; then
    recovery_tidy_status=0
else
    recovery_tidy_status=$?
fi
check 'recovery lock stops tidy without deleting the worktree' test "$recovery_tidy_status" -ne 0
check 'removes the merged worktree' absent "$tmp/scan/wt-merged"
check 'keeps the detached worktree' present "$tmp/scan/wt-detached"
check 'keeps a fresh branch that is an ancestor of main' present "$tmp/scan/wt-fresh"
check 'keeps a fast-forwarded branch it cannot tell from a fresh one' present "$tmp/scan/wt-forwarded"
check 'prunes the stale registration' unregistered "$tmp/scan/wt-gone"
check 'keeps the dirty worktree' present "$tmp/scan/wt-dirty"
check 'keeps the locked worktree' present "$tmp/scan/wt-locked"
check 'keeps the recovery-locked worktree' present "$tmp/scan/wt-recovery"
check 'reports the recovery-locked worktree' grep -q 'dirty-update recovery lock exists' "$tmp/run.out"
check 'keeps the unmerged worktree' present "$tmp/scan/wt-open"
check 'deletes the merged local branch afterwards' no_local_branch feat/merged
check 'deletes the merged remote branch afterwards' no_remote_branch feat/merged
check 'deletes the branch of the pruned worktree' no_local_branch feat/gone
check 'keeps the branch of the dirty worktree' local_branch feat/dirty
check 'keeps the branch of the recovery-locked worktree' local_branch feat/recovery
check 'keeps the unmerged branch' remote_branch feat/open
check 'never touches the default branch' remote_branch main

if "$root/bin/gsl-tidy" --cwd "$tmp/scan" --auto-cleanup > "$tmp/again.out" 2>&1 </dev/null; then
    recovery_tidy_again_status=0
else
    recovery_tidy_again_status=$?
fi
check 'a second run preserves recovery-locked worktree' bash -c 'test "$1" -ne 0 && test -d "$2"' _ "$recovery_tidy_again_status" "$tmp/scan/wt-recovery"
check 'a second run leaves unmerged worktree unchanged' present "$tmp/scan/wt-open"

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
make_multiline_fixture() {
    local fixture=$tmp/$1 app branch=$2
    mkdir -p "$fixture/scan"
    git init -q --bare -b main "$fixture/origin.git"
    git clone -q "$fixture/origin.git" "$fixture/scan/app" 2>/dev/null
    app=$fixture/scan/app
    git -C "$app" checkout -q -b main
    printf 'one\ntwo\nthree\nfour\n' > "$app/shared.txt"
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
"$rebase" --cwd "${dirty_app%/app}" --no-stash-dirty > "$tmp/rebase-dirty.out" 2>&1 </dev/null
check 'dirty checkout is skipped without changing its branch' test "$(local_tip "$dirty_app")" = "$dirty_before"
check 'dirty checkout is reported' grep -q 'Skip checkout: dirty worktree' "$tmp/rebase-dirty.out"
check 'dirty checkout does not push' test "$(remote_tip "${dirty_app%/scan/app}/origin.git" feat/dirty)" = "$dirty_remote"

tidy_no_stash_app=$(make_push_fixture rebase-tidy-no-stash feat/tidy-no-stash)
advance_main "$tidy_no_stash_app" upstream.txt latest
printf 'opt-out payload\n' > "$tidy_no_stash_app/opt-out.txt"
tidy_no_stash_before=$(local_tip "$tidy_no_stash_app")
tidy_no_stash_remote=${tidy_no_stash_app%/scan/app}/origin.git
tidy_no_stash_remote_before=$(remote_tip "$tidy_no_stash_remote" feat/tidy-no-stash)
"$root/bin/gsl-tidy" --cwd "${tidy_no_stash_app%/app}" --no-stash-dirty > "$tmp/rebase-tidy-no-stash.out" 2>&1 </dev/null
check 'gsl-tidy opt-out skips dirty updates' grep -q 'Skip checkout: dirty worktree' "$tmp/rebase-tidy-no-stash.out"
check 'gsl-tidy opt-out leaves local branch and work unchanged' bash -c 'test -f "$1/opt-out.txt" && test "$(git -C "$1" rev-parse HEAD)" = "$2"' _ "$tidy_no_stash_app" "$tidy_no_stash_before"
check 'gsl-tidy opt-out does not push' test "$(remote_tip "$tidy_no_stash_remote" feat/tidy-no-stash)" = "$tidy_no_stash_remote_before"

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

# Dirty submodule contents are not captured by the superproject stash.
git init -q --bare -b main "$tmp/submodule-origin.git"
git init -q -b main "$tmp/submodule-seed"
printf 'submodule base\n' > "$tmp/submodule-seed/file"
git -C "$tmp/submodule-seed" add file
git -C "$tmp/submodule-seed" commit -q -m base
git -C "$tmp/submodule-seed" remote add origin "$tmp/submodule-origin.git"
git -C "$tmp/submodule-seed" push -q -u origin main
submodule_app=$(make_push_fixture rebase-dirty-submodule feat/dirty-submodule)
submodule_fixture=${submodule_app%/scan/app}
submodule_origin=$submodule_fixture/origin.git
git -C "$submodule_app" -c protocol.file.allow=always submodule add "$tmp/submodule-origin.git" deps/library
git -C "$submodule_app" add .gitmodules deps/library
git -C "$submodule_app" commit -q -m 'add test submodule'
git -C "$submodule_app" push -q origin feat/dirty-submodule
advance_main "$submodule_app" upstream.txt latest
printf 'modified submodule\n' >> "$submodule_app/deps/library/file"
printf 'untracked submodule\n' > "$submodule_app/deps/library/untracked.txt"
submodule_tip=$(local_tip "$submodule_app")
submodule_remote_before=$(remote_tip "$submodule_origin" feat/dirty-submodule)
submodule_stash_before=$(git -C "$submodule_app" reflog show --format='%H' refs/stash 2>/dev/null || true)
"$rebase" --cwd "${submodule_app%/app}" > "$tmp/rebase-dirty-submodule.out" 2>&1 </dev/null
check 'dirty submodule contents skip dirty update' grep -q 'dirty submodule contents cannot be safely stashed' "$tmp/rebase-dirty-submodule.out"
check 'dirty submodule files and branch tip remain unchanged' bash -c 'test "$(git -C "$1" rev-parse HEAD)" = "$2" && grep -q "modified submodule" "$1/deps/library/file" && test -f "$1/deps/library/untracked.txt"' _ "$submodule_app" "$submodule_tip"
check 'dirty submodule skip leaves stash unchanged' test "$(git -C "$submodule_app" reflog show --format='%H' refs/stash 2>/dev/null || true)" = "$submodule_stash_before"
check 'dirty submodule skip does not push' test "$(remote_tip "$submodule_origin" feat/dirty-submodule)" = "$submodule_remote_before"

dry_app=$(make_push_fixture rebase-dirty-dry feat/dirty-dry)
advance_main "$dry_app" upstream.txt latest
printf 'dry-run payload\n' > "$dry_app/dry.txt"
dry_before=$(local_tip "$dry_app")
dry_remote_before=$(remote_tip "${dry_app%/scan/app}/origin.git" feat/dirty-dry)
"$rebase" --cwd "${dry_app%/app}" --dry-run > "$tmp/rebase-dirty-dry.out" 2>&1 </dev/null
check 'dirty dry run reports a local stash update' grep -q 'Would stash, rebase' "$tmp/rebase-dirty-dry.out"
check 'dirty dry run leaves checkout and stash unchanged' bash -c 'test -f "$1/dry.txt" && test "$(git -C "$1" rev-parse HEAD)" = "$2" && test "$(git -C "$1" reflog show --format="%H" refs/stash 2>/dev/null || true)" = ""' _ "$dry_app" "$dry_before"
check 'dirty dry run leaves remote branch unchanged' test "$(remote_tip "${dry_app%/scan/app}/origin.git" feat/dirty-dry)" = "$dry_remote_before"

clean_flag_app=$(make_push_fixture rebase-stash-clean-flag feat/stash-clean-flag)
advance_main "$clean_flag_app" upstream.txt latest
clean_flag_remote_before=$(remote_tip "${clean_flag_app%/scan/app}/origin.git" feat/stash-clean-flag)
"$rebase" --cwd "${clean_flag_app%/app}" --stash-dirty > "$tmp/rebase-stash-clean-flag.out" 2>&1 </dev/null
check 'stash-dirty keeps clean-branch push behavior' bash -c 'git -C "$1" merge-base --is-ancestor "$2" HEAD && test "$(git -C "$1" rev-parse HEAD)" != "$3"' _ "$clean_flag_app" "$(git -C "${clean_flag_app%/scan/app}/origin.git" rev-parse refs/heads/main)" "$clean_flag_remote_before"
check 'stash-dirty pushes eligible clean branches' test "$(remote_tip "${clean_flag_app%/scan/app}/origin.git" feat/stash-clean-flag)" = "$(local_tip "$clean_flag_app")"

# Dirty updates preserve the staged/unstaged split, untracked files, and pre-existing stash identity.
reported_stash_oid() {
    awk '/Preserved stash OID/ { value=$4; sub(/;$/, "", value); print value; exit }
        /Dropped exact stash/ { value=$NF; sub(/\.$/, "", value); print value; exit }' "$1"
}
reported_stash_ref() {
    awk '/exact reference/ { value=$7; sub(/\.$/, "", value); print value; exit }' "$1"
}

stash_app=$(make_push_fixture rebase-stash-dirty feat/stash-dirty)
stash_fixture=${stash_app%/scan/app}
stash_origin=$stash_fixture/origin.git
printf 'saved before GSL-25\n' >> "$stash_app/feature.txt"
git -C "$stash_app" stash push -q -m prior-stash
prior_stash=$(git -C "$stash_app" rev-parse refs/stash)
advance_main "$stash_app" upstream.txt latest
printf 'staged value\n' > "$stash_app/shared.txt"
git -C "$stash_app" add shared.txt
printf 'staged then unstaged value\n' > "$stash_app/shared.txt"
printf 'staged only\n' > "$stash_app/staged-only.txt"
git -C "$stash_app" add staged-only.txt
printf 'unstaged only\n' >> "$stash_app/feature.txt"
printf 'untracked content\n' > "$stash_app/untracked.txt"
ln -s untracked.txt "$stash_app/untracked-link"
printf 'ignored.txt\n' >> "$stash_app/.git/info/exclude"
printf 'ignored content\n' > "$stash_app/ignored.txt"
stash_remote_before=$(remote_tip "$stash_origin" feat/stash-dirty)
if ! "$root/bin/gsl-tidy" --cwd "$stash_fixture/scan" > "$tmp/rebase-stash-dirty.out" 2>&1 </dev/null; then
    printf 'FAIL dirty update command failed:\n'
    cat "$tmp/rebase-stash-dirty.out"
    exit 1
fi
stash_new_oid=$(reported_stash_oid "$tmp/rebase-stash-dirty.out")
check 'gsl-tidy exposes and completes a dirty local update' grep -q 'restored staged, unstaged, and untracked changes' "$tmp/rebase-stash-dirty.out"
check 'dirty update rebases onto upstream main' bash -c 'git -C "$1" cat-file -e HEAD:upstream.txt' _ "$stash_app"
check 'dirty update leaves its remote branch unchanged' test "$(remote_tip "$stash_origin" feat/stash-dirty)" = "$stash_remote_before"
check 'staged and unstaged edits to one file remain split' bash -c 'test "$(git -C "$1" show :shared.txt)" = "staged value" && test "$(cat "$1/shared.txt")" = "staged then unstaged value"' _ "$stash_app"
check 'staged-only tracked content remains staged' bash -c 'test "$(git -C "$1" show :staged-only.txt)" = "staged only"' _ "$stash_app"
check 'unstaged tracked content is restored' grep -q 'unstaged only' "$stash_app/feature.txt"
check 'non-ignored untracked content is restored' grep -q 'untracked content' "$stash_app/untracked.txt"
check 'untracked symlink is restored' bash -c 'test -L "$1/untracked-link" && test "$(readlink "$1/untracked-link")" = untracked.txt' _ "$stash_app"
check 'ignored files are excluded from the stash and remain untouched' grep -q 'ignored content' "$stash_app/ignored.txt"
stash_new_ref=$(reported_stash_ref "$tmp/rebase-stash-dirty.out")
check 'pre-existing stash remains below the preserved update stash' bash -c 'test "$(git -C "$1" reflog show --format="%H" refs/stash)" = "$(printf "%s\\n%s" "$2" "$3")"' _ "$stash_app" "$stash_new_oid" "$prior_stash"
check 'successful update retains its exact stash reference' bash -c 'test -n "$1" && test -n "$3" && test "$(git -C "$2" rev-parse "$3")" = "$1"' _ "$stash_new_oid" "$stash_app" "$stash_new_ref"
check 'dirty update reports no push' grep -q 'without pushing' "$tmp/rebase-stash-dirty.out"

# Upstream edits to another line must not make the restored local patch look different.
snapshot_app=$(make_multiline_fixture rebase-snapshot feat/snapshot)
snapshot_fixture=${snapshot_app%/scan/app}
snapshot_origin=$snapshot_fixture/origin.git
advance_main "$snapshot_app" shared.txt $'one\ntwo\nthree\nFOUR'
printf 'ONE\ntwo\nthree\nfour\n' > "$snapshot_app/shared.txt"
git -C "$snapshot_app" add shared.txt
printf 'ONE\nTWO\nthree\nfour\n' > "$snapshot_app/shared.txt"
snapshot_remote_before=$(remote_tip "$snapshot_origin" feat/snapshot)
if ! "$rebase" --cwd "${snapshot_app%/app}" > "$tmp/rebase-snapshot.out" 2>&1 </dev/null; then
    printf 'FAIL non-overlapping upstream edit blocked dirty restoration:\n'
    cat "$tmp/rebase-snapshot.out"
    exit 1
fi
snapshot_oid=$(reported_stash_oid "$tmp/rebase-snapshot.out")
snapshot_ref=$(reported_stash_ref "$tmp/rebase-snapshot.out")
check 'non-overlapping upstream edit and local work are both restored' bash -c 'test "$(git -C "$1" show :shared.txt)" = "$(printf "ONE\\ntwo\\nthree\\nFOUR")" && test "$(cat "$1/shared.txt")" = "$(printf "ONE\\nTWO\\nthree\\nFOUR\\n")"' _ "$snapshot_app"
check 'non-overlapping upstream edit is applied to the local branch' bash -c 'git -C "$1" cat-file -e HEAD:shared.txt && git -C "$1" show HEAD:shared.txt | grep -qx FOUR' _ "$snapshot_app"
check 'non-overlapping dirty update leaves remote branch unchanged' test "$(remote_tip "$snapshot_origin" feat/snapshot)" = "$snapshot_remote_before"
check 'non-overlapping dirty update keeps its exact recovery stash' bash -c 'test -n "$1" && test "$(git -C "$2" rev-parse "$3")" = "$1"' _ "$snapshot_oid" "$snapshot_app" "$snapshot_ref"

# A recorded exact rerere resolution is reused; dirty work is restored locally without a push.
dirty_rerere_app=$(make_push_fixture rebase-dirty-rerere feat/dirty-rerere)
printf 'feature version\n' > "$dirty_rerere_app/shared.txt"
git -C "$dirty_rerere_app" add shared.txt
git -C "$dirty_rerere_app" commit -q -m 'feature conflict'
git -C "$dirty_rerere_app" push -q origin feat/dirty-rerere
advance_main "$dirty_rerere_app" shared.txt 'main version'
git -C "$dirty_rerere_app" fetch -q origin
if git -C "$dirty_rerere_app" -c rerere.enabled=true rebase --no-autostash origin/main > "$tmp/dirty-rerere-seed.out" 2>&1; then
    printf 'FAIL expected dirty rerere fixture to conflict while recording its resolution\n'
    exit 1
fi
printf 'safe recorded resolution\n' > "$dirty_rerere_app/shared.txt"
git -C "$dirty_rerere_app" add shared.txt
git -C "$dirty_rerere_app" -c rerere.enabled=true rerere > /dev/null 2>&1
git -C "$dirty_rerere_app" rebase --abort
printf 'untracked rerere payload\n' > "$dirty_rerere_app/rerere-untracked.txt"
dirty_rerere_remote=${dirty_rerere_app%/scan/app}/origin.git
dirty_rerere_remote_before=$(remote_tip "$dirty_rerere_remote" feat/dirty-rerere)
if ! "$rebase" --cwd "${dirty_rerere_app%/app}" > "$tmp/rebase-dirty-rerere.out" 2>&1 </dev/null; then
    printf 'FAIL exact-rerere dirty update failed:\n'
    cat "$tmp/rebase-dirty-rerere.out"
    exit 1
fi
check 'exact recorded rerere resolution permits dirty local update' bash -c 'test "$(git -C "$1" show HEAD:shared.txt)" = "safe recorded resolution"' _ "$dirty_rerere_app"
check 'rerere dirty update restores untracked work' grep -q 'untracked rerere payload' "$dirty_rerere_app/rerere-untracked.txt"
check 'rerere dirty update does not push' test "$(remote_tip "$dirty_rerere_remote" feat/dirty-rerere)" = "$dirty_rerere_remote_before"

# A new update conflict aborts the rebase and hands off the exact preserved stash.
dirty_conflict_app=$(make_push_fixture rebase-dirty-conflict feat/dirty-conflict)
printf 'feature version\n' > "$dirty_conflict_app/shared.txt"
git -C "$dirty_conflict_app" add shared.txt
git -C "$dirty_conflict_app" commit -q -m 'feature conflict'
git -C "$dirty_conflict_app" push -q origin feat/dirty-conflict
advance_main "$dirty_conflict_app" shared.txt 'main version'
printf 'local payload\n' > "$dirty_conflict_app/recovery.txt"
dirty_conflict_fixture=${dirty_conflict_app%/scan/app}
dirty_conflict_origin=$dirty_conflict_fixture/origin.git
dirty_conflict_tip=$(local_tip "$dirty_conflict_app")
dirty_conflict_remote=$(remote_tip "$dirty_conflict_origin" feat/dirty-conflict)
if "$rebase" --cwd "$dirty_conflict_fixture/scan" --stash-dirty > "$tmp/rebase-dirty-conflict.out" 2>&1 </dev/null; then
    dirty_conflict_status=0
else
    dirty_conflict_status=$?
fi
dirty_conflict_oid=$(reported_stash_oid "$tmp/rebase-dirty-conflict.out")
dirty_conflict_ref=$(reported_stash_ref "$tmp/rebase-dirty-conflict.out")
check 'new rebase conflict stops for recovery' test "$dirty_conflict_status" -ne 0
check 'new rebase conflict preserves exact stash reference' bash -c 'test -n "$1" && test "$(git -C "$2" rev-parse "$3")" = "$1"' _ "$dirty_conflict_oid" "$dirty_conflict_app" "$dirty_conflict_ref"
check 'new rebase conflict reports the recovery command' grep -q 'stash apply --index' "$tmp/rebase-dirty-conflict.out"
check 'new rebase conflict aborts to the original branch tip' test "$(local_tip "$dirty_conflict_app")" = "$dirty_conflict_tip"
check 'new rebase conflict leaves remote feature tip unchanged' test "$(remote_tip "$dirty_conflict_origin" feat/dirty-conflict)" = "$dirty_conflict_remote"
dirty_conflict_state=$(git -C "$dirty_conflict_app" rev-parse --absolute-git-dir)/gsl-rebase-stash-dirty.lock/state
grep -Ev '^(oid|ref)=' "$dirty_conflict_state" > "$tmp/rebase-dirty-conflict.partial-state"
mv "$tmp/rebase-dirty-conflict.partial-state" "$dirty_conflict_state"
if "$rebase" --cwd "$dirty_conflict_fixture/scan" --stash-dirty > "$tmp/rebase-dirty-conflict-lock.out" 2>&1 </dev/null; then
    dirty_conflict_lock_status=0
else
    dirty_conflict_lock_status=$?
fi
check 'recovery lock refuses another update' test "$dirty_conflict_lock_status" -ne 0
check 'recovery lock reconstructs exact stash identity' grep -q "Preserved stash OID $dirty_conflict_oid; exact reference $dirty_conflict_ref" "$tmp/rebase-dirty-conflict-lock.out"
check 'new rebase conflict keeps work recoverable from exact stash' bash -c 'git -C "$1" stash apply --index "$2" >/dev/null 2>&1 && grep -q "local payload" "$1/recovery.txt"' _ "$dirty_conflict_app" "$dirty_conflict_ref"

# A stash-restore conflict retains the stash and never pushes or deletes branches.
restore_conflict_app=$(make_push_fixture rebase-restore-conflict feat/restore-conflict)
advance_main "$restore_conflict_app" shared.txt 'upstream version'
printf 'local dirty version\n' > "$restore_conflict_app/shared.txt"
printf 'keep this payload\n' > "$restore_conflict_app/recovery.txt"
restore_conflict_fixture=${restore_conflict_app%/scan/app}
restore_conflict_origin=$restore_conflict_fixture/origin.git
restore_conflict_tip=$(local_tip "$restore_conflict_app")
restore_conflict_remote=$(remote_tip "$restore_conflict_origin" feat/restore-conflict)
if "$rebase" --cwd "$restore_conflict_fixture/scan" --stash-dirty --auto-cleanup > "$tmp/rebase-restore-conflict.out" 2>&1 </dev/null; then
    restore_conflict_status=0
else
    restore_conflict_status=$?
fi
restore_conflict_oid=$(reported_stash_oid "$tmp/rebase-restore-conflict.out")
restore_conflict_ref=$(reported_stash_ref "$tmp/rebase-restore-conflict.out")
check 'restore conflict fails closed' test "$restore_conflict_status" -ne 0
check 'restore conflict keeps exact stash and recovery context' bash -c 'test -n "$1" && test "$(git -C "$2" rev-parse "$3")" = "$1" && grep -q "phase=restoring" "$(git -C "$2" rev-parse --absolute-git-dir)/gsl-rebase-stash-dirty.lock/state"' _ "$restore_conflict_oid" "$restore_conflict_app" "$restore_conflict_ref"
check 'restore conflict does not push the feature branch' test "$(remote_tip "$restore_conflict_origin" feat/restore-conflict)" = "$restore_conflict_remote"
check 'restore conflict does not delete the feature branch' bash -c 'git -C "$1" show-ref --verify --quiet refs/heads/feat/restore-conflict' _ "$restore_conflict_app"
check 'restore conflict reports exact safe recovery reference' grep -q "exact reference $restore_conflict_ref" "$tmp/rebase-restore-conflict.out"
check 'restore conflict warns before reapplying the stash' grep -q 'before applying the stash again' "$tmp/rebase-restore-conflict.out"

# Existing Git locks, worktree locks, active operations, protected/ambiguous branches, and remote divergence skip dirty updates.
git -C "$locked_app" worktree lock "$locked_worktree"
locked_dirty_file=$locked_worktree/locked-dirty.txt
printf 'locked payload\n' > "$locked_dirty_file"
locked_stash_before=$(git -C "$locked_worktree" reflog show --format='%H' refs/stash 2>/dev/null || true)
"$rebase" --cwd "$locked_fixture/scan" --stash-dirty > "$tmp/rebase-locked-dirty.out" 2>&1 </dev/null
check 'locked dirty worktree is skipped' grep -q 'worktree is locked' "$tmp/rebase-locked-dirty.out"
check 'locked dirty worktree and stash remain unchanged' bash -c 'test -f "$1" && test "$(git -C "$2" reflog show --format="%H" refs/stash 2>/dev/null || true)" = "$3"' _ "$locked_dirty_file" "$locked_worktree" "$locked_stash_before"
git -C "$locked_app" worktree unlock "$locked_worktree"

mkdir -p "$active_git_dir/rebase-merge"
active_dirty_file=$active_app/active-dirty.txt
printf 'active payload\n' > "$active_dirty_file"
"$rebase" --cwd "${active_app%/app}" --stash-dirty > "$tmp/rebase-active-dirty.out" 2>&1 </dev/null
check 'active Git operation skips dirty update' grep -q 'Git operation or lock in progress' "$tmp/rebase-active-dirty.out"
check 'active Git operation leaves dirty file and tip unchanged' bash -c 'test -f "$1" && test "$(git -C "$2" rev-parse HEAD)" = "$3"' _ "$active_dirty_file" "$active_app" "$active_before"
rm -rf "$active_git_dir/rebase-merge"

occupied_app=$(make_push_fixture rebase-occupied feat/occupied)
occupied_git_dir=$(git -C "$occupied_app" rev-parse --absolute-git-dir)
mkdir "$occupied_git_dir/gsl-rebase-stash-dirty.lock"
printf 'phase=manual-recovery\nmessage=manual-occupied\n' > "$occupied_git_dir/gsl-rebase-stash-dirty.lock/state"
printf 'occupied payload\n' > "$occupied_app/occupied.txt"
occupied_before=$(local_tip "$occupied_app")
if "$rebase" --cwd "${occupied_app%/app}" --stash-dirty > "$tmp/rebase-occupied.out" 2>&1 </dev/null; then
    occupied_status=0
else
    occupied_status=$?
fi
check 'occupied recovery lock skips dirty update' test "$occupied_status" -ne 0
check 'occupied recovery lock is reported' grep -q 'recovery lock exists' "$tmp/rebase-occupied.out"
check 'occupied dirty checkout remains unchanged' bash -c 'test -f "$1" && test "$(git -C "$2" rev-parse HEAD)" = "$3"' _ "$occupied_app/occupied.txt" "$occupied_app" "$occupied_before"

protected_dirty=$protected_app/protected-dirty.txt
printf 'protected payload\n' > "$protected_dirty"
protected_stash_before=$(git -C "$protected_app" reflog show --format='%H' refs/stash 2>/dev/null || true)
"$rebase" --cwd "${protected_app%/app}" --stash-dirty > "$tmp/rebase-protected-dirty.out" 2>&1 </dev/null
check 'protected dirty branch is skipped before stash' grep -q 'protected branch' "$tmp/rebase-protected-dirty.out"
check 'protected branch stays dirty with stash stack unchanged' bash -c 'test -f "$1" && test "$(git -C "$2" reflog show --format="%H" refs/stash 2>/dev/null || true)" = "$3"' _ "$protected_dirty" "$protected_app" "$protected_stash_before"

ambiguous_dirty=$ambiguous_app/ambiguous-dirty.txt
printf 'ambiguous payload\n' > "$ambiguous_dirty"
"$rebase" --cwd "${ambiguous_app%/app}" --stash-dirty > "$tmp/rebase-ambiguous-dirty.out" 2>&1 </dev/null
check 'ambiguous dirty upstream is skipped before stash' grep -q 'unambiguous upstream remote' "$tmp/rebase-ambiguous-dirty.out"
check 'ambiguous branch remains dirty' test -f "$ambiguous_dirty"

remote_only_dirty=$remote_only_app/remote-only-dirty.txt
printf 'remote divergence payload\n' > "$remote_only_dirty"
remote_only_stash_before=$(git -C "$remote_only_app" reflog show --format='%H' refs/stash 2>/dev/null || true)
"$rebase" --cwd "${remote_only_app%/app}" --stash-dirty > "$tmp/rebase-remote-only-dirty.out" 2>&1 </dev/null
check 'remote-diverged dirty branch is skipped before stash' grep -q 'contains commits not present in local' "$tmp/rebase-remote-only-dirty.out"
check 'remote-diverged checkout stays dirty and stash unchanged' bash -c 'test -f "$1" && test "$(git -C "$2" reflog show --format="%H" refs/stash 2>/dev/null || true)" = "$3"' _ "$remote_only_dirty" "$remote_only_app" "$remote_only_stash_before"

# Simulate a failed stash and interruption just after stash, update, and restore boundaries.
mkdir "$tmp/interrupt-bin"
printf '%s\n' \
    '#!/bin/bash' \
    'real_git=${GSL_REAL_GIT:?}' \
    'command_line=" $* "' \
    'if [[ ${GSL_INTERRUPT_AT:-} == stash-fail && ${1:-} == stash && ${2:-} == push ]]; then exit 42; fi' \
    'if [[ ${GSL_INTERRUPT_AT:-} == stash && ${1:-} == stash && ${2:-} == push ]]; then' \
    '    "$real_git" "$@"' \
    '    status=$?' \
    '    if [[ $status -eq 0 ]]; then kill -TERM "$PPID"; exit 143; fi' \
    '    exit "$status"' \
    'fi' \
    'if [[ ${GSL_INTERRUPT_AT:-} == update && "$command_line" == *" rebase "* && "$command_line" != *" --abort "* && "$command_line" != *" --continue "* ]]; then' \
    '    "$real_git" "$@"' \
    '    status=$?' \
    '    if [[ $status -eq 0 ]]; then kill -TERM "$PPID"; exit 143; fi' \
    '    exit "$status"' \
    'fi' \
    'if [[ ${GSL_INTERRUPT_AT:-} == restore && "$command_line" == *" stash apply "* ]]; then' \
    '    "$real_git" "$@"' \
    '    status=$?' \
    '    if [[ $status -eq 0 ]]; then kill -TERM "$PPID"; exit 143; fi' \
    '    exit "$status"' \
    'fi' \
    'if [[ ${GSL_INTERRUPT_AT:-} == stash-hard && ${1:-} == stash && ${2:-} == push ]]; then' \
    '    "$real_git" "$@"' \
    '    status=$?' \
    '    if [[ $status -eq 0 ]]; then kill -KILL "$PPID"; exit 137; fi' \
    '    exit "$status"' \
    'fi' \
    'if [[ ${GSL_INTERRUPT_AT:-} == restore-alter && "$command_line" == *" stash apply "* ]]; then' \
    '    "$real_git" "$@"' \
    '    status=$?' \
    '    if [[ $status -eq 0 ]]; then printf "altered\\n" > "$GSL_ALTER_PATH"; fi' \
    '    exit "$status"' \
    'fi' \
    'exec "$real_git" "$@"' > "$tmp/interrupt-bin/git"
chmod +x "$tmp/interrupt-bin/git"
stash_fail_app=$(make_push_fixture rebase-stash-fail feat/stash-fail)
advance_main "$stash_fail_app" upstream.txt latest
printf 'preserve failed stash payload\n' > "$stash_fail_app/stash-fail.txt"
stash_fail_origin=${stash_fail_app%/scan/app}/origin.git
stash_fail_remote_before=$(remote_tip "$stash_fail_origin" feat/stash-fail)
stash_fail_before=$(local_tip "$stash_fail_app")
if GSL_REAL_GIT="$(command -v git)" GSL_INTERRUPT_AT=stash-fail PATH="$tmp/interrupt-bin:$PATH" \
    "$rebase" --cwd "${stash_fail_app%/app}" --stash-dirty > "$tmp/rebase-stash-fail.out" 2>&1 </dev/null; then
    stash_fail_status=0
else
    stash_fail_status=$?
fi
stash_fail_git_dir=$(git -C "$stash_fail_app" rev-parse --absolute-git-dir)
check 'failed stash creation reports failure' test "$stash_fail_status" -ne 0
check 'failed stash creation leaves checkout and stash unchanged' bash -c 'test -f "$1/stash-fail.txt" && test "$(git -C "$1" rev-parse HEAD)" = "$2" && test "$(git -C "$1" reflog show --format="%H" refs/stash 2>/dev/null || true)" = "" && test ! -e "$3/gsl-rebase-stash-dirty.lock"' _ "$stash_fail_app" "$stash_fail_before" "$stash_fail_git_dir"
check 'failed stash creation does not push' test "$(remote_tip "$stash_fail_origin" feat/stash-fail)" = "$stash_fail_remote_before"
for interrupt_at in stash update restore; do
    interrupt_app=$(make_push_fixture "rebase-interrupt-$interrupt_at" "feat/interrupt-$interrupt_at")
    advance_main "$interrupt_app" upstream.txt latest
    printf 'interrupt payload\n' > "$interrupt_app/interrupt.txt"
    interrupt_origin=${interrupt_app%/scan/app}/origin.git
    interrupt_remote_before=$(remote_tip "$interrupt_origin" "feat/interrupt-$interrupt_at")
    if GSL_REAL_GIT="$(command -v git)" GSL_INTERRUPT_AT="$interrupt_at" PATH="$tmp/interrupt-bin:$PATH" \
        "$rebase" --cwd "${interrupt_app%/app}" --stash-dirty > "$tmp/rebase-interrupt-$interrupt_at.out" 2>&1 </dev/null; then
        interrupt_status=0
    else
        interrupt_status=$?
    fi
    interrupt_oid=$(reported_stash_oid "$tmp/rebase-interrupt-$interrupt_at.out")
    interrupt_ref=$(reported_stash_ref "$tmp/rebase-interrupt-$interrupt_at.out")
    interrupt_git_dir=$(git -C "$interrupt_app" rev-parse --absolute-git-dir)
    check "$interrupt_at TERM interruption reports failure" test "$interrupt_status" -ne 0
    check "$interrupt_at TERM interruption is reported" grep -q 'interrupted by TERM' "$tmp/rebase-interrupt-$interrupt_at.out"
    check "$interrupt_at TERM interruption preserves exact stash" bash -c 'test -n "$1" && test "$(git -C "$2" rev-parse "$3")" = "$1" && test -f "$4/state"' _ "$interrupt_oid" "$interrupt_app" "$interrupt_ref" "$interrupt_git_dir/gsl-rebase-stash-dirty.lock"
    check "$interrupt_at TERM interruption never pushes" test "$(remote_tip "$interrupt_origin" "feat/interrupt-$interrupt_at")" = "$interrupt_remote_before"
done

mismatch_app=$(make_push_fixture rebase-snapshot-mismatch feat/snapshot-mismatch)
advance_main "$mismatch_app" upstream.txt latest
printf 'expected restore content\n' > "$mismatch_app/restore-check.txt"
mismatch_remote=${mismatch_app%/scan/app}/origin.git
mismatch_remote_before=$(remote_tip "$mismatch_remote" feat/snapshot-mismatch)
if GSL_REAL_GIT="$(command -v git)" GSL_INTERRUPT_AT=restore-alter GSL_ALTER_PATH="$mismatch_app/restore-check.txt" PATH="$tmp/interrupt-bin:$PATH" \
    "$rebase" --cwd "${mismatch_app%/app}" --stash-dirty > "$tmp/rebase-snapshot-mismatch.out" 2>&1 </dev/null; then
    mismatch_status=0
else
    mismatch_status=$?
fi
mismatch_oid=$(reported_stash_oid "$tmp/rebase-snapshot-mismatch.out")
mismatch_ref=$(reported_stash_ref "$tmp/rebase-snapshot-mismatch.out")
mismatch_git_dir=$(git -C "$mismatch_app" rev-parse --absolute-git-dir)
check 'snapshot mismatch stops the update after successful stash apply' bash -c 'test "$1" -ne 0 && grep -q "snapshot does not match" "$2"' _ "$mismatch_status" "$tmp/rebase-snapshot-mismatch.out"
check 'snapshot mismatch warns against automatic stash reapplication' grep -q 'Restoration may have started or completed' "$tmp/rebase-snapshot-mismatch.out"
check 'snapshot mismatch retains the exact stash and verification lock' bash -c 'test -n "$1" && test "$(git -C "$2" rev-parse "$3")" = "$1" && grep -q "phase=verifying" "$4/gsl-rebase-stash-dirty.lock/state"' _ "$mismatch_oid" "$mismatch_app" "$mismatch_ref" "$mismatch_git_dir"
check 'snapshot mismatch leaves the restoration visible for manual review' grep -q altered "$mismatch_app/restore-check.txt"
check 'snapshot mismatch does not push' test "$(remote_tip "$mismatch_remote" feat/snapshot-mismatch)" = "$mismatch_remote_before"

hard_interrupt_app=$(make_push_fixture rebase-interrupt-hard feat/interrupt-hard)
advance_main "$hard_interrupt_app" upstream.txt latest
printf 'hard interruption payload\n' > "$hard_interrupt_app/hard.txt"
if GSL_REAL_GIT="$(command -v git)" GSL_INTERRUPT_AT=stash-hard PATH="$tmp/interrupt-bin:$PATH" \
    "$rebase" --cwd "${hard_interrupt_app%/app}" --stash-dirty > "$tmp/rebase-interrupt-hard.out" 2>&1 </dev/null; then
    hard_interrupt_status=0
else
    hard_interrupt_status=$?
fi
hard_interrupt_git_dir=$(git -C "$hard_interrupt_app" rev-parse --absolute-git-dir)
hard_interrupt_oid=$(git -C "$hard_interrupt_app" rev-parse refs/stash)
if "$rebase" --cwd "${hard_interrupt_app%/app}" > "$tmp/rebase-interrupt-hard-retry.out" 2>&1 </dev/null; then
    hard_retry_status=0
else
    hard_retry_status=$?
fi
check 'hard interruption leaves a recoverable stash and lock' bash -c 'test "$1" -ne 0 && test -n "$2" && test -f "$3/gsl-rebase-stash-dirty.lock/state"' _ "$hard_interrupt_status" "$hard_interrupt_oid" "$hard_interrupt_git_dir"
check 'hard interruption retry reports the exact stash OID' grep -q "Preserved stash OID $hard_interrupt_oid" "$tmp/rebase-interrupt-hard-retry.out"
check 'hard interruption recovery command uses the OID, not a missing ref' bash -c 'test "$1" -ne 0 && grep -Fq "stash apply --index $2" "$3" && ! grep -Fq "refs/gsl-rebase/stash-dirty" "$3"' _ "$hard_retry_status" "$hard_interrupt_oid" "$tmp/rebase-interrupt-hard-retry.out"

# Installed copies are symlinks, so the tools must find lib/ through them.
mkdir "$tmp/bin"
DEST_DIR="$tmp/bin" "$root/setup.sh" > /dev/null
check 'gsl-tidy help shows dirty updates are the default' bash -c '"$1" --help | grep -q "default"' _ "$root/bin/gsl-tidy"
check 'gsl-tidy help exposes the dirty-update opt-out' bash -c '"$1" --help | grep -q -- "--no-stash-dirty"' _ "$root/bin/gsl-tidy"
check 'gsl-rebase help shows dirty updates are the default' bash -c '"$1" --help | grep -q "default"' _ "$rebase"
check 'gsl-rebase help exposes the dirty-update opt-out' bash -c '"$1" --help | grep -q -- "--no-stash-dirty"' _ "$rebase"
check 'installs gsl-tidy as a symlink' test -L "$tmp/bin/gsl-tidy"
check 'gsl-tidy runs through its symlink' bash -c 'cd / && "$1" --help | grep -q "^Usage: gsl-tidy"' _ "$tmp/bin/gsl-tidy"
check 'gsl-rebase runs through its symlink' bash -c 'cd / && "$1" --dry-run --cwd "$2" >/dev/null 2>&1' _ "$tmp/bin/gsl-rebase" "$tmp/scan2"

# Cleanup revalidation. A local gh stub changes state during an evidence lookup, after the
# candidate passed every preview check. A fake SSH transport serves git@github.com from disposable
# repositories, and the git wrapper can change state just before a chosen Git command.
mkdir "$tmp/cleanup-bin"
cat > "$tmp/cleanup-bin/git" <<'STUB'
#!/bin/bash
[[ ! -f "$GSL_FIXTURE/before-git.sh" ]] || source "$GSL_FIXTURE/before-git.sh"
exec "${GSL_REAL_GIT:?}" "$@"
STUB
cat > "$tmp/cleanup-bin/gh" <<'STUB'
#!/bin/bash
[[ " $* " == *' head=test:feat/x '* ]] || exit 0
cat "$GSL_FIXTURE/pulls"
lookups=$(( $(cat "$GSL_FIXTURE/lookups" 2>/dev/null || echo 0) + 1 ))
echo "$lookups" > "$GSL_FIXTURE/lookups"
[[ $lookups -lt ${MUTATE_ON:-1} || -e "$GSL_FIXTURE/mutated" || ! -f "$GSL_FIXTURE/mutate.sh" ]] && exit 0
bash -e "$GSL_FIXTURE/mutate.sh" > "$GSL_FIXTURE/mutate.log" 2>&1 < /dev/null && touch "$GSL_FIXTURE/mutated"
exit 0
STUB
cat > "$tmp/cleanup-bin/ssh" <<'STUB'
#!/bin/bash
# Git runs: ssh git@github.com "git-upload-pack 'test/app'"
read -r command repository <<< "${@: -1}"
repository=${repository//\'/}
name=${repository##*/}
[[ "$name" != app ]] || name=origin
exec "$command" "$GSL_FIXTURE/$name.git"
STUB
chmod +x "$tmp/cleanup-bin/git" "$tmp/cleanup-bin/gh" "$tmp/cleanup-bin/ssh"
real_git=$(command -v git)

# feat/x is squash-merged, so only the stubbed pull request proves it was merged.
make_cleanup_fixture() {
    fixture=$tmp/cleanup-$1
    app=$fixture/scan/app
    wt=$fixture/scan/zz-wt
    mkdir -p "$fixture/scan"
    git init -q --bare -b main "$fixture/origin.git"
    git clone -q "$fixture/origin.git" "$app" 2>/dev/null
    git -C "$app" checkout -q -b main
    echo base > "$app/file"
    git -C "$app" add file
    git -C "$app" commit -q -m base
    git -C "$app" push -q -u origin main
    topic feat/x x.txt
    git -C "$app" merge -q --squash feat/x > /dev/null
    git -C "$app" commit -q -m 'squash x'
    git -C "$app" push -q origin main
    printf '%s\t%s\n' "$(git -C "$app" rev-parse feat/x)" "$(git -C "$app" rev-parse main)" > "$fixture/pulls"
    git -C "$app" worktree add -q "$wt" feat/x
    git -C "$app" remote set-url origin git@github.com:test/app
    mkdir "$fixture/tmp"
}
before_git() {
    printf '%s\n' "$1" > "$fixture/before-git.sh"
}
on_lookup() {
    printf '%s\n' \
        'fixture=$GSL_FIXTURE; app=$fixture/scan/app; wt=$fixture/scan/zz-wt; gitdir=$app/.git/worktrees/zz-wt' \
        "$1" > "$fixture/mutate.sh"
}
run_cleanup() {
    local tool=$1
    GSL_REAL_GIT=$real_git GSL_FIXTURE=$fixture PATH="$tmp/cleanup-bin:$PATH" \
        TMPDIR="$fixture/tmp" GIT_ALLOW_PROTOCOL=ssh \
        GIT_SSH_COMMAND="$tmp/cleanup-bin/ssh" GIT_SSH_VARIANT=simple \
        "$root/bin/$tool" --cwd "$fixture/scan" --auto-cleanup "${@:2}" > "$fixture/out" 2>&1 </dev/null || true
}
kept_after_change() {
    local path=$1 reason=$2
    [[ -e "$fixture/mutated" && -d "$path" ]] && registered "$path" &&
        local_branch feat/x && remote_branch feat/x && grep -q "$reason" "$fixture/out"
}
# The branch helpers above read origin from $tmp; point them at the current fixture instead.
remote_branch() { git --git-dir="$fixture/origin.git" show-ref --verify --quiet "refs/heads/$1"; }

make_cleanup_fixture eligible
run_cleanup gsl-tidy
check 'eligible squash-merged worktree is removed after revalidation' bash -c 'test ! -e "$1"' _ "$wt"
check 'eligible worktree registration is gone' unregistered "$wt"
check 'eligible local branch is deleted' no_local_branch feat/x
check 'eligible remote branch is deleted' no_remote_branch feat/x

while IFS='|' read -r name reason change; do
    make_cleanup_fixture "$name"
    on_lookup "$change"
    run_cleanup gsl-tidy
    check "$name change after lookup keeps the worktree and branches" kept_after_change "$wt" "$reason"
    [[ ! -d "$wt/hidden" ]] || chmod 755 "$wt/hidden"
done <<'SCENARIOS'
staged|uncommitted changes|echo staged > "$wt/staged"; git -C "$wt" add staged
unstaged|uncommitted changes|echo unstaged >> "$wt/x.txt"
untracked|uncommitted changes|echo untracked > "$wt/untracked"
locked|registration changed|git -C "$app" worktree lock "$wt"
operation|Git operation or lock|mkdir "$gitdir/rebase-merge"
index-lock|Git operation or lock|touch "$gitdir/index.lock"
recovery-lock|recovery lock exists|mkdir "$gitdir/gsl-rebase-stash-dirty.lock"
changed-tip|branch or tip changed|git -C "$wt" commit -q --allow-empty -m later
failed-status|could not check|echo junk > "$gitdir/index"
unreadable|incomplete status check|mkdir "$wt/hidden"; echo data > "$wt/hidden/file"; chmod 000 "$wt/hidden"
replaced|not the registered checkout|mv "$wt" "$fixture/elsewhere"; mkdir "$wt"
stale-evidence|could not reconfirm merge evidence|: > "$fixture/pulls"
rewound-main|could not reconfirm merge evidence|git --git-dir="$fixture/origin.git" update-ref refs/heads/main "$(git -C "$app" rev-parse main~1)"
SCENARIOS

make_cleanup_fixture switched
on_lookup 'git -C "$wt" switch -q -c feat/other'
run_cleanup gsl-tidy
check 'switched worktree and its former branches are kept' kept_after_change "$wt" 'Keep branch feat/x'

make_cleanup_fixture moved
on_lookup 'git -C "$app" worktree move "$wt" "$fixture/scan/moved"'
run_cleanup gsl-tidy
check 'moved worktree and branches are kept' kept_after_change "$fixture/scan/moved" 'missing directory'

make_cleanup_fixture missing
on_lookup 'mv "$wt" "$fixture/elsewhere"'
run_cleanup gsl-tidy
check 'worktree that goes missing keeps its registration and branches' bash -c 'test -e "$1/mutated" && test -d "$1/elsewhere"' _ "$fixture"
check 'missing worktree is still registered' registered "$wt"
check 'missing worktree keeps local and remote branches' bash -c 'git -C "$1" show-ref -q refs/heads/feat/x && git --git-dir="$2" show-ref -q refs/heads/feat/x' _ "$app" "$fixture/origin.git"

# Stale registrations are removed one at a time. zz-wt sorts last, so the lookup runs after every
# stale registration was already selected.
make_cleanup_fixture stale
for name in gone back relocked advanced holder/under other broken; do
    git -C "$app" worktree add -q -b "stale/${name##*/}" "$fixture/scan/$name" main
done
rm -rf "$fixture/scan/gone" "$fixture/scan/back" "$fixture/scan/relocked" "$fixture/scan/advanced" "$fixture/scan/holder"
rm "$fixture/scan/broken/.git"
on_lookup 'mkdir "$fixture/scan/back"
git -C "$app" worktree lock "$fixture/scan/relocked"
git -C "$app" update-ref refs/heads/stale/advanced "$(git -C "$app" commit-tree -p main -m later "main^{tree}")"
ln -s "$fixture/nowhere" "$fixture/scan/holder"
mv "$fixture/scan/other" "$fixture/other-moved"'
run_cleanup gsl-tidy
check 'stale scenario applied its changes' test -e "$fixture/mutated"
check 'eligible stale registration is pruned' unregistered "$fixture/scan/gone"
check 'branch of the pruned registration is deleted' no_local_branch stale/gone
check 'eligible worktree is removed alongside stale ones' unregistered "$wt"
for name in back relocked advanced holder/under; do
    check "$name was selected for pruning before it changed" grep -q "^Stale worktree registration: .*/$name\$" "$fixture/out"
    check "$name registration is preserved" registered "$fixture/scan/$name"
    check "$name branch is preserved" local_branch "stale/${name##*/}"
done
check 'registration that went stale after inspection is preserved' registered "$fixture/scan/other"
check 'registration with an existing directory is preserved' registered "$fixture/scan/broken"

# Branch deletion rechecks evidence and the tip, and leases the remote deletion.
branch_fixture() {
    make_cleanup_fixture "$1"
    git -C "$app" worktree remove "$wt"
    on_lookup "$2"
    run_cleanup gsl-rebase
}
branch_fixture local-tip 'git -C "$app" update-ref refs/heads/feat/x "$(git -C "$app" commit-tree -p feat/x -m later "feat/x^{tree}")"'
check 'local branch that advanced during lookup is kept' local_branch feat/x
check 'advanced local branch is reported' grep -q 'refs/heads/feat/x changed since inspection' "$fixture/out"
branch_fixture remote-tip 'git --git-dir="$fixture/origin.git" update-ref refs/heads/feat/x "$(git --git-dir="$fixture/origin.git" commit-tree -p feat/x -m later "feat/x^{tree}")"'
check 'remote branch that advanced during lookup is kept by the lease' remote_branch feat/x
branch_fixture branch-evidence ': > "$fixture/pulls"'
check 'stale evidence keeps the local branch' local_branch feat/x
check 'stale evidence keeps the remote branch' remote_branch feat/x

# The tip is compared and deleted in one step, and a branch another worktree is using stays.
make_cleanup_fixture late-tip-delete
git -C "$app" worktree remove "$wt"
before_git 'if [[ " $* " == *" refs/heads/feat/x "* && " $* " == *" -d "* ]] || [[ ${1:-} == branch && ${2:-} == -D ]]; then
    "$GSL_REAL_GIT" update-ref refs/heads/feat/x "$("$GSL_REAL_GIT" commit-tree -p feat/x -m late "feat/x^{tree}")"
    touch "$GSL_FIXTURE/mutated"
fi'
run_cleanup gsl-rebase
check 'local branch that advances just before deletion is kept' bash -c 'test -e "$1/mutated" && test "$(git -C "$1/scan/app" log -1 --format=%s feat/x)" = late' _ "$fixture"
for state in rebase-merge/head-name BISECT_START; do
    make_cleanup_fixture "in-use-${state%%/*}"
    git -C "$wt" switch -q --detach
    mkdir -p "$app/.git/worktrees/zz-wt/$(dirname -- "$state")"
    value=refs/heads/feat/x
    [[ "$state" != BISECT_START ]] || value=feat/x
    echo "$value" > "$app/.git/worktrees/zz-wt/$state"
    run_cleanup gsl-rebase
    check "branch a worktree is using through $state is kept" local_branch feat/x
done

# A default branch that moves while the final lookup runs invalidates that lookup.
export MUTATE_ON=2
rewind='git --git-dir="$fixture/origin.git" update-ref refs/heads/main "$(git -C "$app" rev-parse main~1)"'
make_cleanup_fixture late-rewind
on_lookup "$rewind"
run_cleanup gsl-tidy
check 'main rewound during the final lookup keeps the worktree' kept_after_change "$wt" 'could not reconfirm'
branch_fixture late-rewind-branch "$rewind"
check 'main rewound during the final lookup keeps the local branch' local_branch feat/x
unset MUTATE_ON

make_cleanup_fixture failed-listing
on_lookup ':'
before_git 'if [[ ${1:-} == worktree && ${2:-} == list && -e "$GSL_FIXTURE/mutated" ]]; then
    "$GSL_REAL_GIT" "$@"
    exit 1
fi'
run_cleanup gsl-tidy
check 'failed registration listing keeps the worktree' kept_after_change "$wt" 'registration changed or could not be read'

# Removing a registration also deletes its Git directory, so state held there keeps it.
stale_state() {
    local name=$1 when=$2 state=$3 change
    make_cleanup_fixture "stale-$name"
    git -C "$app" worktree add -q -b stale/r "$fixture/scan/r" main
    mv "$fixture/scan/r" "$fixture/elsewhere"
    change='admin=$app/.git/worktrees/r; mkdir -p "$(dirname -- "$admin/'$state'")"; echo state > "$admin/'$state'"'
    if [[ "$when" == before ]]; then
        app=$app bash -c "$change"
    else
        on_lookup "$change"
    fi
    run_cleanup gsl-tidy
    check "stale registration with $state $when preview keeps its state" test -f "$app/.git/worktrees/r/$state"
    check "stale registration with $state $when preview keeps its branch" local_branch stale/r
}
for when in before after; do
    stale_state "recovery-$when" "$when" gsl-rebase-stash-dirty.lock/state
    stale_state "merge-$when" "$when" MERGE_HEAD
    stale_state "lock-$when" "$when" index.lock
done

for flag in assume-unchanged skip-worktree; do
    make_cleanup_fixture "$flag"
    on_lookup 'git -C "$wt" update-index --'"$flag"' x.txt; echo precious >> "$wt/x.txt"'
    run_cleanup gsl-tidy
    check "edit hidden by $flag keeps the worktree" kept_after_change "$wt" 'can hide edits'
done

# Remote deletion goes only to the URL that supplied the evidence.
remote_only_fixture() {
    make_cleanup_fixture "$1"
    git -C "$app" worktree remove "$wt"
    git -C "$app" branch -q -D feat/x
    git clone -q --mirror "$fixture/origin.git" "$fixture/other.git"
    git --git-dir="$fixture/other.git" update-ref refs/heads/main "$(git -C "$app" rev-parse main~1)"
}
other_branch() { git --git-dir="$fixture/other.git" show-ref --verify --quiet refs/heads/feat/x; }
for lookup in 1 2; do
    remote_only_fixture "push-url-$lookup"
    export MUTATE_ON=$lookup
    on_lookup 'git -C "$app" config remote.origin.pushurl git@github.com:test/other'
    run_cleanup gsl-rebase
    check "push URL changed during lookup $lookup keeps the other repository branch" other_branch
    check "push URL changed during lookup $lookup keeps the evidence repository branch" remote_branch feat/x
done
unset MUTATE_ON
remote_only_fixture push-url-at-push
before_git 'if [[ " $* " == *" push "* ]]; then "$GSL_REAL_GIT" config remote.origin.pushurl git@github.com:test/other; fi'
run_cleanup gsl-rebase
check 'push URL changed just before deletion does not redirect it' other_branch
check 'deletion still reaches the verified repository' no_remote_branch feat/x

remote_only_fixture late-occupancy
export MUTATE_ON=2
on_lookup 'git -C "$app" worktree add -q -b feat/x "$wt" origin/feat/x'
run_cleanup gsl-rebase
check 'branch checked out during the final lookup keeps the remote branch' remote_branch feat/x
unset MUTATE_ON

make_cleanup_fixture unrecorded
on_lookup 'git -C "$wt" switch -q -c feat/other; chmod 400 "$fixture"/tmp/gsl-tidy-kept.*'
run_cleanup gsl-tidy
check 'unrecorded kept branch is not deleted' kept_after_change "$wt" 'Keep branch feat/x'

remote_only_fixture rewrite-at-push
before_git 'if [[ " $* " == *" push "* ]]; then "$GSL_REAL_GIT" config url.git@github.com:test/other.insteadOf git@github.com:test/app; fi'
run_cleanup gsl-rebase
check 'URL rewrite added just before deletion does not redirect it' other_branch
check 'a redirected deletion is refused' remote_branch feat/x

remote_only_fixture user-hook
printf '#!/bin/sh\necho "$1" > "%s"\nexit 1\n' "$fixture/hook-remote" > "$app/.git/hooks/pre-push"
chmod +x "$app/.git/hooks/pre-push"
run_cleanup gsl-rebase
check 'the repository pre-push hook still guards deletion' remote_branch feat/x
check 'the repository pre-push hook sees the remote name' grep -qx origin "$fixture/hook-remote"

# A tracking ref can be a symbolic alias, so deletion must not be followed into its target.
remote_only_fixture tracking-symref
git -C "$app" config remote.origin.fetch '+refs/heads/main:refs/remotes/origin/main'
git -C "$app" worktree add -q -b hold "$fixture/hold" "$(git --git-dir="$fixture/origin.git" rev-parse feat/x)"
git -C "$app" symbolic-ref refs/remotes/origin/feat/x refs/heads/hold
run_cleanup gsl-rebase
check 'remote topic behind a tracking symref is deleted' no_remote_branch feat/x
check 'local branch behind a tracking symref is kept' local_branch hold

make_cleanup_fixture late-checkout
git -C "$app" worktree remove "$wt"
before_git 'if [[ ${1:-} == update-ref && " $* " == *" -d refs/heads/feat/x "* ]]; then
    "$GSL_REAL_GIT" worktree add -q "$GSL_FIXTURE/late" feat/x
fi'
run_cleanup gsl-rebase
check 'branch checked out just before deletion is kept' local_branch feat/x
check 'the late checkout still has its commit' git -C "$fixture/late" rev-parse --verify --quiet HEAD

make_cleanup_fixture failed-discovery
before_git 'if [[ ${1:-} == worktree && ${2:-} == list && ! -e "$GSL_FIXTURE/mutated" ]]; then
    "$GSL_REAL_GIT" "$@"
    "$GSL_REAL_GIT" -C "$GSL_FIXTURE/scan/zz-wt" switch -q -c feat/other
    touch "$GSL_FIXTURE/mutated"
    exit 1
fi'
run_cleanup gsl-tidy
check 'failed first listing deletes no branches' kept_after_change "$wt" 'no branches will be deleted'

# A missing checkout can still have staged work in its Git directory.
stale_fixture() {
    make_cleanup_fixture "$1"
    git -C "$app" worktree add -q -b stale/r "$fixture/scan/r" main
    echo '*.local' >> "$app/.git/info/exclude"
    echo secret > "$fixture/scan/r/keep.local"
    mv "$fixture/scan/r" "$fixture/elsewhere"
}
stage_stale='echo staged > "$fixture/elsewhere/staged"
git --git-dir="$app/.git/worktrees/r" --work-tree="$fixture/elsewhere" add "$fixture/elsewhere/staged"'
staged_kept() { git --git-dir="$app/.git/worktrees/r" diff --cached --name-only HEAD | grep -qx staged; }
stale_fixture staged-before
fixture=$fixture app=$app bash -c "$stage_stale"
run_cleanup gsl-tidy
check 'stale registration with staged work is kept' staged_kept
check 'stale registration with staged work keeps its branch' local_branch stale/r
stale_fixture staged-after
on_lookup "$stage_stale"
run_cleanup gsl-tidy
check 'work staged after preview keeps the stale registration' staged_kept

# The last check runs on the moved-aside Git directory, so these changes land after every earlier one.
stale_fixture restored
before_git 'if [[ ${1:-} == diff-index && ${GIT_DIR:-} == */gsl-tidy-pruning/* && -d "$GSL_FIXTURE/elsewhere" ]]; then
    mv "$GSL_FIXTURE/elsewhere" "$GSL_FIXTURE/scan/r"
fi'
run_cleanup gsl-tidy
check 'checkout restored during removal keeps its ignored files' test -f "$fixture/scan/r/keep.local"
check 'checkout restored during removal keeps its registration' registered "$fixture/scan/r"
check 'restored checkout still works' git -C "$fixture/scan/r" status --porcelain

stale_fixture eligible-stale
run_cleanup gsl-tidy
check 'eligible stale registration is removed' unregistered "$fixture/scan/r"
check 'removing a registration never touches the moved checkout' test -f "$fixture/elsewhere/keep.local"
check 'removal leaves no holding directory' bash -c 'test ! -e "$1/.git/gsl-tidy-pruning"' _ "$app"

make_cleanup_fixture relative
if git -C "$app" worktree add -q --relative-paths -b stale/rel "$fixture/scan/rel" main 2>/dev/null; then
    rm -rf "$fixture/scan/rel"
    run_cleanup gsl-tidy
    check 'eligible relative-path registration is removed' unregistered "$fixture/scan/rel"
    check 'branch of the relative-path registration is deleted' no_local_branch stale/rel
fi

# Git silently ignores a hook it cannot execute, so remote deletion needs a guard that can run.
remote_only_fixture no-exec-guard
mkdir "$fixture/noexec"
printf '#!/bin/sh\nexit 0\n' > "$fixture/noexec/chmod"
chmod +x "$fixture/noexec/chmod"
(PATH="$fixture/noexec:$PATH"; run_cleanup gsl-rebase)
check 'an unexecutable guard keeps the remote branch' remote_branch feat/x
check 'an unexecutable guard is reported' grep -q 'cannot execute' "$fixture/out"

# A detached HEAD can be the only reference to its commits, so its registration stays.
make_cleanup_fixture detached-stale
git -C "$app" worktree add -q --detach "$fixture/scan/d" main
git -C "$fixture/scan/d" commit -q --allow-empty -m only-here
mv "$fixture/scan/d" "$fixture/elsewhere"
run_cleanup gsl-tidy
check 'stale detached registration is kept' registered "$fixture/scan/d"

# The repository pre-push hook runs with the repository's own hook configuration.
remote_only_fixture nested-hook
git -C "$app" tag keep main
printf '#!/bin/sh\ngit update-ref -d refs/tags/keep\n' > "$app/.git/hooks/pre-push"
printf '#!/bin/sh\n[ "$1" != prepared ] || ! grep -q refs/tags/keep\n' > "$app/.git/hooks/reference-transaction"
chmod +x "$app/.git/hooks/pre-push" "$app/.git/hooks/reference-transaction"
run_cleanup gsl-rebase
check 'hooks still apply to Git commands inside pre-push' git -C "$app" rev-parse --verify --quiet refs/tags/keep
check 'a vetoed pre-push keeps the remote branch' remote_branch feat/x

# Locks are checked after the slower final checks.
for step in --no-optional-locks worktree; do
    make_cleanup_fixture "late-lock-${step#--no-optional-}"
    on_lookup ':'
    before_git 'if [[ ${1:-} == '"$step"' && -e "$GSL_FIXTURE/mutated" ]]; then
    "$GSL_REAL_GIT" "$@"
    status=$?
    mkdir -p "$GSL_FIXTURE/scan/app/.git/worktrees/zz-wt/gsl-rebase-stash-dirty.lock"
    exit "$status"
fi'
    run_cleanup gsl-tidy
    check "recovery lock created during the final $step call keeps the worktree" kept_after_change "$wt" 'recovery lock exists'
done

# A stale registration that is not removed keeps its branch, even if it is pruned later in the run.
make_cleanup_fixture declined-stale
git -C "$app" worktree add -q -b stale/r "$fixture/scan/r" main
rm -rf "$fixture/scan/r"
before_git 'if [[ ${1:-} == for-each-ref && " $* " == *"%(objectname)%09%(refname)"* ]]; then
    "$GSL_REAL_GIT" worktree prune
fi'
run_cleanup gsl-tidy --dry-run
check 'branch of a stale registration left in place is not offered for deletion' \
    bash -c 'grep -q "Keep branch stale/r" "$1" && ! grep -q "Merged local branch: stale/r" "$1"' _ "$fixture/out"

# A failed purge must leave the registration intact, not only keep the branch for this run.
for cause in refused partial; do
    # Root can remove the non-writable directory, so the partial case cannot fail there.
    [[ "$cause" == refused ]] || (( EUID != 0 )) || continue
    make_cleanup_fixture "failed-removal-$cause"
    git -C "$app" worktree add -q -b stale/r "$fixture/scan/r" main
    rm -rf "$fixture/scan/r"
    admin=$app/.git/worktrees/r
    if [[ "$cause" == refused ]]; then
        mkdir "$fixture/rmbin"
        printf '%s\n' '#!/bin/bash' '[[ " $* " != *gsl-tidy-pruning* ]] || exit 1' 'exec /bin/rm "$@"' \
            > "$fixture/rmbin/rm"
        chmod +x "$fixture/rmbin/rm"
        (PATH="$fixture/rmbin:$PATH"; run_cleanup gsl-tidy)
    else
        mkdir "$admin/extra"
        echo data > "$admin/extra/file"
        chmod 500 "$admin/extra"
        run_cleanup gsl-tidy
    fi
    check "$cause purge keeps the stale registration" registered "$fixture/scan/r"
    check "$cause purge keeps the registration metadata" test -f "$admin/HEAD" -a -f "$admin/index"
    check "$cause purge keeps the branch" local_branch stale/r
    chmod -R u+w "$app/.git"
done

make_cleanup_fixture unusual-path
unusual_path=$fixture/scan/$'line\nwith\037separator'
git -C "$app" worktree move "$wt" "$unusual_path"
wt=$unusual_path
run_cleanup gsl-tidy
check 'worktree with newline and unit separator is removed safely' absent "$wt"
check 'unusual worktree path is no longer registered' unregistered "$wt"
check 'branch of unusual worktree is deleted after removal' no_local_branch feat/x

printf '\n'
if (( failures )); then
    printf '%d check(s) failed. Output of the cleanup run:\n' "$failures"
    cat "$tmp/run.out"
    exit 1
fi
printf 'All checks passed.\n'
