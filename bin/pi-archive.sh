#!/usr/bin/env bash
# pi-archive.sh — archive a finished project: check that it is ready, compress it into an
# archive copy (each session folder and each .xisf file in its own 7z, everything else as it
# is), and, when asked, copy that to the backup drive and upload it to Backblaze B2.
#
# Usage: pi-archive.sh [options] PROJECT
#   PROJECT                the project folder to archive, the one holding the session folders
#                          (NAME-sess-YYYYMMDD); required, so the wrong folder is never archived
#       --bu               copy the archive copy to the backup drive, PI_BACKUP_DIR/PROJECT
#       --b2               upload the archive copy to Backblaze B2, PI_B2_REMOTE/PROJECT
#   -o, --dest DIR         folder to build the archive copy in, as DIR/PROJECT
#                          (default: PI_ARCHIVE_DIR from the config file)
#       --allow-incomplete archive even if the top-level files below are missing
#       --ignore-results   archive even if a results/ folder has something in it
#   -n, --dry-run          run the checks, show what would be done, and exit
#       --verify           only verify the archive copy against PROJECT again (below)
#       --no-verify        don't verify the archive copy (then --bu and --b2 refuse it)
#   -h, --help
#
# Without --bu or --b2 the project is only compressed. Run again with --bu and/or --b2 to copy
# and upload it: a project already compressed, and unchanged since, is not compressed again.
#
# Checks, all reported together before anything is compressed:
#   results/   no results/ folder, in the project or in a session, may have anything in it:
#              look through it first, then empty or delete it (--ignore-results to go on)
#   flats/     no folder named flats anywhere in the project (results/ aside): raw flats are
#              made into a master flat in the session's masters/ folder and then deleted;
#              only lights/ and masters/ should hold image files (no option skips this check)
#   top level  of the project folder, at least:
#                2 .xisf  the master(s) from the stack and the final processed image
#                1 .xpsm  the processing history (process icons)
#                2 .jpg   the final image and an annotated copy
#                1 .txt or .md  the written processing notes
#              (--allow-incomplete to go on without them)
#
# The archive copy, DEST/PROJECT/, holds:
#   SESSION.7z     each folder of the project (the sessions, and any other folder)
#   NAME.xisf.7z   each .xisf file at the top level
#   the other top-level files (JPEGs, .xpsm, notes, PDFs...) copied as they are
#   archive.json   the manifest: each item with its size and SHA-256, each file in each 7z with
#                  its size and CRC32, the archive digest (one SHA-256 for the whole copy),
#                  the verifications and where the copy went; also kept in the catalog,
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
# and the project must hold nothing the archive copy lacks.
#
# --bu and --b2 take only an archive copy that is verified and matches the project. --bu copies
# it with rsync, then reads every file back from the backup drive and checks its SHA-256 against
# the manifest. --b2 uploads it with rclone, then has "rclone check" compare every file's hash
# with B2's. The manifest goes last, recording the copy, so a copy holding archive.json is
# complete. Before an earlier copy there is updated, its archive.json is renamed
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
# 3 an archive could not be made or failed its test, 4 the archive copy did not verify,
# 5 the backup copy or the upload failed or was refused.

#gui title "Archive project"
#gui order 60
#gui arg PROJECT folder
#gui project PROJECT
#gui option --dest folder default=$PI_ARCHIVE_DIR "label=Archive folder"
#gui option --allow-incomplete fresh
#gui option --ignore-results fresh
#gui confirm --bu "Copy the archive copy to the backup drive?"
#gui confirm --b2 "Upload the archive copy to Backblaze B2?"
#gui task "Archive only (no backup)"
#gui task "Archive, back up and upload to B2" --bu --b2
#gui task "Verify the archive copy again" --verify
#gui option --bu "label=Copy to backup drive"
#gui option --b2 "label=Upload to B2"
#gui option --verify "label=Verify again only"
#gui option --no-verify "label=Skip verifying"

{  # read in full before any of it runs, so editing this file can't break a run
set -euo pipefail
# shellcheck source=../lib/pi-common.sh
source "$(dirname "$(realpath "$0")")/../lib/pi-common.sh"
pis_load_config

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

MIN_XISF=2 MIN_XPSM=1 MIN_JPEG=2 MIN_NOTES=1
SEVENZIP_OPTS=(-t7z -mx=7 -mmt=on)

dest=${PI_ARCHIVE_DIR:-} allow_incomplete=false ignore_results=false dry=false args=()
verify=true verify_only=false to_backup=false to_b2=false
while (($#)); do
  case "$1" in
    --bu)               to_backup=true; shift ;;
    --b2)               to_b2=true; shift ;;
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
[[ -n $dest ]] || pis_die "no destination: give --dest DIR or set PI_ARCHIVE_DIR in the config file"
out=$(realpath -m "$dest")/$project
[[ $out == "$dir" || $out == "$dir"/* ]] && pis_die "the archive copy can't be inside the project: $out"
if $to_backup; then
  [[ -n ${PI_BACKUP_DIR:-} ]] || pis_die "--bu: set PI_BACKUP_DIR (the backup drive's archive folder) in the config file"
  [[ -d $PI_BACKUP_DIR ]] || pis_die "--bu: $PI_BACKUP_DIR not found: is the backup drive plugged in and mounted?"
  [[ $(stat -c %d "$PI_BACKUP_DIR") != "$(stat -c %d /)" ]] ||
    pis_die "--bu: $PI_BACKUP_DIR is on the system disk, not a backup drive: is the drive mounted?"
  backup=$(realpath "$PI_BACKUP_DIR")/$project
fi
if $to_b2; then
  [[ -n ${PI_B2_REMOTE:-} ]] || pis_die "--b2: set PI_B2_REMOTE (rclone remote and bucket, e.g. b2:my-bucket) in the config file"
  b2=${PI_B2_REMOTE%/}/$project
fi
echo "Project: $dir" >&2
echo "Archive copy: $out" >&2
manifest_tool=$PIS_ROOT/lib/archive-manifest.py
mt() { python3 -I "$manifest_tool" "$@"; }

# one run at a time per project name (pi-restore-archive.sh too); a dry run only reads
$dry || pis_archive_lock "$project"

if $verify_only; then
  [[ -f $out/archive.json ]] || pis_die "no archive copy with a manifest at $out"
  echo "Verifying..." >&2
  exec python3 -I "$manifest_tool" verify "$out" "$dir" --catalog "$PI_ARCHIVE_CATALOG"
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
status_out=$(mt status "$out" "$dir" "${items[@]}") ||
  pis_die "could not read the archive copy's manifest, $out/archive.json: is it damaged?"
while IFS=$'\t' read -r a name; do
  case $a in
    state) state=$name ;;
    stale) stale+=("$name") ;;
    *)     action[$name]=$a ;;
  esac
done <<<"$status_out"
todo=${#stale[@]}
for p in "${compress[@]}" "${copy[@]}"; do [[ ${action[$p]:-} == keep ]] || todo=$((todo + 1)); done

human() { numfmt --to=iec --suffix=B "$1"; }
size_of() { du -sb -- "$@" | awk '{s += $1} END {print s + 0}'; }

if ((todo == 0)); then
  echo "Already compressed: the archive copy matches the project ($state)." >&2
  warnings=() overrides=()
else
  # --- checks ---------------------------------------------------------------------
  problems=0 warnings=() overrides=()
  problem() {  # problem OVERRIDDEN MESSAGE...
    local overridden=$1; shift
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
    problem $ignore_results "results folder(s) not empty; look through them before archiving:" \
      "${full[@]}"
  fi
  
  # flats/ folders, anywhere but in results/ (which has its own check)
  flats=()
  while IFS= read -r -d '' f; do flats+=("$f"); done < <(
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
  ((n >= MIN_XISF)) || problem $allow_incomplete "$n .xisf file(s) at the top level, at least $MIN_XISF wanted." \
    "Copy the master(s) from the stack AND the final processed image to $dir"
  n=$(count xpsm)
  ((n >= MIN_XPSM)) || problem $allow_incomplete "no .xpsm file at the top level." \
    "Save the processing history (process icons) to $dir"
  n=$(count jpg jpeg)
  ((n >= MIN_JPEG)) || problem $allow_incomplete "$n JPEG file(s) at the top level, at least $MIN_JPEG wanted." \
    "Save a copy of the final image and an annotated version to $dir"
  n=$(count txt md)
  ((n >= MIN_NOTES)) || problem $allow_incomplete "no .txt or .md file at the top level: there is no written processing history." \
    "Save your processing notes to $dir"
  if ((problems)); then
    echo >&2
    echo "Not archived: $problems problem(s). Fix them, or give --ignore-results / --allow-incomplete to go on anyway." >&2
    exit 2
  fi
  ((${#warnings[@]})) || echo "Checks: OK" >&2
  $allow_incomplete && overrides+=(allow-incomplete)
  $ignore_results && overrides+=(ignore-results)

  total=$(size_of "$dir")
  echo >&2
  for p in "${compress[@]}"; do
    case ${action[$p]:-} in keep) w=kept ;; remake) w="compress (changed)" ;; *) w="compress" ;; esac
    printf '  %-20s %-40s %8s\n' "$w" "$p" "$(human "$(size_of "$dir/$p")")" >&2
  done
  for p in "${copy[@]}"; do
    case ${action[$p]:-} in keep) w=kept ;; remake) w="copy (changed)" ;; *) w=copy ;; esac
    printf '  %-20s %-40s %8s\n' "$w" "$p" "$(human "$(size_of "$dir/$p")")" >&2
  done
  for f in "${stale[@]}"; do printf '  %-20s %s\n' "remove (gone)" "$f" >&2; done
  echo "Project size: $(human "$total")" >&2
fi
$to_backup && echo "Then copy to the backup drive: $backup" >&2
$to_b2 && echo "Then upload to B2: $b2" >&2
$dry && { pis_result ok "Dry run: the checks passed"; exit 0; }

# --- compress ----------------------------------------------------------------------
if ((todo)); then
  mkdir -p "$out"
  free=$(df -B1 --output=avail "$out" | tail -1 | tr -d ' ')
  ((free > total)) || pis_die "not enough room in $dest: $(human "$free") free, the project is $(human "$total")"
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
    echo "Archive copy incomplete: $failed item(s) failed; run again to retry them." >&2
    exit 3
  fi
  echo "Archive copy done: $out ($(human "$(size_of "$out")"), from $(human "$total"))" >&2

  margs=(--catalog "$PI_ARCHIVE_CATALOG" --commit "$(git -C "$PIS_ROOT" rev-parse --short HEAD 2>/dev/null || true)")
  for o in "${overrides[@]}"; do margs+=(--override "$o"); done
  for w in "${warnings[@]}";  do margs+=(--warning "$w"); done
  mt build "$out" "$dir" "${items[@]}" "${margs[@]}" || pis_die "could not write the manifest"
  state=unverified
fi

# --- verify --------------------------------------------------------------------------
if [[ $state != verified ]]; then
  if $verify; then
    echo >&2
    echo "Verifying..." >&2
    mt verify "$out" "$dir" --catalog "$PI_ARCHIVE_CATALOG" || exit $?
    state=verified
  else
    echo "Not verified (--no-verify); verify later with: pi-archive.sh --verify $dir" >&2
  fi
fi
if { $to_backup || $to_b2; } && [[ $state != verified ]]; then
  echo "error: --bu and --b2 take only a verified archive copy; run without --no-verify" >&2
  exit 5
fi

# --- backup drive --------------------------------------------------------------------
# put_backup_manifest: copy the manifest to the backup drive as a temporary file, flush it,
# rename it into place, then drop the marker of an update under way.
put_backup_manifest() {
  cp -- "$out/archive.json" "$backup/archive.json.tmp" && sync -f "$backup/archive.json.tmp" &&
    mv -f -- "$backup/archive.json.tmp" "$backup/archive.json" &&
    rm -f -- "$backup/archive.json.updating" && sync -f "$backup/archive.json"
}
status=0
if $to_backup; then
  echo >&2
  if mt uploaded "$out" --to backup --location "$backup"; then
    echo "Backup drive: this archive copy is already there ($backup)." >&2
  elif [[ -d $backup && ! -f $backup/archive.json && ! -f $backup/archive.json.updating ]]; then
    echo "error: $backup exists but pi-archive.sh did not make it (no archive.json); move it aside first" >&2
    status=5
  else
    echo "Copying to the backup drive: $backup" >&2
    need=$(size_of "$out")
    free=$(df -B1 --output=avail "$PI_BACKUP_DIR" | tail -1 | tr -d ' ')
    if [[ ! -d $backup ]] && ((free <= need)); then
      echo "error: not enough room on the backup drive: $(human "$free") free, $(human "$need") needed" >&2
      status=5
    else
      rsync_progress=(); pis_want_tool_progress && rsync_progress=(--info=progress2)
      # -rt, not -a: the backup drive may not keep Linux owners and permissions (NTFS, exFAT)
      # A second try compares the files' contents, not only their sizes and times, so that a
      # file that did not check out is copied again.
      # An earlier copy there is marked as being updated before anything in it changes.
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
if $to_b2; then
  echo >&2
  if mt uploaded "$out" --to b2 --location "$b2"; then
    echo "B2: this archive copy is already there ($b2)." >&2
  else
    listing=$(rclone lsf --max-depth 1 -- "$b2" 2>/dev/null || true)
    if [[ -n $listing ]] && ! grep -qxE 'archive\.json(\.updating)?' <<<"$listing"; then
      echo "error: $b2 exists but pi-archive.sh did not make it (no archive.json); move it aside first" >&2
      status=5
    else
      echo "Uploading to B2: $b2" >&2
      rclone_progress=(); pis_want_tool_progress && rclone_progress=(-P)
      # An earlier upload there is marked as being updated before anything in it changes.
      ready=true marked=false
      grep -qx 'archive.json.updating' <<<"$listing" && marked=true
      if grep -qx 'archive.json' <<<"$listing"; then
        rclone moveto -- "$b2/archive.json" "$b2/archive.json.updating" && marked=true || ready=false
      fi
      if $ready &&
         rclone copy --exclude='archive.json*' --exclude='*.part' "${rclone_progress[@]}" -- "$out" "$b2" &&
         echo "Checking the upload against B2's hashes..." >&2 &&
         rclone check --one-way --exclude='archive.json*' --exclude='*.part' -- "$out" "$b2"; then
        mt record-upload "$out" --to b2 --location "$b2" --catalog "$PI_ARCHIVE_CATALOG" &&
          rclone copyto -- "$out/archive.json" "$b2/archive.json" &&
          { ! $marked || rclone deletefile -- "$b2/archive.json.updating"; } &&
          echo "B2: uploaded and checked." >&2 || status=5
      else
        echo "error: the upload failed or did not check out; run again to retry" >&2
        status=5
      fi
    fi
  fi
fi

# the backup drive's manifest also records this run's upload to B2
if $to_backup && $to_b2 && ((status == 0)); then
  put_backup_manifest || status=5
fi

echo >&2
echo "The project folder was not changed; delete it once the copies are safe." >&2
if ((status == 0)); then
  done_="archive copy $state"
  $to_backup && done_+=", backup drive"
  $to_b2 && done_+=", B2"
  pis_result "$([[ $state == verified ]] && echo ok || echo warn)" "${done_^}: $out"
fi
exit "$status"
}
