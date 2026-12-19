#!/usr/bin/env bash
# pi-process-history.sh — write a project's processing history as readable text: every process
# icon file (.xpsm) at the project's top level becomes PROJECT/processing-history.md, which
# pi-archive.sh looks for.
#
# Usage: pi-process-history.sh [options] PROJECT
#   PROJECT                the project folder; its top-level .xpsm files are read
#       --no-defaults      don't ask PixInsight for its process defaults: list every setting
#       --live             read the defaults in the open PixInsight (fail if none is running)
#       --headless         read them in a new hidden PixInsight even if one is open
#       --timeout S        give PixInsight up to S seconds (default 300)
#   -n, --dry-run          print the history instead of writing processing-history.md
#   -h, --help
#
# Save each image's history in PixInsight as a process container (in the History Explorer, drag
# the history to the workspace), then save the process icons to the project folder (Process
# Icons > Save Process Icons). Each container becomes a section, in the order the images were
# processed; each step shows its mask and only the settings that differ from the process's
# defaults. The defaults come from PixInsight itself: the first time a process is seen, or after
# PixInsight is updated, a hidden PixInsight is run to read them (a few seconds), and they are
# kept in PI_PROCESS_DEFAULTS. processing-history.md is written again from scratch on each run.
#
# Exit codes: 0 ok, 1 usage/environment error, 2 no .xpsm files or one could not be read,
# 3 PixInsight could not give the defaults.

#gui title "Process history"
#gui order 55
#gui section "Finish"
#gui arg PROJECT folder
#gui project PROJECT
#gui nocwd
#gui one-of --live --headless label=PixInsight "neither=auto: the open PixInsight if there is one, otherwise a new hidden one"
#gui option --no-defaults "label=List every setting"
#gui option --timeout "label=Timeout (s)"

{  # read in full before running, so editing this file can't change a run
set -euo pipefail
# shellcheck source=../lib/pi-common.sh
source "$(dirname "$(realpath "$0")")/../lib/pi-common.sh"
pis_load_config

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

mode=auto timeout=300 dry=false defaults=true args=()
while (($#)); do
  case "$1" in
    --live)        mode=live; shift ;;
    --headless)    mode=headless; shift ;;
    --timeout)     pis_need_value "$@"; timeout=$2; shift 2 ;;
    --no-defaults) defaults=false; shift ;;
    -n|--dry-run)  dry=true; shift ;;
    -h|--help)     usage; exit 0 ;;
    -*)            usage >&2; pis_die "unknown option: $1" ;;
    *)             args+=("$1"); shift ;;
  esac
done
((${#args[@]} == 1)) || { usage >&2; pis_die "give one project folder"; }
[[ $timeout =~ ^[1-9][0-9]*$ ]] || pis_die "--timeout: a number of seconds, not $timeout"
command -v python3 >/dev/null || pis_die "python3 is required"
[[ -d ${args[0]} ]] || pis_die "no such folder: ${args[0]}"
dir=$(realpath "${args[0]}")
history=$PIS_ROOT/lib/process-history.py

files=()
shopt -s nullglob nocaseglob
for f in "$dir"/*.xpsm; do [[ -f $f ]] && files+=("$f"); done
shopt -u nullglob nocaseglob
if ((${#files[@]} == 0)); then
  echo "error: no .xpsm files in $dir" >&2
  echo "Save each image's history as a process container, then the process icons, to the project folder." >&2
  exit 2
fi
echo "Reading: ${files[*]##*/}" >&2

cache=$PI_PROCESS_DEFAULTS
if $defaults; then
  need=$(python3 -I "$history" need "$cache" "${files[@]}") || exit 2
  if [[ -n $need ]]; then
    classes=$(grep -v '^core ' <<<"$need" | paste -sd, -) || true
    grep -q '^core ' <<<"$need" && echo "PixInsight has been updated: reading its process defaults again." >&2
    echo "Reading the defaults of: ${classes//,/, }" >&2
    slot=$(pis_choose_slot "$mode")
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/pi-process-history.XXXXXX")
    trap 'rm -rf "$tmp"' EXIT
    js=$tmp/process_defaults.js result=$tmp/defaults.json
    { pis_cfg_line classes "$classes" result "$result"
      cat "$PIS_ROOT/pjsr/process-defaults.js"; } >"$js"
    pis_run_pjsr "$js" "$result" "$timeout" "$slot" "$tmp/pixinsight.log" || exit 3
    python3 -I "$history" merge "$cache" "$result" || exit 3
  fi
else
  cache=/dev/null
fi

out=$dir/processing-history.md
if $dry; then
  python3 -I "$history" render "$cache" "${dir##*/}" "${files[@]}" || exit 2
  exit 0
fi
python3 -I "$history" render "$cache" "${dir##*/}" "${files[@]}" >"$out.part" || { rm -f "$out.part"; exit 2; }
mv -f "$out.part" "$out"
echo "Written: $out" >&2
exit 0
}
