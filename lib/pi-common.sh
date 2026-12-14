# shellcheck shell=bash
# pi-common.sh — shared helpers for the Pixinsight Scripts bash tools. Source it; don't run it.
#
# Settings, each from the environment, else from the config file, else the default:
#   PI_EXE               PixInsight launcher      (default /opt/PixInsight/bin/PixInsight.sh)
#   PI_LIBRARY_ROOT      folder holding the master libraries (no default)
#   PI_BIAS_LIBRARY      bias masters             (default $PI_LIBRARY_ROOT/BiasLibrary)
#   PI_DARK_LIBRARY      dark masters             (default $PI_LIBRARY_ROOT/DarkLibrary)
#   PI_DARKFLAT_LIBRARY  dark-flat masters        (default $PI_LIBRARY_ROOT/DarkFlatsLibrary)
# Config file: $PIS_CONFIG, default ${XDG_CONFIG_HOME:-~/.config}/pixinsight-scripts/config,
# a bash file of VAR=value lines (see config.example).

# shellcheck disable=SC2034  # used by the scripts that source this file
PIS_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
PIS_CONFIG=${PIS_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/pixinsight-scripts/config}

pis_load_config() {
  local v vars=(PI_EXE PI_LIBRARY_ROOT PI_BIAS_LIBRARY PI_DARK_LIBRARY PI_DARKFLAT_LIBRARY)
  local -A env_set=()
  for v in "${vars[@]}"; do [[ -n ${!v+x} ]] && env_set[$v]=${!v}; done
  # shellcheck source=/dev/null
  [[ -f $PIS_CONFIG ]] && source "$PIS_CONFIG"
  for v in "${!env_set[@]}"; do printf -v "$v" '%s' "${env_set[$v]}"; done
  PI_EXE=${PI_EXE:-/opt/PixInsight/bin/PixInsight.sh}
  if [[ -n ${PI_LIBRARY_ROOT:-} ]]; then
    PI_BIAS_LIBRARY=${PI_BIAS_LIBRARY:-$PI_LIBRARY_ROOT/BiasLibrary}
    PI_DARK_LIBRARY=${PI_DARK_LIBRARY:-$PI_LIBRARY_ROOT/DarkLibrary}
    PI_DARKFLAT_LIBRARY=${PI_DARKFLAT_LIBRARY:-$PI_LIBRARY_ROOT/DarkFlatsLibrary}
  fi
}

pis_die() { echo "error: $*" >&2; exit 1; }

# pis_need_value "$@" — inside an option loop: the option in $1 must be followed by a value.
pis_need_value() { (($# >= 2)) || pis_die "option $1 needs a value"; }

pis_require() {
  [[ -x $PI_EXE ]] || pis_die "PixInsight not found at $PI_EXE (set PI_EXE)"
  command -v python3 >/dev/null || pis_die "python3 is required"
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

# Run a PJSR script and wait for the JSON result it writes.
#   pis_run_pjsr SCRIPT RESULT TIMEOUT_S SLOT LOG
# SLOT empty = new hidden instance (Qt "offscreen" platform, so that no window appears). Returns 0 when RESULT exists, 3 on timeout or failure.
pis_run_pjsr() {
  local js=$1 result=$2 timeout=$3 slot=$4 log=$5 i
  rm -f "$result"
  if [[ -n $slot ]]; then
    echo "Sending job to the open PixInsight (slot $slot); watch its Process Console." >&2
    "$PI_EXE" -x="$slot:$js" >"$log" 2>&1 || { echo "error: could not send the job to slot $slot" >&2; return 3; }
    for ((i = 0; i < timeout * 2; i++)); do
      [[ -s $result ]] && return 0
      sleep 0.5
    done
    echo "error: no result from PixInsight after ${timeout}s" >&2
    return 3
  fi
  echo "Running PixInsight headless..." >&2
  QT_QPA_PLATFORM=offscreen timeout "$timeout" "$PI_EXE" -n --automation-mode --no-startup-scripts -r="$js" --force-exit >"$log" 2>&1 || true
  [[ -s $result ]] && return 0
  echo "error: PixInsight produced no result; its output:" >&2
  cat "$log" >&2
  return 3
}
