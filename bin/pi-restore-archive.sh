#!/usr/bin/env bash
# pi-restore-archive.sh — restore a project from an archive copy made by pi-archive.sh: from the
# backup drive, Backblaze B2 or a work copy, all of it or only some items, checking
# every file before and after.
#
# Usage: pi-restore-archive.sh [options] PROJECT DEST
#   PROJECT                the project's name, as archived (e.g. IC410-Tadpoles)
#   DEST                   the folder to restore into, as DEST/PROJECT
#       --from WHERE       the copy to restore from: backup (default: PI_BACKUP_DIR/PROJECT),
#                          b2 (PI_B2_REMOTE/PROJECT), archive (the work copy,
#                          PI_ARCHIVE_DIR/PROJECT, kept only with pi-archive.sh --keep or after
#                          a failed run), or the path of an archive copy's folder
#       --only ITEM        restore only this item: a session folder, a top-level file such as
#                          final.xisf or processing-history.md (as the project had it, without
#                          .7z); give it again for more items
#       --check            only check the copy (each file's SHA-256 against its manifest),
#                          restoring nothing; from B2, the files are downloaded into DEST first
#   -n, --dry-run          show what would be restored, and exit
#   -h, --help
#
# Steps:
#   1. The copy's manifest, archive.json, must be whole: its archive digest must be its items'.
#      A copy holding archive.json.updating in its place was left half updated by a stopped
#      pi-archive.sh run: it is refused; restore from another copy, or finish it with
#      pi-archive.sh. The manifest is compared with the catalog's (PI_ARCHIVE_CATALOG): a copy
#      older or newer than the catalog's is only noted.
#   2. Each item to restore must not be in DEST/PROJECT already: nothing is ever overwritten.
#   3. From B2, the items' files are downloaded with rclone into DEST/PROJECT/.restore-work/.
#   4. Each item's file is read from the disk and must match its SHA-256 in the manifest.
#   5. Each item is restored into DEST/PROJECT/.restore-work/, checked, and only then moved into
#      DEST/PROJECT: a 7z item must have become exactly the files and folders the manifest
#      lists, each file with its size and CRC32; a copied file must have its SHA-256.
# The work folder is removed at the end; after a run that was stopped or failed, a download
# from B2 in it is kept, so the next run downloads only what is missing. The copy restored from
# is only read.
#
# One run at a time per project name, with pi-archive.sh too (see there); a dry run takes no
# lock.
#
# Exit codes: 0 ok, 1 usage/environment error, 3 the copy is damaged or incomplete (nothing
# restored), 4 an item did not restore exactly (it is left out of DEST/PROJECT), 5 the download
# from B2 failed.

#gui title "Restore archive"
#gui order 70
#gui section
#gui arg DEST folder "label=Restore to"
#gui project PROJECT
#gui nocwd
#gui option --only repeat fresh "label=Only these items"
#gui option --from top "label=Restore from" "choices=backup:Backup drive,b2:Backblaze B2,archive:Work copy" default=backup
#gui task "Check the backup drive's copy only" --from backup --check
#gui option --check "label=Check only"

{  # read in full before any of it runs, so editing this file can't break a run
set -euo pipefail
# shellcheck source=../lib/pi-common.sh
source "$(dirname "$(realpath "$0")")/../lib/pi-common.sh"
pis_load_config

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

from=backup only=() check=false dry=false args=()
while (($#)); do
  case "$1" in
    --from)       pis_need_value "$@"; from=$2; shift 2 ;;
    --only)       pis_need_value "$@"; only+=("$2"); shift 2 ;;
    --check)      check=true; shift ;;
    -n|--dry-run) dry=true; shift ;;
    -h|--help)    usage; exit 0 ;;
    -*)           usage >&2; pis_die "unknown option: $1" ;;
    *)            args+=("$1"); shift ;;
  esac
done
((${#args[@]} == 2)) || { usage >&2; pis_die "give the project's name and the folder to restore into"; }
project=${args[0]%/} dest=${args[1]}
[[ -n $project && $project != */* && $project != . && $project != .. ]] ||
  pis_die "give the project's name, not a path: $project"
command -v 7z >/dev/null || pis_die "7z is required (the 7zip package)"
command -v python3 >/dev/null || pis_die "python3 is required"
[[ -d $dest ]] || pis_die "no such folder: $dest"
target=$(realpath "$dest")/$project
work=$target/.restore-work

b2=""
case $from in
  archive)
    [[ -n ${PI_ARCHIVE_DIR:-} ]] || pis_die "--from archive: set PI_ARCHIVE_DIR in the config file"
    copy=$PI_ARCHIVE_DIR/$project ;;
  backup)
    [[ -n ${PI_BACKUP_DIR:-} ]] || pis_die "--from backup: set PI_BACKUP_DIR in the config file"
    [[ -d $PI_BACKUP_DIR ]] || pis_die "--from backup: $PI_BACKUP_DIR not found: is the backup drive plugged in and mounted?"
    copy=$PI_BACKUP_DIR/$project ;;
  b2)
    [[ -n ${PI_B2_REMOTE:-} ]] || pis_die "--from b2: set PI_B2_REMOTE in the config file"
    command -v rclone >/dev/null || pis_die "--from b2 needs rclone"
    b2=${PI_B2_REMOTE%/}/$project
    copy=$work/download ;;
  *)
    [[ -d $from ]] || pis_die "--from: give archive, backup, b2 or an archive copy's folder: $from"
    copy=$from
    [[ ${copy%/} == */"$project" ]] ||
      pis_die "--from $from: an archive copy's folder has the project's name, $project" ;;
esac
if [[ -z $b2 ]]; then
  [[ -d $copy ]] || pis_die "no archive copy of $project at $copy"
  copy=$(realpath "$copy")
  [[ $target != "$copy" && $target != "$copy"/* && $copy != "$target"/* ]] ||
    pis_die "can't restore into the archive copy itself: $target"
fi
echo "Restore from: ${b2:-$copy}" >&2
$check || echo "Restore into: $target" >&2
mt() { python3 -I "$PIS_ROOT/lib/archive-manifest.py" "$@"; }
$dry || pis_archive_lock "$project"   # a dry run only reads

human() { numfmt --to=iec --suffix=B "$1"; }
made_target=false
# shellcheck disable=SC2329  # run by trap, which ShellCheck misses inside { }
cleanup() {
  [[ -d $work ]] && rm -rf -- "$work/extract"
  if [[ -d $work ]] && [[ -z $(ls -A "$work") ]]; then rmdir -- "$work"; fi
  if $made_target && [[ -d $target ]] && [[ -z $(ls -A "$target") ]]; then rmdir -- "$target"; fi
}
trap cleanup EXIT
trap 'echo >&2; exit 130' INT TERM
mkwork() {  # make the work folder (and DEST/PROJECT if need be) on first use
  [[ -d $target ]] || { mkdir -p -- "$target" && made_target=true; }
  mkdir -p -- "$work/$1"
}

# --- 1. the manifest ----------------------------------------------------------------------
if [[ -n $b2 ]]; then
  listing=$(rclone lsf --max-depth 1 -- "$b2" 2>/dev/null) || pis_die "B2: could not list $b2"
  if ! grep -qx 'archive.json' <<<"$listing"; then
    grep -qx 'archive.json.updating' <<<"$listing" &&
      { echo "error: $b2 was left half updated by a stopped pi-archive.sh run (archive.json.updating);" \
          "restore from another copy, or finish it with pi-archive.sh --b2" >&2; exit 3; }
    pis_die "no archive copy of $project at $b2 (no archive.json)"
  fi
  $dry || mkwork download
  if $dry; then
    copy=$(mktemp -d "${TMPDIR:-/tmp}/pi-restore-archive.XXXXXX")
    trap 'rm -rf -- "$copy"; cleanup' EXIT
  fi
  rclone copyto -- "$b2/archive.json" "$copy/archive.json" || { echo "error: could not download $b2/archive.json" >&2; exit 5; }
elif [[ ! -f $copy/archive.json ]]; then
  [[ -f $copy/archive.json.updating ]] &&
    { echo "error: $copy was left half updated by a stopped pi-archive.sh run (archive.json.updating);" \
        "restore from another copy, or finish it with pi-archive.sh" >&2; exit 3; }
  pis_die "$copy is not an archive copy made by pi-archive.sh (no archive.json)"
fi

oargs=()
for o in "${only[@]}"; do oargs+=(--only "$o"); done
plan=$(mt restore-plan "$copy" --catalog "$PI_ARCHIVE_CATALOG" "${oargs[@]}") || exit $?
kinds=() files=() sizes=() names=()
while IFS=$'\t' read -r k f s n; do kinds+=("$k") files+=("$f") sizes+=("$s") names+=("$n"); done <<<"$plan"
for n in "${names[@]}"; do oargs+=(--only "$n"); done   # each item by name from here on

# --- 2. nothing overwritten -----------------------------------------------------------------
total=0 there=()
echo >&2
for i in "${!names[@]}"; do
  total=$((total + sizes[i]))
  if ! $check && [[ -e $target/${names[i]} || -L $target/${names[i]} ]]; then there+=("${names[i]}"); fi
  $check || printf '  %-8s %-48s %8s\n' restore "${names[i]}" "$(human "${sizes[i]}")" >&2
done
$check && echo "  ${#names[@]} item(s) to check" >&2
$check || echo "Restored size: $(human "$total")" >&2
if ((${#there[@]})); then
  echo "error: already in $target, and never overwritten; move them aside first, or leave them out with --only:" >&2
  printf '    %s\n' "${there[@]}" >&2
  exit 1
fi
$dry && { pis_result ok "Dry run: ${#names[@]} item(s) would be $($check && echo checked || echo restored)"; exit 0; }

if ! $check; then
  free=$(df -B1 --output=avail "$dest" | tail -1 | tr -d ' ')
  ((free > total)) || pis_die "not enough room in $dest: $(human "$free") free, $(human "$total") needed"
fi

# --- 3. download from B2 ------------------------------------------------------------------
if [[ -n $b2 ]]; then
  echo >&2
  echo "Downloading from B2..." >&2
  rclone_progress=(); pis_want_tool_progress && rclone_progress=(-P)
  if ! printf '%s\n' "${files[@]}" |
       rclone copy --files-from-raw - "${rclone_progress[@]}" -- "$b2" "$copy"; then
    echo "error: the download from B2 failed; run again to download the rest" >&2
    exit 5
  fi
fi

# --- 4. check the copy ----------------------------------------------------------------------
echo >&2
echo "Checking the copy, read from the disk..." >&2
if ! mt check-copy "$copy" "$copy" "${oargs[@]}"; then
  echo "error: the copy at ${b2:-$copy} is damaged (above); nothing restored. Restore those items from another copy (--from)." >&2
  exit 3
fi
if $check; then
  rm -rf -- "$work"
  echo "Checked: the copy is whole." >&2
  pis_result ok "Checked: the $from copy is whole"
  exit 0
fi

# --- 5. restore, check, move into place ---------------------------------------------------------
echo >&2
echo "Restoring..." >&2
mkwork extract
failed=0
for i in "${!names[@]}"; do
  n=${names[i]} f=${files[i]} x=$work/extract
  rm -rf -- "$x" && mkdir -- "$x"
  if [[ ${kinds[i]} == 7z ]]; then
    7z x -bd -bso0 -bsp0 -aoa -o"$x" -- "$copy/$f" || { echo "error: 7z could not extract $f" >&2; failed=$((failed + 1)); continue; }
  else
    cp -p -- "$copy/$f" "$x/$n" || { echo "error: could not copy $f" >&2; failed=$((failed + 1)); continue; }
  fi
  if mt check-restore "$copy" "$x" --only "$n"; then
    mv -- "$x/$n" "$target/$n"
  else
    failed=$((failed + 1))
  fi
done
rm -rf -- "$work/extract"
[[ -n $b2 ]] && ((failed == 0)) && rm -rf -- "$work/download"
echo >&2
if ((failed)); then
  echo "NOT restored: $failed item(s), left out of $target (above); restore them from another copy (--from)." >&2
  pis_result bad "NOT restored: $failed of ${#names[@]} item(s); restore them from another copy"
  exit 4
fi
echo "Restored: ${#names[@]} item(s), each checked, into $target" >&2
pis_result ok "Restored ${#names[@]} item(s), each checked, into $target"
exit
}
