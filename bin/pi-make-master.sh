#!/usr/bin/env bash
# pi-make-master.sh — integrate the calibration subs in the current folder into a master with
# PixInsight, saved as XISF. Library masters (bias, dark, dark flat):
#   bias:     MasterBias_<year>_<sensor>_gain<gain>_<temp>C.xisf
#   dark:     MasterDark_<year>_<sensor>_gain<gain>_<exposure>s_<temp>C.xisf
#   darkflat: MasterDarkFlat_<year>_<sensor>_gain<gain>_<exposure>s_<temp>C.xisf
# e.g. MasterDarkFlat_2027_533MC_gain100_0.5s_-10C.xisf
# Session master flats:
#   flat:     MasterFlat_FILTER_<filter>_<date>.xisf
#
# Library masters: run it from the folder holding the subs, with -t and -y. Everything else
# comes from the FITS/XISF headers (INSTRUME, GAIN, EXPTIME/EXPOSURE, SET-TEMP or CCD-TEMP).
# The master keeps the subs' acquisition keywords (GAIN, OFFSET, EXPTIME, SET-TEMP, ...).
# Dark flats are darks shot at the flats' exposure.
#
# Master flat: run it with no options from a session folder (named ...-sess-YYYYMMDD) or
# its flats/ folder. flats/ and masters/ may sit directly in the session or under data/.
# Each flat has the matching master dark flat from the library subtracted (same camera,
# gain, offset, exposure, set point, binning and size; newest year first), or failing that
# the master bias in the session's masters/. The result goes to the session's masters/.
# Outside a session, flats are recognized by their IMAGETYP (or use -t flat).
#
# If the expected folders can't be found (no session, no masters/, no library), the master
# goes in the folder the script was run from. Files named Master* are never treated as subs.
#
# Usage: pi-make-master.sh [-t TYPE] [-y YEAR] [options]
#   -t, --type TYPE     bias | dark | darkflat | flat (default: flat, in a session or on flat subs)
#   -y, --year YEAR     library year: the master goes in that year's folder of the master
#                       library and has the year in its name (required except for flat)
#   -o, --outdir DIR    output folder (default: <library for TYPE>/YEAR, see
#                       lib/pi-common.sh; flat: the session's masters/)
#       --no-check      skip the sanity check of the finished master
#   -n, --dry-run       check the subs and print the master's name; integrate nothing
#       --live          run in the open PixInsight (fail if none is running)
#       --headless      run in a new hidden PixInsight even if one is open
#       --timeout SEC   how long to wait for PixInsight (default 3600)
#   -h, --help
# In a terminal a progress bar with a percentage is shown (on stderr); not when the output
# is piped, redirected or captured. PI_PROGRESS=0 turns it off. The percentage moves between
# steps: PixInsight reports nothing while it calibrates or integrates.
# By default the job goes to an open PixInsight if there is one, otherwise headless.
#
# Each finished master is sanity-checked (level, noise, evenness, hot pixels and change from
# an earlier library master; for flats brightness, saturation and corner falloff; for all,
# over 2% of pixels rejected, and the saved file read back) and the last line is
# "Check: OK" or "Check: LOOK AT THIS" after the reasons. It only warns: the master is kept
# and the exit code doesn't change.
#
# Integration settings: Average, no normalization, weights "Don't care", no rejection
# normalization, clip low+high, no range clipping, rejection maps on, 32-bit result,
# no pedestal subtraction, no truncation. Flats instead use multiplicative normalization and
# equalize-fluxes rejection normalization. Rejection algorithm by frame count, as WBPP does
# for bias and darks:  <=6 Percentile clip (0.2/0.1) | >=7 Winsorized sigma clip (4/3)
# (see docs/rejection-algorithm-analysis.md).
#
# Exit codes: 0 ok, 1 usage/environment error, 2 subs rejected or PixInsight failed, 3 timeout.

#gui title "Make master"
#gui order 30
#gui section "Calibrate and stack"
#gui option --type top required "label=Master" "choices=flat:Session flats,dark:Library darks,darkflat:Library dark flats,bias:Library bias"
#gui option --year fill=year
#gui option --no-check fresh invert "label=Check the finished master"
#gui option --outdir folder "default=the library's YEAR folder; flat: the session's masters/" "label=Output folder"
#gui one-of --live --headless label=PixInsight "neither=auto: the open PixInsight if there is one, otherwise a new hidden one"
#gui option --timeout "label=Timeout (s)"

{  # read in full before any of it runs, so editing this file can't break a run
set -euo pipefail
# shellcheck source=../lib/pi-common.sh
source "$(dirname "$(realpath "$0")")/../lib/pi-common.sh"
pis_load_config

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

type="" year="" outdir="" mode=auto dry=false timeout=3600 check=true
while (($#)); do
  case "$1" in
    -t|--type)    pis_need_value "$@"; type=$2; shift 2 ;;
    -y|--year)    pis_need_value "$@"; year=$2; shift 2 ;;
    -o|--outdir)  pis_need_value "$@"; outdir=$2; shift 2 ;;
    -n|--dry-run) dry=true; shift ;;
    --no-check)   check=false; shift ;;
    --live)       mode=live; shift ;;
    --headless)   mode=headless; shift ;;
    --timeout)    pis_need_value "$@"; timeout=$2; shift 2 ;;
    -h|--help)    usage; exit 0 ;;
    *)            usage >&2; pis_die "unknown option: $1" ;;
  esac
done

# If the current folder is a session folder or its flats/, set session and date.
session="" date=""
find_session() {
  local d
  d=$(pwd -P)
  [[ ${d##*/} == [Ff]lats ]] && d=${d%/*}
  [[ ${d##*/} == data ]] && d=${d%/*}
  [[ ${d##*/} =~ -sess-([0-9]{8})$ ]] || return 1
  session=$d date=${BASH_REMATCH[1]}
}
find_session || true

# The subs in a folder. Masters that were written beside them are not subs.
list_subs() {
  local f
  subs=()
  shopt -s nullglob nocaseglob
  for f in "$1"/*.fit "$1"/*.fits "$1"/*.fts "$1"/*.xisf; do
    [[ ${f##*/} == [Mm][Aa][Ss][Tt][Ee][Rr]* ]] || subs+=("$f")
  done
  shopt -u nullglob nocaseglob
}

# Without -t: flats if in a session folder, or if the first sub here says it is a flat.
if [[ -z $type ]]; then
  list_subs "$(pwd -P)"
  if [[ -n $session ]]; then type=flat
  # (not head | grep -q: grep stopping early can kill head with SIGPIPE, failing the pipe)
  elif ((${#subs[@]})) &&
       grep -aqiE "IMAGETYP *= *'Flat|name=\"IMAGETYP\" value=\"'?Flat" < <(head -c 65536 "${subs[0]}"); then type=flat
  fi
fi

case "$type" in
  bias)     library=${PI_BIAS_LIBRARY:-} ;;
  dark)     library=${PI_DARK_LIBRARY:-} ;;
  darkflat) library=${PI_DARKFLAT_LIBRARY:-} ;;
  flat)     library=${PI_DARKFLAT_LIBRARY:-} ;;
  *)        pis_die "--type must be bias, dark, darkflat or flat (it is only assumed for flats)" ;;
esac
[[ $timeout =~ ^[0-9]+$ ]] || pis_die "timeout must be a number of seconds"

# Where the folders expected for this type can't be found, the master goes in the current one.
subdir=$(pwd -P)
note=""
if [[ $type == flat ]]; then
  masters=$subdir
  if [[ -n $session ]]; then
    found=()
    for d in "$session"/{,data/}[Ff]lats; do [[ -d $d ]] && found+=("$d"); done
    if [[ ${subdir##*/} != [Ff]lats ]]; then
      ((${#found[@]} < 2)) || pis_die "two flats folders in $session; run from inside the one to use"
      ((${#found[@]} == 0)) || subdir=${found[0]}
    fi
    if [[ ${subdir##*/} == [Ff]lats ]]; then masters=${subdir%/*}/masters
    elif [[ -d $session/masters ]]; then masters=$session/masters
    else masters=$session/data/masters
    fi
    [[ -d $masters ]] || { note="no masters/ folder for this session"; masters=$(pwd -P); }
  else
    note="not in a ...-sess-YYYYMMDD folder"
  fi
  outdir=${outdir:-$masters}
else
  [[ $year =~ ^[0-9]{4}$ ]] || pis_die "a four-digit year is required (-y YEAR)"
  if [[ -z $outdir ]]; then
    if [[ -n $library && -d $library ]]; then
      outdir=$library/$year
    else
      note="no $type library folder found (${library:-none configured})"
      outdir=$subdir
    fi
  fi
fi
[[ -z $note || $outdir != "$(pwd -P)" ]] || echo "note: $note; the master goes in the current folder" >&2
pis_require

list_subs "$subdir"
((${#subs[@]})) || pis_die "no .fit/.fits/.fts/.xisf subs in $subdir"

[[ $dry == true ]] || mkdir -p "$outdir"
outdir=$(realpath -m "$outdir")
slot=$(pis_choose_slot "$mode")

tmp=$(mktemp -d "${TMPDIR:-/tmp}/make-master.XXXXXX")
work=""
trap 'rm -rf "$tmp" ${work:+"$work"}' EXIT
js=$tmp/make_master.js
result=$tmp/result.json
live=false; [[ -n $slot ]] && live=true

extra=()
[[ $type == flat ]] || extra=(library "$library")
if [[ $type == flat ]]; then
  # Calibrated flats are large, so they go beside the output rather than in /tmp.
  [[ $dry == true ]] || work=$(mktemp -d "$outdir/.make-master.XXXXXX")
  extra=(date "$date" darkFlatLibrary "$library" sessionMasters "$masters" workDir "$work")
fi

{ pis_cfg_line type "$type" dir "$subdir" outDir "$outdir" year "$year" dryRun "$dry" \
               live "$live" check "$check" resultPath "$result" progressPath "$tmp/progress" "${extra[@]}"
  cat "$PIS_ROOT/pjsr/make-master.js"; } > "$js"

pis_run_pjsr "$js" "$result" "$timeout" "$slot" "$tmp/pixinsight.log" "$tmp/progress" || exit 3

python3 -I - "$result" <<'PY'
import json, os, sys
r = json.load(open(sys.argv[1]))
def result(level, text):   # the outcome for the GUI's job card (see pis_result)
    if os.environ.get("PI_PROGRESS") == "lines":
        print(f"@result {level} {text}", file=sys.stderr)
# The warnings, the check's problems and its verdict come last, where they are seen.
def warnings():
    for w in r.get("warnings", []):
        print("warning:", w)
if not r.get("ok"):
    warnings()
    print("FAILED:", r.get("error", "unknown error"), file=sys.stderr)
    sys.exit(2)
print(f"Subs:      {r['n']}  ({r['signature']})")
if "ccdTempRange" in r:
    print(f"CCD-TEMP:  {r['ccdTempRange'][0]:.1f} to {r['ccdTempRange'][1]:.1f} C")
print(f"Rejection: {r['rejection']}")
if "calibration" in r:
    print(f"Calibrate: {r['calibration']}")
if r.get("dryRun"):
    print(f"Dry run, nothing written. Master would be:\n  {r['path']}")
    warnings()
    result("ok", f"Dry run: the subs are fine; the master would be {os.path.basename(r['path'])}")
    sys.exit(0)
print(f"Rejected:  low {r['rejectedLowPct']:.3f}%  high {r['rejectedHighPct']:.3f}%")
noise = f"  noise {r['noise']:.3e}" if r.get("noise") else ""
print(f"Master:    median {r['median']:.6f}  MAD {r['mad']:.3e}{noise}  range {r['min']:.6f}..{r['max']:.6f}")
print(f"Saved:     {r['path']}")
a = r.get("analysis")
if a:
    print("Measured:")
    for x in a["metrics"]:
        print(f"  {x}")
warnings()
if a:
    for x in a["issues"]:
        print(f"  ! {x}")
    n = len(a["issues"])
    print("Check:     " + (f"LOOK AT THIS ({n} problem{'s' * (n > 1)} above)" if n else "OK"))
name = os.path.basename(r["path"])
nw = len(r.get("warnings", []))
if a and a["issues"]:
    result("warn", f"Check: LOOK AT THIS: {'; '.join(a['issues'])} ({name})")
elif a:
    result("warn" if nw else "ok", f"Check: OK{f', with {nw} warning(s)' if nw else ''} ({name})")
else:
    result("warn" if nw else "ok", f"Saved {name}, not checked (--no-check)")
PY
exit
}
