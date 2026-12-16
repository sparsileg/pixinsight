#!/usr/bin/env bash
# pi-run.sh — run a PixInsight JavaScript (PJSR) file, in the open PixInsight if there is
# one (so you can watch), otherwise in a new hidden instance.
#
# Usage: pi-run.sh [--live|--headless] [--timeout SEC] SCRIPT.js [RESULT_FILE]
#   With RESULT_FILE, waits until the script has written that file and prints it; the
#   script must write it when done (this is how results come back to the shell).
#   Without it, the live case returns as soon as the script is sent; the headless case
#   waits for PixInsight to exit.
#
# Exit codes: 0 ok, 1 usage/environment error, 2 the script failed (headless only: it threw
# an error or has a syntax error), 3 timeout or no result file. A script sent to an open
# PixInsight can't report its errors here.

#gui title "Run PJSR script"
#gui order 90
#gui arg SCRIPT.js file "label=Script"
#gui one-of --live --headless label=PixInsight "neither=auto: the open PixInsight if there is one, otherwise a new hidden one"
#gui option --timeout "label=Timeout (s)"
#gui arg RESULT_FILE "label=Result file"

{  # read in full before any of it runs, so editing this file can't break a run
set -euo pipefail
# shellcheck source=../lib/pi-common.sh
source "$(dirname "$(realpath "$0")")/../lib/pi-common.sh"
pis_load_config

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

mode=auto timeout=3600 args=()
while (($#)); do
  case "$1" in
    --live)     mode=live; shift ;;
    --headless) mode=headless; shift ;;
    --timeout)  pis_need_value "$@"; timeout=$2; shift 2 ;;
    -h|--help)  usage; exit 0 ;;
    -*)         usage >&2; pis_die "unknown option: $1" ;;
    *)          args+=("$1"); shift ;;
  esac
done
((${#args[@]} >= 1 && ${#args[@]} <= 2)) || { usage >&2; exit 1; }
script=$(realpath "${args[0]}"); [[ -f $script ]] || pis_die "no such script: ${args[0]}"
pis_require
slot=$(pis_choose_slot "$mode")

result=""
((${#args[@]} == 2)) && result=$(realpath -m "${args[1]}")
tmp=$(mktemp -d "${TMPDIR:-/tmp}/pi-run.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
status=$tmp/status

# Headless, the script runs inside a try block that records how it ended, because
# PixInsight exits with 0 even when a script fails. A syntax error leaves no record at all.
job=$script
if [[ -z $slot ]]; then
  job=$tmp/job.js
  { pis_cfg_line status "$status" | sed 's/^var CFG /var PIRUN /'
    cat <<JS
function pirunStatus(text) {
   var f = new File; f.createForWriting(PIRUN.status); f.outTextLn(text); f.close();
}
try {
#include "$script"
   pirunStatus("ok");
} catch (e) {
   pirunStatus(String(e) + (e && e.lineNumber ? " (line " + e.lineNumber + ")" : ""));
}
JS
  } > "$job"
fi

script_failed() { echo "error: script failed: $1" >&2; exit 2; }

code=0
if [[ -n $result ]]; then
  pis_run_pjsr "$job" "$result" "$timeout" "$slot" "$tmp/pixinsight.log" || code=3
elif [[ -n $slot ]]; then
  "$PI_EXE" -x="$slot:$job"
  exit
else
  QT_QPA_PLATFORM=offscreen timeout "$timeout" "$PI_EXE" -n --automation-mode --no-startup-scripts -r="$job" --force-exit || code=$?
  if ((code == 124)); then echo "error: timed out after ${timeout}s" >&2; exit 3; fi
  [[ -s $status ]] || script_failed "it did not run to the end (syntax error?)"
fi
if [[ -z $slot && -s $status && $(<"$status") != ok ]]; then script_failed "$(<"$status")"; fi
((code == 0)) || exit "$code"
[[ -z $result ]] || cat "$result"
exit
}
