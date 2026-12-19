# shellcheck shell=bash
# pi-common.sh — shared helpers for the Pyx bash tools. Source it; don't run it.
#
# Settings, each from the environment, else from the config file, else the default:
#   PI_EXE               PixInsight launcher      (default /opt/PixInsight/bin/PixInsight.sh)
#   PI_LIBRARY_ROOT      folder holding the master libraries (no default)
#   PI_BIAS_LIBRARY      bias masters             (default $PI_LIBRARY_ROOT/BiasLibrary)
#   PI_DARK_LIBRARY      dark masters             (default $PI_LIBRARY_ROOT/DarkLibrary)
#   PI_DARKFLAT_LIBRARY  dark-flat masters        (default $PI_LIBRARY_ROOT/DarkFlatsLibrary)
#   PI_WBPP_ICONS        process icon file with the CosmeticCorrection icon, for pi-wbpp.sh and
#                        pi-reject-subframes.sh (default: the repository's
#                        pjsr/cosmetic-correction.xpsm)
#   PI_SITE_MIDNIGHT     site local midnight, UTC hour (default: from the frames' SITELONG)
#   PI_WORK_DIR          pi-reject-subframes.sh work folder (default: the session's
#                        results/.sfs-work)
#   PI_TIMINGS           pi-wbpp.sh's timing model (default: timings.json beside the config file)
#   PI_PROCESS_DEFAULTS  pi-process-history.sh's cache of PixInsight's process defaults (default:
#                        process-defaults.json beside the config file)
#   PI_ARCHIVE_DIR       where pi-archive.sh builds a project's work copy (no default)
#   PI_BACKUP_DIR        pi-archive.sh --bu: the backup drive's archive folder (no default)
#   PI_B2_REMOTE         pi-archive.sh --b2: rclone remote and bucket, e.g. b2:bucket (no default)
#   PI_ARCHIVE_CATALOG   pi-archive.sh's catalog of manifests (default: archive-catalog/ beside
#                        the config file)
#   (pi-restore-archive.sh restores from the first three, and checks against the catalog)
#   PI_TARGETS_DIR       folder holding the projects, for pi-new-session.sh (no default)
#   PI_ASIAIR_DIR        pi-live-copy.sh: the ASIAIR's image share (default: found under
#                        /run/user/UID/gvfs, else /mnt/asiair, else pi-mount-asiair.sh's)
#   PI_ASIAIR_URL        pi-mount-asiair.sh: the share to mount (default
#                        smb://asiair@asiair.local/Udisk Images)
#   PI_ASIAIR_LINK       pi-mount-asiair.sh: a link it points at the mounted share (default
#                        ~/cloud/asiair; empty: no link)
#   PI_LIVE_STACK_DIR    pi-live-copy.sh: the folder a live stack watches (no default)
#   PI_PROJECT           the PixInsight project (.pxiproject folder) that the project scripts
#                        (pi-correct.sh) work on, by view identifier (default: the one chosen at
#                        the top of pyx's page, kept in the file "project" beside the config file)
# Config file: $PIS_CONFIG, default ${XDG_CONFIG_HOME:-~/.config}/pyx/config (or the folder's
# old name, pixinsight-scripts, while there's no pyx folder), a bash file of VAR=value lines
# (see config.example).

# shellcheck disable=SC2034  # used by the scripts that source this file
PIS_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
if [[ -z ${PIS_CONFIG:-} ]]; then
  PIS_CONFIG=${XDG_CONFIG_HOME:-$HOME/.config}/pyx
  [[ ! -d $PIS_CONFIG && -d ${PIS_CONFIG%/pyx}/pixinsight-scripts ]] && PIS_CONFIG=${PIS_CONFIG%/pyx}/pixinsight-scripts
  PIS_CONFIG+=/config
fi

pis_load_config() {
  local v vars=(PI_EXE PI_LIBRARY_ROOT PI_BIAS_LIBRARY PI_DARK_LIBRARY PI_DARKFLAT_LIBRARY
                PI_WBPP_ICONS PI_SITE_MIDNIGHT PI_WORK_DIR PI_TIMINGS PI_ARCHIVE_DIR
                PI_ARCHIVE_CATALOG PI_BACKUP_DIR PI_B2_REMOTE PI_TARGETS_DIR PI_ASIAIR_DIR
                PI_LIVE_STACK_DIR PI_PROCESS_DEFAULTS PI_ASIAIR_URL PI_ASIAIR_LINK PI_PROJECT)
  local -A env_set=()
  for v in "${vars[@]}"; do [[ -n ${!v+x} ]] && env_set[$v]=${!v}; done
  # shellcheck source=/dev/null
  [[ -f $PIS_CONFIG ]] && source "$PIS_CONFIG"
  for v in "${!env_set[@]}"; do printf -v "$v" '%s' "${env_set[$v]}"; done
  PI_EXE=${PI_EXE:-/opt/PixInsight/bin/PixInsight.sh}
  PI_WBPP_ICONS=${PI_WBPP_ICONS:-$PIS_ROOT/pjsr/cosmetic-correction.xpsm}
  PI_TIMINGS=${PI_TIMINGS:-$(dirname "$PIS_CONFIG")/timings.json}
  PI_PROCESS_DEFAULTS=${PI_PROCESS_DEFAULTS:-$(dirname "$PIS_CONFIG")/process-defaults.json}
  PI_ARCHIVE_CATALOG=${PI_ARCHIVE_CATALOG:-$(dirname "$PIS_CONFIG")/archive-catalog}
  # The project chosen on pyx's page wins over the config file's (not over the environment's).
  if [[ -z ${env_set[PI_PROJECT]:-} && -s $(dirname "$PIS_CONFIG")/project ]]; then
    IFS= read -r PI_PROJECT <"$(dirname "$PIS_CONFIG")/project" || true
  fi
  if [[ -n ${PI_LIBRARY_ROOT:-} ]]; then
    PI_BIAS_LIBRARY=${PI_BIAS_LIBRARY:-$PI_LIBRARY_ROOT/BiasLibrary}
    PI_DARK_LIBRARY=${PI_DARK_LIBRARY:-$PI_LIBRARY_ROOT/DarkLibrary}
    PI_DARKFLAT_LIBRARY=${PI_DARKFLAT_LIBRARY:-$PI_LIBRARY_ROOT/DarkFlatsLibrary}
  fi
}

pis_die() { echo "error: $*" >&2; exit 1; }

# pis_need_value "$@" — inside an option loop: the option in $1 must be followed by a value.
pis_need_value() { (($# >= 2)) || pis_die "option $1 needs a value"; }

# pis_project — check PI_PROJECT, the PixInsight project the project scripts work on, and set
# PI_PROJECT to its full path without a trailing slash.
pis_project() {
  [[ -n ${PI_PROJECT:-} ]] || pis_die "no PixInsight project chosen: choose one at the top of pyx's page, or set PI_PROJECT"
  PI_PROJECT=${PI_PROJECT%/}
  [[ -d $PI_PROJECT ]] || pis_die "the PixInsight project is not there: $PI_PROJECT"
  [[ -f $PI_PROJECT/project.xosm ]] || pis_die "not a PixInsight project (no project.xosm in it): $PI_PROJECT"
  PI_PROJECT=$(cd "$PI_PROJECT" && pwd -P)
}

# pis_project_views — the identifiers of the images (main views) in PI_PROJECT, one a line.
pis_project_views() {
  grep -o '<MainView id="[^"]*"' "$PI_PROJECT/project.xosm" | sed 's/^<MainView id="//; s/"$//'
}

pis_require() {
  [[ -x $PI_EXE ]] || pis_die "PixInsight not found at $PI_EXE (set PI_EXE)"
  command -v python3 >/dev/null || pis_die "python3 is required"
}

# Where a session or project script works, from DIR (its starting folder):
#   inside an imaging session (NAME-sess-YYYYMMDD, or a folder in it): that session
#   in a folder holding sessions (a project): that folder
#   elsewhere: DIR itself
# Sets scope_dir and scope_kind (session|project|folder).
pis_find_scope() {
  local d=$1 re='-sess-[0-9]{8}$'
  while [[ $d != / && ! ${d##*/} =~ $re ]]; do d=$(dirname "$d"); done
  if [[ ${d##*/} =~ $re ]]; then
    scope_dir=$d scope_kind=session
  elif compgen -G "$1/*-sess-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]/" >/dev/null; then
    scope_dir=$1 scope_kind=project
  else
    scope_dir=$1 scope_kind=folder
  fi
}

# Print the slot number of the first live PixInsight instance, or nothing.
pis_find_slot() {
  local s pid
  while read -r s pid; do
    if kill -0 "$pid" 2>/dev/null; then echo "$s"; return; fi
  done < <("$PI_EXE" -e 2>/dev/null | awk '$1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ {print $1, $2}')
}

# Choose where to run: prints a slot number (live) or nothing (headless).
# $1 = auto | live | headless
pis_choose_slot() {
  local mode=$1 slot=""
  [[ $mode != headless ]] && slot=$(pis_find_slot)
  [[ $mode == live && -z $slot ]] && pis_die "--live given but no PixInsight instance is running"
  echo "$slot"
}

# Write a PJSR line "var CFG = {...};" to stdout. Arguments are key value pairs; the values
# "true" and "false" become booleans, everything else stays a string.
pis_cfg_line() {
  python3 -I -c '
import json, sys
a = sys.argv[1:]
d = {k: {"true": True, "false": False}.get(v, v) for k, v in zip(a[0::2], a[1::2])}
print("var CFG = " + json.dumps(d) + ";")' "$@"
}

# A progress bar is drawn only when stderr is a terminal that understands ANSI codes, so
# nothing is added to output that is piped, redirected or captured by another script.
# PI_PROGRESS=0 turns it off.
# pis_archive_lock PROJECT — one pi-archive.sh or pi-restore-archive.sh run at a time per
# project name, which sets the archive copy, the backup folder and the B2 folder. Takes a lock
# on file descriptor 9, outside the project and the copies; it is let go when the script (and
# anything it runs) exits.
pis_archive_lock() {
  local lock
  command -v flock >/dev/null || pis_die "flock is required (the util-linux package)"
  lock=${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/pi-archive-$(printf '%s' "$1" | sha256sum | cut -c1-16).lock
  exec 9>>"$lock" || pis_die "could not open the lock file $lock"
  flock -n 9 || pis_die "another pi-archive.sh or pi-restore-archive.sh run for project $1 is going; wait for it to end"
}

# Progress: a bar on a terminal; PI_PROGRESS=0 turns it off. PI_PROGRESS=lines (set by
# pyx) writes "@progress PERCENT LABEL" lines to stderr instead, one per change.
pis_progress_lines() { [[ ${PI_PROGRESS:-} == lines ]]; }
pis_want_progress() {
  pis_progress_lines || [[ -t 2 && ${TERM:-dumb} != dumb && ${PI_PROGRESS:-1} != 0 ]]
}
# pis_result ok|warn|bad TEXT — the run's outcome in one line, for the GUI's job card. Only
# with PI_PROGRESS=lines (pyx), as "@result LEVEL TEXT" on stderr; a terminal gets
# nothing, so print the outcome normally as well. Python parts write the same line.
pis_result() { pis_progress_lines && printf '@result %s %s\n' "$1" "$2" >&2; return 0; }
# The progress meters of 7z, rsync and rclone: on a terminal only.
pis_want_tool_progress() { ! pis_progress_lines && pis_want_progress; }

# pis_draw_progress PERCENT LABEL SPINNER
pis_last_progress=""
pis_draw_progress() {
  local pct=$1 width=30 full=# empty=- bar="" i
  if pis_progress_lines; then
    [[ "$pct $2" == "$pis_last_progress" ]] && return 0
    pis_last_progress="$pct $2"
    printf '@progress %s %s\n' "$pct" "$2" >&2
    return 0
  fi
  [[ ${LC_ALL:-${LC_CTYPE:-${LANG:-}}} == *[Uu][Tt][Ff]* ]] && { full=█; empty=░; }
  for ((i = 0; i < width; i++)); do
    if ((i < pct * width / 100)); then bar+=$full; else bar+=$empty; fi
  done
  printf '\r\033[K\033[32m%s\033[0m %3d%%  %s %s' "$bar" "$pct" "$2" "$3" >&2
}

# Redraw from FILE ("PERCENT LABEL", written by the PJSR job) until killed or the caller is
# gone. The spinner shows it is alive during steps that report nothing until they finish.
pis_watch_progress() {
  local file=$1 pct=0 label="starting PixInsight" p l spin="|/-\\" n=0
  while kill -0 $$ 2>/dev/null; do
    if [[ -s $file ]] && read -r p l <"$file" && [[ $p =~ ^[0-9]+$ ]]; then pct=$p label=$l; fi
    pis_draw_progress "$pct" "$label" "${spin:n++%4:1}"
    sleep 0.2
  done
}

# Run a PJSR script and wait for the JSON result it writes.
#   pis_run_pjsr SCRIPT RESULT TIMEOUT_S SLOT LOG [PROGRESS_FILE]
# SLOT empty = new hidden instance (Qt "offscreen" platform, so that no window appears). Returns 0 when RESULT exists, 3 on timeout or failure.
pis_run_pjsr() {
  local watcher="" code=0
  if [[ -n ${6:-} ]] && pis_want_progress; then
    [[ -n $4 ]] && echo "Sending job to the open PixInsight (slot $4)." >&2
    pis_watch_progress "$6" &
    watcher=$!
  fi
  pis_run_job "$@" || code=$?
  if [[ -n $watcher ]]; then
    kill "$watcher" 2>/dev/null || true
    wait "$watcher" 2>/dev/null || true
    if pis_progress_lines; then ((code != 0)) || pis_draw_progress 100 "finished" ""
    elif ((code == 0)); then pis_draw_progress 100 "finished" ""; echo >&2
    else printf '\r\033[K' >&2
    fi
  fi
  return "$code"
}

pis_run_job() {
  local js=$1 result=$2 timeout=$3 slot=$4 log=$5 i
  rm -f "$result"
  if [[ -n $slot ]]; then
    [[ -n ${watcher:-} ]] || echo "Sending job to the open PixInsight (slot $slot); watch its Process Console." >&2
    "$PI_EXE" -x="$slot:$js" >"$log" 2>&1 || { echo "error: could not send the job to slot $slot" >&2; return 3; }
    for ((i = 0; i < timeout * 2; i++)); do
      [[ -s $result ]] && return 0
      sleep 0.5
    done
    echo "error: no result from PixInsight after ${timeout}s" >&2
    return 3
  fi
  [[ -n ${watcher:-} ]] || echo "Running PixInsight headless..." >&2
  QT_QPA_PLATFORM=offscreen timeout "$timeout" "$PI_EXE" -n --automation-mode --no-startup-scripts -r="$js" --force-exit >"$log" 2>&1 || true
  [[ -s $result ]] && return 0
  echo "error: PixInsight produced no result; its output:" >&2
  cat "$log" >&2
  return 3
}
