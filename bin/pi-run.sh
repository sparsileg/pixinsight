#!/usr/bin/env bash
# pi-run.sh — run a PixInsight JavaScript (PJSR) file, in the open PixInsight if there is
# one (so you can watch), otherwise in a new hidden instance.
#
# Usage: pi-run.sh [--live|--headless] [--timeout SEC] SCRIPT.js [RESULT_FILE]
#   With RESULT_FILE, waits until the script has written that file and prints it; the
#   script must write it when done (this is how results come back to the shell).
#   Without it, the live case returns as soon as the script is sent; the headless case
#   waits for PixInsight to exit.

set -euo pipefail
source "$(dirname "$(realpath "$0")")/../lib/pi-common.sh"
pis_load_config

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

mode=auto timeout=3600 args=()
while (($#)); do
  case "$1" in
    --live)     mode=live; shift ;;
    --headless) mode=headless; shift ;;
    --timeout)  timeout=${2:-}; shift 2 ;;
    -h|--help)  usage; exit 0 ;;
    *)          args+=("$1"); shift ;;
  esac
done
((${#args[@]} >= 1 && ${#args[@]} <= 2)) || { usage >&2; exit 1; }
script=$(realpath "${args[0]}"); [[ -f $script ]] || pis_die "no such script: ${args[0]}"
pis_require
slot=$(pis_choose_slot "$mode")

if ((${#args[@]} == 2)); then
  result=$(realpath -m "${args[1]}")
  log=$(mktemp "${TMPDIR:-/tmp}/pi-run.XXXXXX.log"); trap 'rm -f "$log"' EXIT
  pis_run_pjsr "$script" "$result" "$timeout" "$slot" "$log" || exit 3
  cat "$result"
elif [[ -n $slot ]]; then
  "$PI_EXE" -x="$slot:$script"
else
  QT_QPA_PLATFORM=offscreen timeout "$timeout" "$PI_EXE" -n --automation-mode --no-startup-scripts -r="$script" --force-exit
fi
