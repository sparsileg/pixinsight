#!/usr/bin/env bash
# pi-archive.sh — archive a finished project: check that it is ready, compress it into a work
# copy (each session folder and each .xisf file in its own 7z, everything else as it is), copy
# that to the backup drive and/or upload it to Backblaze B2, then delete the work copy.
#
# Usage: pi-archive.sh [options] PROJECT
#   PROJECT                the project folder to archive, the one holding the session folders
#                          (NAME-sess-YYYYMMDD); required, so the wrong folder is never archived
#       --bu               copy the archive to the backup drive, BACKUP/PROJECT
#       --b2               upload the archive to Backblaze B2, PI_B2_REMOTE/PROJECT
#       --backup-dir DIR   the backup drive's archive folder, BACKUP
#                          (default: PI_BACKUP_DIR from the config file)
#       --keep             keep the work copy, even once every copy asked for is made
#       --allow-incomplete archive even if the top-level files below are missing
#       --ignore-results   archive even if a results/ folder has something in it
#   -n, --dry-run          run the checks, show what would be done, and exit
#       --verify           only verify the archive against PROJECT again (below)
#       --no-verify        don't verify the work copy (then --bu and --b2 refuse it)
#   -o, --dest DIR         build the work copy in DIR/PROJECT
#                          (default: PI_ARCHIVE_DIR from the config file)
#   -h, --help
#
# The work copy is made in PI_ARCHIVE_DIR/PROJECT, then copied to where --bu and --b2 say. Once
# every copy asked for is made and checked, the work copy is deleted (--keep keeps it); after a
# failure it is kept, so that a run again only finishes the job. Without --bu or --b2 the
# project is only compressed, and the work copy kept.
#
# A run when the work copy is gone works from the backup drive's copy, BACKUP/PROJECT, if there
# is one: a project unchanged since is not compressed again (--b2 then uploads the backup
# drive's copy, each file checked against the manifest first), and a project changed since has
# only its changed items compressed again into the work copy, which --bu then copies over the
# backup drive's. --b2 uploads such a partial work copy only together with the backup drive's
# copy, so give --bu too. A project archived with --b2 only, its work copy then deleted, is
# compressed again in full for a later --bu.
#
# Checks, all reported together before anything is compressed:
#   results/   no results/ folder, in the project or in a session, may have anything in it:
#              look through it first, then empty or delete it (--ignore-results to go on)
#   flats/     no folder named flats with anything in it, anywhere in the project (results/
#              aside): raw flats are made into a master flat in the session's masters/ folder
#              and then deleted; only lights/ and masters/ should hold image files (no option
#              skips this check; an empty flats folder is fine)
#   top level  of the project folder, at least:
#                2 .xisf  the master(s) from the stack and the final processed image
#                1 .xpsm  the processing history (process icons)
#                2 .jpg   the final image and an annotated copy
#                processing-history.md  the processing history as text (pi-process-history.sh)
#              (--allow-incomplete to go on without them)
#
# The archive, PROJECT/ in each place, holds:
#   SESSION.7z     each folder of the project (the sessions, and any other folder)
#   NAME.xisf.7z   each .xisf file at the top level
#   the other top-level files (JPEGs, .xpsm, notes, PDFs...) copied as they are
#   archive.json   the manifest: each item with its size and SHA-256, each file in each 7z with
#                  its size and CRC32, the archive digest (one SHA-256 for the whole archive),
#                  the verifications and where the archive went; also kept in the catalog,
#                  PI_ARCHIVE_CATALOG/PROJECT.json
# so that a single session or the final image can later be taken from the backup on its own.
# Each 7z is written as NAME.7z.part, tested with "7z t", and only then renamed. The manifest
# records a fingerprint of each item (its files' names, sizes and times), so a later run
# remakes only the items changed in the project, and a run that was stopped picks up where it
# left off. The project folder itself is only read: delete it yourself once the copies are safe.
#
# Verification, after compressing and with --verify: every 7z and copied file is read back
# from the disk (its cached pages dropped first) and must match its SHA-256 in the manifest;
# each 7z must pass "7z t" and hold exactly the project's files and folders, each file with the
# same size and CRC32 as the project's; each copied file must be byte for byte the project's;
# and the project must hold nothing the archive lacks. --verify verifies the work copy, or the
# backup drive's copy when the work copy is gone.
#
# --bu and --b2 take only an archive that is verified and matches the project. --bu copies the
# work copy with rsync, then reads every file back from the backup drive and checks its SHA-256
# against the manifest. --b2 uploads it with rclone, then has "rclone check" compare every
# file's hash with B2's. The manifest goes last, recording the copy, so a copy holding
# archive.json is complete. Before an earlier copy there is updated, its archive.json is renamed
# archive.json.updating, so that a copy left half updated by a stopped run is never taken for a
# complete one; the next run finishes it. A copy already made of the same archive digest is not
# made again. Neither copies into a folder of the project's name that pi-archive.sh did not
# make (one without archive.json or archive.json.updating), and neither deletes anything there
# but archive.json.updating.
#
# One run at a time per project name: a second run, even of --verify or for another folder of
# the same name, or a pi-restore-archive.sh run of that project, stops at once while the first
# is going (a lock in XDG_RUNTIME_DIR, else TMPDIR or /tmp). A dry run takes no lock.
#
# Exit codes: 0 ok, 1 usage/environment error, 2 checks failed (nothing written),
# 3 an archive could not be made or failed its test, 4 the archive did not verify,
# 5 the backup copy or the upload failed or was refused.

#gui title "Archive project"
#gui order 60
#gui arg PROJECT folder
#gui project PROJECT
#gui nocwd
#gui omit --dest
#gui option --backup-dir folder fill=default default=$PI_BACKUP_DIR "label=Backup folder"
#gui option --allow-incomplete fresh "label=Archive even if top-level files are missing"
#gui option --ignore-results fresh "label=Archive even if results/ isn't empty"
#gui option --keep fresh "label=Keep the work copy"
#gui confirm --bu "Copy the archive to the backup drive?"
#gui confirm --b2 "Upload the archive to Backblaze B2?"
#gui option --bu "label=Copy to backup drive"
#gui option --b2 "label=Upload to B2"
#gui option --verify "label=Verify again only"
#gui option --no-verify invert "label=Verify the work copy"

{  # read in full before any of it runs, so editing this file can't break a run
set -euo pipefail
# shellcheck source=../lib/pi-common.sh
source "$(dirname "$(realpath "$0")")/../lib/pi-common.sh"
pis_load_config

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

MIN_XISF=2 MIN_XPSM=1 MIN_JPEG=2
SEVENZIP_OPTS=(-t7z -mx=7 -mmt=on)

dest=${PI_ARCHIVE_DIR:-} backup_dir=${PI_BACKUP_DIR:-} allow_incomplete=false ignore_results=false
dry=false keep=false args=() verify=true verify_only=false to_backup=false to_b2=false
while (($#)); do
  case "$1" in
    --bu)               to_backup=true; shift ;;
    --b2)               to_b2=true; shift ;;
    --backup-dir)       pis_need_value "$@"; backup_dir=$2; shift 2 ;;
    --keep)             keep=true; shift ;;
    -o|--dest)          pis_need_value "$@"; dest=$2; shift 2 ;;
    --allow-incomplete) allow_incomplete=true; shift ;;
    --ignore-results)   ignore_results=true; shift ;;
    -n|--dry-run)       dry=true; shift ;;
    --verify)           verify_only=true; shift ;;
    --no-verify)        verify=false; shift ;;
    -h|--help)          usage; exit 0 ;;
    -*)                 usage >&2; pis_die "unknown option: $1" ;;
    *)                  args+=("$1"); shift ;;
  esac
done
((${#args[@]} == 1)) || { usage >&2; pis_die "give one project folder"; }
command -v 7z >/dev/null || pis_die "7z is required (the 7zip package)"
command -v python3 >/dev/null || pis_die "python3 is required"
$to_backup && { command -v rsync >/dev/null || pis_die "--bu needs rsync"; }
$to_b2 && { command -v rclone >/dev/null || pis_die "--b2 needs rclone"; }
[[ -d ${args[0]} ]] || pis_die "no such folder: ${args[0]}"
dir=$(realpath "${args[0]}")
pis_find_scope "$dir"
case $scope_kind in
  session) pis_die "that is a session, not a project: give the folder holding it, $(dirname "$scope_dir")" ;;
  folder)  pis_die "no session folders (NAME-sess-YYYYMMDD) in $dir: is it a project folder?" ;;
esac
[[ ! -e $dir/archive.json ]] || pis_die "the project has its own archive.json, which would clash with the manifest: rename it"
project=${dir##*/}
[[ -n $dest ]] || pis_die "no folder for the work copy: set PI_ARCHIVE_DIR in the config file (or give --dest DIR)"
out=$(realpath -m "$dest")/$project
[[ $out == "$dir" || $out == "$dir"/* ]] && pis_die "the work copy can't be inside the project: $out"
[[ $dir == "$out"/* ]] && pis_die "the project can't be inside the work copy: $out"
backup=""
if [[ -n $backup_dir ]]; then
  backup=$(realpath -m "$backup_dir")/$project
  [[ $out != "$backup" ]] ||
    pis_die "the work copy would be built in the backup folder itself ($backup): set PI_ARCHIVE_DIR (or --dest) to another folder"
  [[ $backup == "$dir" || $backup == "$dir"/* ]] && pis_die "the backup folder can't be inside the project: $backup"
fi
if $to_backup; then
  [[ -n $backup_dir ]] || pis_die "--bu: set PI_BACKUP_DIR (the backup drive's archive folder) in the config file, or give --backup-dir"
  [[ -d $backup_dir ]] || pis_die "--bu: $backup_dir not found: is the backup drive plugged in and mounted?"
  [[ $(stat -c %d "$backup_dir") != "$(stat -c %d /)" ]] ||
    pis_die "--bu: $backup_dir is on the system disk, not a backup drive: is the drive mounted?"
fi
if $to_b2; then
  [[ -n ${PI_B2_REMOTE:-} ]] || pis_die "--b2: set PI_B2_REMOTE (rclone remote and bucket, e.g. b2:my-bucket) in the config file"
  b2=${PI_B2_REMOTE%/}/$project
fi
# The backup drive's copy stands in for the work copy's items not in it (the work copy deleted,
# or holding only the items changed since). A copy there left half updated by a stopped run is
# used only to finish that run, whose work copy has the manifest.
base=""
if [[ -n $backup && -d $backup ]] &&
   { [[ -f $backup/archive.json ]] || [[ -f $backup/archive.json.updating && -f $out/archive.json ]]; }; then
  base=$backup
fi
echo "Project: $dir" >&2
echo "Work copy: $out" >&2
manifest_tool=$PIS_ROOT/lib/archive-manifest.py
mt() { python3 -I "$manifest_tool" "$@"; }
bargs=(); [[ -n $base ]] && bargs=(--base "$base")

# one run at a time per project name (pi-restore-archive.sh too); a dry run only reads
$dry || pis_archive_lock "$project"

if $verify_only; then
  if [[ -f $out/archive.json ]]; then arc=$out
  elif [[ -n $backup && -f $backup/archive.json ]]; then arc=$backup
  else pis_die "no archive with a manifest at $out${backup:+ or $backup}"
  fi
  echo "Verifying $arc..." >&2
  exec python3 -I "$manifest_tool" verify "$arc" "$dir" "${bargs[@]}" --catalog "$PI_ARCHIVE_CATALOG"
fi

# --- what is there to do ----------------------------------------------------------
compress=() copy=()
while IFS= read -r -d '' p; do
  if [[ -d $p && ! -L $p ]] || [[ -f $p && ${p,,} == *.xisf ]]; then compress+=("${p##*/}")
  else copy+=("${p##*/}")
  fi
done < <(find "$dir" -mindepth 1 -maxdepth 1 -print0 | sort -z)
items=()
for p in "${compress[@]}"; do items+=(--compress "$p"); done
for p in "${copy[@]}";     do items+=(--copy "$p"); done

declare -A action=()
stale=() state=none
status_out=$(mt status "$out" "$dir" "${items[@]}" "${bargs[@]}") ||
  pis_die "could not read the archive's manifest, archive.json in $out${base:+ or $base}: is it damaged?"
while IFS=$'\t' read -r a name; do
  case $a in
    state) state=$name ;;
    stale) stale+=("$name") ;;
    *)     action[$name]=$a ;;
  esac
done <<<"$status_out"
todo=${#stale[@]}
for p in "${compress[@]}" "${copy[@]}"; do [[ ${action[$p]:-} == keep ]] || todo=$((todo + 1)); done

# arc: the archive whose manifest this run works with: the work copy, or, when there is none
# and nothing to compress, the backup drive's copy itself
arc=$out
[[ ! -f $out/archive.json && -n $base ]] && ((todo == 0)) && arc=$backup

human() { numfmt --to=iec --suffix=B "$1"; }
size_of() { du -sb -- "$@" | awk '{s += $1} END {print s + 0}'; }

if ((todo == 0)); then
  if [[ $arc == "$backup" ]]; then
    echo "Nothing changed since the backup drive's copy ($backup): not compressed again ($state)." >&2
  else
    echo "Already compressed: the work copy matches the project ($state)." >&2
  fi
  warnings=() overrides=()
else
  # --- checks ---------------------------------------------------------------------
  problems=0 skippable=0 warnings=() overrides=() fixes=()
  problem() {  # problem OVERRIDDEN|--OPTION|false MESSAGE...: OPTION, when given, lets it go on
    local overridden=$1; shift
    if [[ $overridden == --* ]]; then
      local opt=$overridden; overridden=false
      [[ $opt == --ignore-results ]] && overridden=$ignore_results
      [[ $opt == --allow-incomplete ]] && overridden=$allow_incomplete
      if ! $overridden; then
        skippable=$((skippable + 1))
        [[ " ${fixes[*]} " == *" $opt "* ]] || fixes+=("$opt")
      fi
    fi
    if $overridden; then echo "WARNING (going on): $1" >&2; warnings+=("$1")
    else echo "PROBLEM: $1" >&2; problems=$((problems + 1))
    fi
    shift
    local line; for line in "$@"; do echo "    $line" >&2; done
  }
  
  # results/ folders, at the top level and one level down (in the sessions)
  full=()
  while IFS= read -r -d '' r; do
    [[ -n $(find "$r" -mindepth 1 -print -quit) ]] && full+=("$r")
  done < <(find "$dir" -mindepth 1 -maxdepth 2 -type d -name results -print0 | sort -z)
  if ((${#full[@]})); then
    problem --ignore-results "results folder(s) not empty; look through them before archiving:" \
      "${full[@]}"
  fi
  
  # flats/ folders with something in them, anywhere but in results/ (which has its own check)
  flats=()
  while IFS= read -r -d '' f; do
    [[ -n $(find "$f" -mindepth 1 -print -quit) ]] && flats+=("$f")
  done < <(
    find "$dir" -mindepth 1 -type d -name results -prune -o -type d -iname flats -print0 | sort -z)
  if ((${#flats[@]})); then
    problem false "flats folder(s) found; only lights/ and masters/ should hold image files." \
      "Make the master flat into the session's masters/ folder, then delete the raw flats:" \
      "${flats[@]}"
  fi
  
  # count the top-level files with these extensions (case ignored)
  count() {
    local n=0 f ext
    for f in "$dir"/*; do
      [[ -f $f ]] || continue
      for ext in "$@"; do [[ ${f,,} == *."$ext" ]] && { n=$((n + 1)); break; }; done
    done
    echo "$n"
  }
  n=$(count xisf)
  ((n >= MIN_XISF)) || problem --allow-incomplete "$n .xisf file(s) at the top level, at least $MIN_XISF wanted." \
    "Copy the master(s) from the stack AND the final processed image to $dir"
  n=$(count xpsm)
  ((n >= MIN_XPSM)) || problem --allow-incomplete "no .xpsm file at the top level." \
    "Save the processing history (process icons) to $dir"
  n=$(count jpg jpeg)
  ((n >= MIN_JPEG)) || problem --allow-incomplete "$n JPEG file(s) at the top level, at least $MIN_JPEG wanted." \
    "Save a copy of the final image and an annotated version to $dir"
  [[ -f $dir/processing-history.md ]] || problem --allow-incomplete "no processing-history.md at the top level." \
    "Write it from the .xpsm file(s) with pi-process-history.sh $dir"
  if ((problems)); then
    echo >&2
    opts="${fixes[*]}" opts=${opts// / and }
    if ((skippable == 0)); then
      echo "Not archived: $problems problem(s). Fix them: no option skips them." >&2
    elif ((skippable == problems)); then
      echo "Not archived: $problems problem(s). Fix them, or give $opts to go on anyway." >&2
    else
      echo "Not archived: $problems problem(s). Fix them: $opts would skip $skippable, but no option skips the other $((problems - skippable))." >&2
    fi
    exit 2
  fi
  ((${#warnings[@]})) || echo "Checks: OK" >&2
  $allow_incomplete && overrides+=(allow-incomplete)
  $ignore_results && overrides+=(ignore-results)

  total=$(size_of "$dir") need=0
  echo >&2
  [[ -n $base && ! -f $out/archive.json ]] &&
    echo "Compared with the backup drive's copy, $backup (kept: there already):" >&2
  for p in "${compress[@]}" "${copy[@]}"; do
    sz=$(size_of "$dir/$p")
    [[ ${action[$p]:-} == keep ]] || need=$((need + sz))
    if [[ -d $dir/$p && ! -L $dir/$p ]] || [[ ${p,,} == *.xisf ]]; then verb="compress"; else verb="copy"; fi
    case ${action[$p]:-} in keep) w=kept ;; remake) w="$verb (changed)" ;; *) w=$verb ;; esac
    printf '  %-20s %-40s %8s\n' "$w" "$p" "$(human "$sz")" >&2
  done
  for f in "${stale[@]}"; do printf '  %-20s %s\n' "remove (gone)" "$f" >&2; done
  echo "Project size: $(human "$total")" >&2
fi
$to_backup && echo "Then copy to the backup drive: $backup" >&2
$to_b2 && echo "Then upload to B2: $b2" >&2
{ $to_backup || $to_b2; } && ! $keep && [[ $arc == "$out" ]] && echo "Then delete the work copy, once the copies are made and checked" >&2
$dry && { pis_result ok "Dry run: the checks passed"; exit 0; }

# --- compress ----------------------------------------------------------------------
if ((todo)); then
  mkdir -p "$out"
  free=$(df -B1 --output=avail "$out" | tail -1 | tr -d ' ')
  ((free > need)) || pis_die "not enough room in $dest: $(human "$free") free, $(human "$need") to compress"
  part=""
  trap '[[ -n $part ]] && rm -f "$part"' EXIT
  trap 'echo >&2; exit 130' INT TERM
  progress=(-bsp0); pis_want_tool_progress && progress=(-bsp2)
  failed=0
  for f in "${stale[@]}"; do
    [[ $f == */* || $f == archive.json ]] || rm -f -- "${out:?}/$f"
  done
  for p in "${compress[@]}"; do
    target=$out/$p.7z
    case ${action[$p]:-} in
      keep) continue ;;
      remake) rm -f -- "$target" ;;
      new) if [[ -f $target ]]; then echo "  kept      $p.7z (from a run that was stopped)" >&2; continue; fi ;;
    esac
    part=$target.part
    rm -f "$part"
    echo "  compress  $p" >&2
    if (cd "$dir" && 7z a "${SEVENZIP_OPTS[@]}" -bd -bso0 "${progress[@]}" -- "$part" "$p") &&
       7z t -bso0 -bsp0 -- "$part"; then
      mv -- "$part" "$target"
    else
      echo "error: could not make or test $p.7z" >&2
      rm -f "$part"
      failed=$((failed + 1))
    fi
    part=""
  done
  for p in "${copy[@]}"; do
    [[ ${action[$p]:-} == keep ]] && continue
    echo "  copy      $p" >&2
    cp -a -- "$dir/$p" "$out/" || { echo "error: could not copy $p" >&2; failed=$((failed + 1)); }
  done
  echo >&2
  if ((failed)); then
    echo "Work copy incomplete: $failed item(s) failed; run again to retry them." >&2
    exit 3
  fi
  echo "Work copy done: $out ($(human "$(size_of "$out")"))" >&2

  margs=(--catalog "$PI_ARCHIVE_CATALOG" --commit "$(git -C "$PIS_ROOT" rev-parse --short HEAD 2>/dev/null || true)")
  for o in "${overrides[@]}"; do margs+=(--override "$o"); done
  for w in "${warnings[@]}";  do margs+=(--warning "$w"); done
  mt build "$out" "$dir" "${items[@]}" "${bargs[@]}" "${margs[@]}" || pis_die "could not write the manifest"
  state=unverified
fi

# --- verify --------------------------------------------------------------------------
if [[ $state != verified ]]; then
  if $verify; then
    echo >&2
    echo "Verifying..." >&2
    mt verify "$arc" "$dir" "${bargs[@]}" --catalog "$PI_ARCHIVE_CATALOG" || exit $?
    state=verified
  else
    echo "Not verified (--no-verify); verify later with: pi-archive.sh --verify $dir" >&2
  fi
fi
if { $to_backup || $to_b2; } && [[ $state != verified ]]; then
  echo "error: --bu and --b2 take only a verified archive; run without --no-verify" >&2
  exit 5
fi

# whole DIR: DIR holds the file of every item in the manifest
whole() {
  local f
  while IFS= read -r f; do [[ -f $1/$f ]] || return 1; done < <(mt files "$arc")
}

# --- backup drive --------------------------------------------------------------------
# put_backup_manifest: copy the manifest to the backup drive as a temporary file, flush it,
# rename it into place, then drop the marker of an update under way.
put_backup_manifest() {
  cp -- "$out/archive.json" "$backup/archive.json.tmp" && sync -f "$backup/archive.json.tmp" &&
    mv -f -- "$backup/archive.json.tmp" "$backup/archive.json" &&
    rm -f -- "$backup/archive.json.updating" && sync -f "$backup/archive.json"
}
status=0 backup_checked=false
if $to_backup; then
  echo >&2
  if [[ $arc == "$backup" ]] || mt uploaded "$arc" --to backup --location "$backup"; then
    echo "Backup drive: this archive is already there ($backup)." >&2
  elif [[ -d $backup && ! -f $backup/archive.json && ! -f $backup/archive.json.updating ]]; then
    echo "error: $backup exists but pi-archive.sh did not make it (no archive.json); move it aside first" >&2
    status=5
  else
    echo "Copying to the backup drive: $backup" >&2
    need=$(size_of "$out")
    free=$(df -B1 --output=avail "$backup_dir" | tail -1 | tr -d ' ')
    if [[ ! -d $backup ]] && ((free <= need)); then
      echo "error: not enough room on the backup drive: $(human "$free") free, $(human "$need") needed" >&2
      status=5
    else
      rsync_progress=(); pis_want_tool_progress && rsync_progress=(--info=progress2)
      # -rt, not -a: the backup drive may not keep Linux owners and permissions (NTFS, exFAT)
      # A second try compares the files' contents, not only their sizes and times, so that a
      # file that did not check out is copied again.
      # An earlier copy there is marked as being updated before anything in it changes.
      # The work copy may hold only the items changed since that copy: the check reads every
      # item of the manifest back from the drive all the same.
      ok=false
      if [[ -f $backup/archive.json ]]; then
        mv -f -- "$backup/archive.json" "$backup/archive.json.updating" &&
          sync -f "$backup/archive.json.updating" || ok=fail
      fi
      [[ $ok == fail ]] || for how in "" --checksum; do
        [[ -n $how ]] && echo "Copying again, comparing contents..." >&2
        mkdir -p "$backup" &&
          rsync -rt $how --exclude='archive.json*' --exclude='*.part' "${rsync_progress[@]}" -- "$out/" "$backup/" &&
          echo "Checking the backup copy, read back from the drive..." >&2 &&
          mt check-copy "$out" "$backup" && { ok=true; break; }
      done
      if [[ $ok == true ]]; then
        backup_checked=true
        mt record-upload "$out" --to backup --location "$backup" --catalog "$PI_ARCHIVE_CATALOG" &&
          put_backup_manifest && echo "Backup drive: copied and checked." >&2 || status=5
      else
        echo "error: the backup copy failed or did not check out; run again to retry" >&2
        status=5
      fi
    fi
  fi
fi

# --- Backblaze B2 ----------------------------------------------------------------------
uploaded_b2=false
if $to_b2; then
  echo >&2
  if mt uploaded "$arc" --to b2 --location "$b2"; then
    echo "B2: this archive is already there ($b2)." >&2
  else
    # Upload the work copy if it holds every item; else the backup drive's copy, if it is this
    # archive, read back and checked against the manifest first (unless --bu just did).
    from=""
    if [[ $arc == "$out" ]] && whole "$out"; then
      from=$out
    elif [[ -n $backup && -d $backup ]] &&
         { [[ $arc == "$backup" ]] || mt uploaded "$arc" --to backup --location "$backup"; }; then
      if ! $backup_checked; then
        echo "Checking the backup drive's copy, read back from the drive, before uploading it..." >&2
        mt check-copy "$arc" "$backup" && backup_checked=true
      fi
      if $backup_checked; then from=$backup
      else
        echo "error: the backup drive's copy did not check out (above), so it was not uploaded; copy it again with --bu" >&2
        status=5
      fi
    else
      echo "error: the work copy holds only the items changed since the backup drive's copy, so it can't be uploaded alone; give --bu too, to bring the backup drive's copy up to date and upload that" >&2
      status=5
    fi
    if [[ -n $from ]]; then
      listing=$(rclone lsf --max-depth 1 -- "$b2" 2>/dev/null || true)
      if [[ -n $listing ]] && ! grep -qxE 'archive\.json(\.updating)?' <<<"$listing"; then
        echo "error: $b2 exists but pi-archive.sh did not make it (no archive.json); move it aside first" >&2
        status=5
      else
        echo "Uploading to B2: $b2 (from $from)" >&2
        rclone_progress=(); pis_want_tool_progress && rclone_progress=(-P)
        # Only the manifest's items go, and they are checked: nothing else there is uploaded.
        filelist=$(mktemp "${TMPDIR:-/tmp}/pi-archive.XXXXXX")
        trap 'rm -f -- "$filelist"; [[ -n ${part:-} ]] && rm -f "$part"' EXIT
        mt files "$arc" >"$filelist"
        # An earlier upload there is marked as being updated before anything in it changes.
        ready=true marked=false
        grep -qx 'archive.json.updating' <<<"$listing" && marked=true
        if grep -qx 'archive.json' <<<"$listing"; then
          rclone moveto -- "$b2/archive.json" "$b2/archive.json.updating" && marked=true || ready=false
        fi
        if $ready &&
           rclone copy --files-from-raw "$filelist" "${rclone_progress[@]}" -- "$from" "$b2" &&
           echo "Checking the upload against B2's hashes..." >&2 &&
           rclone check --one-way --files-from-raw "$filelist" -- "$from" "$b2"; then
          mt record-upload "$arc" --to b2 --location "$b2" --catalog "$PI_ARCHIVE_CATALOG" &&
            rclone copyto -- "$arc/archive.json" "$b2/archive.json" &&
            { ! $marked || rclone deletefile -- "$b2/archive.json.updating"; } &&
            echo "B2: uploaded and checked." >&2 && uploaded_b2=true || status=5
        else
          echo "error: the upload failed or did not check out; run again to retry" >&2
          status=5
        fi
      fi
    fi
  fi
fi

# the backup drive's manifest also records this run's upload to B2, if the drive holds this
# archive (when it was the copy uploaded, it was recorded there already)
if $uploaded_b2 && [[ $arc == "$out" && -n $backup && -d $backup ]] &&
   mt uploaded "$arc" --to backup --location "$backup"; then
  put_backup_manifest || status=5
fi

# --- the work copy ---------------------------------------------------------------------
echo >&2
if [[ $arc == "$out" && -f $out/archive.json ]] && { $to_backup || $to_b2; }; then
  if ((status)); then
    echo "Work copy kept, for the next run: $out" >&2
  elif $keep; then
    echo "Work copy kept (--keep): $out" >&2
  elif rm -rf -- "${out:?}"; then
    echo "Work copy deleted, every copy asked for made and checked: $out" >&2
  else
    echo "warning: could not delete the work copy, $out; delete it yourself" >&2
  fi
fi
echo "The project folder was not changed; delete it once the copies are safe." >&2
if ((status == 0)); then
  done_="archive $state"
  $to_backup && done_+=", backup drive"
  $to_b2 && done_+=", B2"
  pis_result "$([[ $state == verified ]] && echo ok || echo warn)" "${done_^}: $project"
fi
exit "$status"
}
