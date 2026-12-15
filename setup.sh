#!/usr/bin/env bash
# Install every executable in bin/ into ~/.local/bin as a symlink.
# An existing regular file at a destination is backed up before linking;
# existing links are refreshed to point at this checkout.
#
# Safe to re-run.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DEST_DIR="${DEST_DIR:-$HOME/.local/bin}"
DRY_RUN=0

case "${1:-}" in
  --dry-run) DRY_RUN=1 ;;
  -h|--help) sed -n '2,4p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  "") ;;
  *) echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
esac

[[ -d "$SCRIPT_DIR/bin" ]] || { echo "ERROR: $SCRIPT_DIR/bin not found" >&2; exit 1; }

run() {
  if [[ "$DRY_RUN" == "1" ]]; then
    printf 'DRY-RUN:'; printf ' %q' "$@"; printf '\n'
  else
    "$@"
  fi
}

run mkdir -p "$DEST_DIR"

shopt -s nullglob
found=0
for tool in "$SCRIPT_DIR"/bin/*; do
  [[ -f "$tool" && -x "$tool" ]] || continue
  found=1
  name="${tool##*/}"
  dest="$DEST_DIR/$name"
  if [[ -e "$dest" && ! -L "$dest" ]]; then
    backup="$dest.backup.$(date +%Y%m%d-%H%M%S)"
    echo "Backing up $dest -> $backup"
    run mv "$dest" "$backup"
  fi
  run ln -sfn "$tool" "$dest"
  [[ "$DRY_RUN" == "1" ]] || echo "Linked $dest -> $tool"
done

if [[ "$found" == "0" ]]; then
  echo "ERROR: no executable tools found in $SCRIPT_DIR/bin" >&2
  exit 1
fi
echo "Done."
