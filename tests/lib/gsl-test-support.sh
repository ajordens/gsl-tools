test_setup() {
    root=$1
    tmp=$(cd -P -- "$(mktemp -d)" && pwd)
    trap 'rm -rf "$tmp"' EXIT

    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid
    export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid

    failures=0
}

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
