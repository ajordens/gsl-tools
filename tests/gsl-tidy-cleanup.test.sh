#!/bin/bash
# Exercise conservative worktree and branch cleanup on disposable repositories.

set -euo pipefail

root=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
source "$root/tests/lib/gsl-test-support.sh"
test_setup "$root"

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
    app=$fixture/scan/${2:-app}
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
    run_scoped "$tool" --cwd "$fixture/scan" --auto-cleanup "${@:2}"
}
run_scoped() {
    local tool=$1 status=0
    GSL_REAL_GIT=$real_git GSL_FIXTURE=$fixture PATH="$tmp/cleanup-bin:$PATH" \
        ORCA_CLI_COMMAND="$root/tests/lib/gsl-test-orca.cjs" GSL_ORCA_TEST_REPO="$app" \
        TMPDIR="$fixture/tmp" GIT_ALLOW_PROTOCOL=ssh \
        GIT_SSH_COMMAND="$tmp/cleanup-bin/ssh" GIT_SSH_VARIANT=simple \
        "$root/bin/$tool" "${@:2}" > "$fixture/out" 2>&1 </dev/null || status=$?
    printf '%s\n' "$status" > "$fixture/status"
}
kept_after_change() {
    local path=$1 reason=$2
    [[ -e "$fixture/mutated" && -d "$path" ]] && registered "$path" &&
        local_branch feat/x && remote_branch feat/x && grep -q "$reason" "$fixture/out"
}
# The branch helpers above read origin from $tmp; point them at the current fixture instead.
remote_branch() { git --git-dir="$fixture/origin.git" show-ref --verify --quiet "refs/heads/$1"; }

make_cleanup_fixture eligible
run_scoped gsl-tidy --repo-root "$app" --auto-cleanup
check 'eligible squash-merged worktree is removed after revalidation in exact mode' bash -c 'test ! -e "$1"' _ "$wt"
check 'eligible worktree registration is gone' unregistered "$wt"
check 'eligible local branch is deleted' no_local_branch feat/x
check 'eligible remote branch is deleted' no_remote_branch feat/x

make_cleanup_fixture protected-branches
(
    cd -- "$app"
    git config --add gsl.protectedBranch 'release/*'
    git branch production main~1
    git branch release/current main~1
    git push -q "$fixture/origin.git" production release/current
)
run_cleanup gsl-tidy
for branch in production release/current; do
    check "protected branch $branch stays locally" local_branch "$branch"
    check "protected branch $branch stays on origin" remote_branch "$branch"
done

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
    CDPATH=. run_cleanup gsl-rebase
    check "branch a worktree is using through $state is kept with CDPATH set" local_branch feat/x
done

# A default branch that moves while the final lookup runs invalidates that lookup.
export MUTATE_ON=2
branch_fixture late-protection 'git -C "$app" config --add gsl.protectedBranch "feat/*"'
check 'branch protected during final evidence lookup stays locally' local_branch feat/x
check 'branch protected during final evidence lookup stays on origin' remote_branch feat/x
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

make_cleanup_fixture failed-scan
mkdir "$fixture/find-bin"
printf '%s\n' '#!/bin/bash' "printf './app/.git\\0'" 'exit 1' > "$fixture/find-bin/find"
chmod +x "$fixture/find-bin/find"
before_git 'if [[ ${1:-} == fetch ]]; then touch "$GSL_FIXTURE/fetched"; fi'
PATH="$fixture/find-bin:$PATH" run_cleanup gsl-tidy
check 'partial discovery reports failure' grep -qx 1 "$fixture/status"
check 'partial discovery stops before fetching' absent "$fixture/fetched"
check 'partial discovery does not remove a worktree it found' registered "$wt"
check 'partial discovery keeps the local branch' local_branch feat/x
check 'partial discovery keeps the remote branch' remote_branch feat/x

# Only the rebase pass sees an incomplete find of its own. It must not act on the partial list.
git -C "$app" worktree remove "$wt"
PATH="$fixture/find-bin:$PATH" run_cleanup gsl-rebase
check 'partial rebase discovery reports failure' grep -qx 1 "$fixture/status"
check 'partial rebase discovery stops before fetching' absent "$fixture/fetched"
check 'partial rebase discovery keeps the local branch' local_branch feat/x
check 'partial rebase discovery keeps the remote branch' remote_branch feat/x

# Tidy's successful inventory cannot authorize deletions after a failed second scan.
printf '%s\n' '#!/bin/bash' 'if [[ ! -e "$GSL_FIXTURE/first-scan" ]]; then' \
    '    touch "$GSL_FIXTURE/first-scan"' '    exec "$GSL_REAL_FIND" "$@"' 'fi' \
    "printf './app/.git\\0'" 'exit 1' > "$fixture/find-bin/find"
GSL_REAL_FIND=$(command -v find) PATH="$fixture/find-bin:$PATH" run_cleanup gsl-tidy
check 'partial second discovery reports failure' grep -qx 1 "$fixture/status"
check 'partial second discovery keeps the local branch' local_branch feat/x
check 'partial second discovery keeps the remote branch' remote_branch feat/x

make_cleanup_sibling() {
    sibling=$fixture/scan/sibling
    git init -q --bare -b main "$fixture/other.git"
    git -C "$app" push -q "$fixture/other.git" main
    git clone -q "$fixture/other.git" "$sibling"
    git -C "$sibling" branch unused main
    git -C "$sibling" push -q origin unused
    git -C "$sibling" remote set-url origin git@github.com:test/other
}
sibling_local_branch() { git -C "$sibling" show-ref --verify --quiet refs/heads/unused; }
sibling_remote_branch() { git --git-dir="$fixture/other.git" show-ref --verify --quiet refs/heads/unused; }

make_cleanup_fixture exact-roots $'app with space\n'
make_cleanup_sibling
mv -- "$sibling" "$app/nested"
sibling=$app/nested
printf 'nested/\n' >> "$app/.git/info/exclude"
mkdir "$fixture/find-bin" "$app/subdir" "$fixture/not-a-repo"
printf '%s\n' '#!/bin/bash' 'touch "$GSL_FIXTURE/scanned"' 'exit 1' > "$fixture/find-bin/find"
chmod +x "$fixture/find-bin/find"
before_git 'if [[ ${1:-} == fetch ]]; then printf "%s\0" "$PWD" >> "$GSL_FIXTURE/fetches"; fi'
PATH="$fixture/find-bin:$PATH" run_scoped gsl-tidy --repo-root "$app" --dry-run --no-stash-dirty
check 'exact preview succeeds without recursive discovery in either phase' grep -qx 0 "$fixture/status"
check 'exact preview never invokes find' absent "$fixture/scanned"
printf '%s\0%s\0' "$app" "$app" > "$fixture/expected"
check 'exact preview fetches only the selected root in both phases' cmp "$fixture/expected" "$fixture/fetches"
check 'exact preview reports the merged worktree without removing it' grep -q 'Merged worktree:' "$fixture/out"
check 'exact preview leaves the worktree registered' registered "$wt"
check 'exact preview leaves the local branch' local_branch feat/x
check 'exact preview leaves the remote branch' remote_branch feat/x

rm -- "$fixture/fetches"
run_scoped gsl-tidy --repo-root "$app" --repo-root "$sibling" --dry-run
check 'exact preview accepts two distinct roots even when one is nested' grep -qx 0 "$fixture/status"
printf '%s\0%s\0%s\0%s\0' "$app" "$sibling" "$app" "$sibling" > "$fixture/expected"
check 'exact preview processes both explicitly listed roots in both phases' cmp "$fixture/expected" "$fixture/fetches"
check 'exact preview leaves the explicitly listed nested local branch' sibling_local_branch
check 'exact preview leaves the explicitly listed nested remote branch' sibling_remote_branch

rm -- "$fixture/fetches"
run_scoped gsl-tidy --cwd "$fixture/scan" --dry-run
check 'default discovery still recurses into nested repositories' grep -Fxq '/nested ==' "$fixture/out"
rm -- "$fixture/fetches"
ln -s "$app" "$fixture/alias"
for tool in gsl-tidy gsl-rebase; do
    for invalid in "$app/subdir" "$app/." "$fixture/alias" "$fixture/missing" "$fixture/not-a-repo" "$fixture/origin.git" "$wt"; do
        run_scoped "$tool" --repo-root "$app" --repo-root "$invalid" --auto-cleanup
        check "$tool rejects mixed roots including $(basename -- "$invalid")" grep -qx 1 "$fixture/status"
        check "$tool does not fetch for rejected scope" absent "$fixture/fetches"
    done
    run_scoped "$tool" --repo-root "$app" --cwd "$fixture/scan" --dry-run
    check "$tool rejects combining exact and recursive scopes" grep -qx 2 "$fixture/status"
    run_scoped "$tool" --repo-root
    check "$tool rejects a missing exact root operand" grep -qx 2 "$fixture/status"
done
run_scoped gsl-tidy --repo-root "$app" --candidates
check 'tidy rejects exact scope combined with the directory-based Orca report' grep -qx 2 "$fixture/status"
check 'invalid scopes do not fetch' absent "$fixture/fetches"
check 'invalid scopes leave the worktree registered' registered "$wt"
check 'invalid scopes leave the local branch' local_branch feat/x
check 'invalid scopes leave the remote branch' remote_branch feat/x

make_cleanup_fixture exact-roots-redirect
make_cleanup_sibling
before_git 'if [[ ${1:-} == fetch && "$PWD" == "$GSL_FIXTURE/scan/app" ]]; then
    mv -- "$GSL_FIXTURE/scan/sibling" "$GSL_FIXTURE/redirected"
    ln -s -- "$GSL_FIXTURE/redirected" "$GSL_FIXTURE/scan/sibling"
elif [[ ${1:-} == fetch ]]; then
    touch "$GSL_FIXTURE/redirect-fetched"
fi'
run_scoped gsl-tidy --repo-root "$app" --repo-root "$sibling" --dry-run
check 'exact tidy reports a root that redirects between phases' grep -qx 1 "$fixture/status"
check 'exact tidy never fetches the redirected root' absent "$fixture/redirect-fetched"

make_cleanup_fixture exact-roots-occupancy
make_cleanup_sibling
mv -- "$sibling" "$wt/nested"
printf 'nested/\n' >> "$app/.git/info/exclude"
run_scoped gsl-tidy --repo-root "$app" --repo-root "$wt/nested" --dry-run
check 'exact preview keeps a worktree containing another selected root' grep -q 'contains a selected repository root' "$fixture/out"

make_cleanup_fixture failed-fetch
make_cleanup_sibling
before_git 'if [[ ${1:-} == fetch && "$PWD" == "$GSL_FIXTURE/scan/app" && ! -e "$GSL_FIXTURE/mutated" ]]; then
    "$GSL_REAL_GIT" -C "$GSL_FIXTURE/scan/zz-wt" switch -q -c feat/other
    touch "$GSL_FIXTURE/mutated"
    exit 1
fi'
run_cleanup gsl-tidy
check 'a failed fetch followed by a successful rebase scan does not delete branches' \
    kept_after_change "$wt" 'no branches will be deleted'
check 'a failed fetch reports failure' grep -qx 1 "$fixture/status"
check 'a successfully inventoried sibling keeps its local branch after a fetch failure' sibling_local_branch
check 'a successfully inventoried sibling keeps its remote branch after a fetch failure' sibling_remote_branch

make_cleanup_fixture incomplete-handoff
git -C "$app" worktree remove "$wt"
printf '%s\0\0%s\0%s\0' "$app/.git" "$app/.git" other > "$fixture/kept"
GSL_KEEP_BRANCHES_FILE="$fixture/kept" run_cleanup gsl-rebase
check 'a branch handoff without its completion marker keeps the local branch' local_branch feat/x
check 'a branch handoff without its completion marker keeps the remote branch' remote_branch feat/x

make_cleanup_fixture linked-only-scan
git -C "$wt" switch -q --detach
git -C "$app" branch unused main
git -C "$app" push -q "$fixture/origin.git" unused
run_cleanup gsl-tidy --cwd "$wt"
check 'a repository seen only by rebase keeps its local branch' local_branch unused
check 'a repository seen only by rebase keeps its remote branch' remote_branch unused

make_cleanup_fixture colliding-common-dirs
make_cleanup_sibling
mv -- "$sibling/.git" "$app/.git"$'\n'
ln -s -- "$app/.git"$'\n' "$fixture/git-alias"
printf 'gitdir: %s\n' "$fixture/git-alias" > "$sibling/.git"
run_cleanup gsl-tidy
check 'a Git directory ending in newline does not inherit cleanup coverage' grep -q 'Keep branch unused' "$fixture/out"
check 'the separate Git directory keeps its local branch' sibling_local_branch
check 'the separate Git directory keeps its remote branch' sibling_remote_branch

make_cleanup_fixture unusual-common-dir $'repo\nwith\037separator'
git -C "$app" worktree lock "$wt"
git -C "$app" branch unused main
git -C "$app" push -q "$fixture/origin.git" unused
run_cleanup gsl-tidy
check 'a kept record from a repository with unusual path bytes does not match another local branch' no_local_branch unused
check 'a kept record from a repository with unusual path bytes does not match another remote branch' no_remote_branch unused

make_cleanup_fixture trailing-newline-scan
git -C "$app" worktree remove "$wt"
mkdir "$fixture/scan"$'\n'
run_cleanup gsl-tidy --cwd "$fixture/scan"$'\n'
check 'a scan path ending in newline does not clean its sibling repository' local_branch feat/x
check 'a scan path ending in newline does not delete its sibling remote branch' remote_branch feat/x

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
CDPATH=. run_cleanup gsl-tidy
check 'eligible stale registration is removed with CDPATH set' unregistered "$fixture/scan/r"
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
