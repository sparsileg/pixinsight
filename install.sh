#!/usr/bin/env bash
# install.sh — link the scripts in bin/ into a folder on your PATH.
#
# Usage: ./install.sh [DIR]     (default ~/.local/bin)
# The links point into this clone, so edits and git pulls take effect without reinstalling.

set -euo pipefail
case "${1:-}" in
  -h|--help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  -*)        echo "error: unknown option: $1" >&2; exit 1 ;;
esac
(($# <= 1)) || { echo "error: give at most one folder" >&2; exit 1; }

root=$(dirname "$(realpath "$0")")
dest=${1:-$HOME/.local/bin}
mkdir -p "$dest"

status=0
for script in "$root"/bin/*.sh "$root"/bin/pyx; do
  link=$dest/${script##*/}
  if [[ -e $link || -L $link ]] && [[ $(realpath -m "$link") != "$script" ]]; then
    echo "skipped: $link already exists and isn't a link to this clone" >&2
    status=1
    continue
  fi
  ln -sfn "$script" "$link"
  echo "linked:  $link"
done
[[ :$PATH: == *:"$dest":* ]] || echo "note: $dest is not on your PATH" >&2
exit $status
