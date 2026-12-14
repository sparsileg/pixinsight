#!/usr/bin/env bash
# make-master.sh — integrate the bias, dark or dark-flat subs in the current folder into a
# calibration master with PixInsight, saved as XISF:
#   bias:     MasterBias_<year>_<sensor>_gain<gain>_<temp>C.xisf
#   dark:     MasterDark_<year>_<sensor>_gain<gain>_<exposure>s_<temp>C.xisf
#   darkflat: MasterDarkFlat_<year>_<sensor>_gain<gain>_<exposure>s_<temp>C.xisf
# e.g. MasterDarkFlat_2027_533MC_gain100_0.5s_-10C.xisf
#
# Run it from the folder holding the subs. Everything except the type and year comes from
# the FITS/XISF headers (INSTRUME, GAIN, EXPTIME/EXPOSURE, SET-TEMP or CCD-TEMP). The master
# keeps the subs' acquisition keywords (GAIN, OFFSET, EXPTIME, SET-TEMP, ...), so a bias
# master's exposure stays recorded. Dark flats are darks shot at the flats' exposure.
#
# Usage: make-master.sh -t TYPE -y YEAR [options]
#   -t, --type TYPE     bias | dark | darkflat (required)
#   -y, --year YEAR     year for the name and the default output folder (required)
#   -o, --outdir DIR    output folder (default: <library for TYPE>/YEAR; see lib/pi-common.sh)
#   -n, --dry-run       check the subs and print the master's name; integrate nothing
#       --live          run in the open PixInsight (fail if none is running)
#       --headless      run in a new hidden PixInsight even if one is open
#       --timeout SEC   how long to wait for PixInsight (default 3600)
#   -h, --help
# By default the job goes to an open PixInsight if there is one, otherwise headless.
#
# Integration settings: Average, no normalization, weights "Don't care", no rejection
# normalization, clip low+high, no range clipping, rejection maps on, 32-bit result,
# no pedestal subtraction, no truncation. Rejection algorithm by frame count, as WBPP does
# for bias and darks:  <=6 Percentile clip (0.2/0.1) | >=7 Winsorized sigma clip (4/3)
# (see docs/rejection-algorithm-analysis.md).
#
# Exit codes: 0 ok, 1 usage/environment error, 2 subs rejected or PixInsight failed, 3 timeout.

set -euo pipefail
source "$(dirname "$(realpath "$0")")/../lib/pi-common.sh"
pis_load_config

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

type="" year="" outdir="" mode=auto dry=false timeout=3600
while (($#)); do
  case "$1" in
    -t|--type)    type=${2:-}; shift 2 ;;
    -y|--year)    year=${2:-}; shift 2 ;;
    -o|--outdir)  outdir=${2:-}; shift 2 ;;
    -n|--dry-run) dry=true; shift ;;
    --live)       mode=live; shift ;;
    --headless)   mode=headless; shift ;;
    --timeout)    timeout=${2:-}; shift 2 ;;
    -h|--help)    usage; exit 0 ;;
    *)            usage >&2; pis_die "unknown option: $1" ;;
  esac
done

case "$type" in
  bias)     library=${PI_BIAS_LIBRARY:-} ;;
  dark)     library=${PI_DARK_LIBRARY:-} ;;
  darkflat) library=${PI_DARKFLAT_LIBRARY:-} ;;
  *)        pis_die "--type must be bias, dark or darkflat" ;;
esac
[[ $year =~ ^[0-9]{4}$ ]] || pis_die "a four-digit year is required (-y YEAR)"
[[ $timeout =~ ^[0-9]+$ ]] || pis_die "timeout must be a number of seconds"
if [[ -z $outdir ]]; then
  [[ -n $library ]] || pis_die "no library folder configured for $type: set PI_LIBRARY_ROOT (see config.example) or use -o"
  outdir=$library/$year
fi
pis_require

subdir=$(pwd -P)
shopt -s nullglob nocaseglob
subs=("$subdir"/*.fit "$subdir"/*.fits "$subdir"/*.fts "$subdir"/*.xisf)
shopt -u nullglob nocaseglob
((${#subs[@]})) || pis_die "no .fit/.fits/.fts/.xisf files in $subdir"

[[ $dry == true ]] || mkdir -p "$outdir"
outdir=$(realpath -m "$outdir")
slot=$(pis_choose_slot "$mode")

tmp=$(mktemp -d "${TMPDIR:-/tmp}/make-master.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
js=$tmp/make_master.js
result=$tmp/result.json
live=false; [[ -n $slot ]] && live=true

{ pis_cfg_line type "$type" dir "$subdir" outDir "$outdir" year "$year" dryRun "$dry" \
               live "$live" resultPath "$result"
  cat "$PIS_ROOT/pjsr/make-master.js"; } > "$js"

pis_run_pjsr "$js" "$result" "$timeout" "$slot" "$tmp/pixinsight.log" || exit 3

python3 -I - "$result" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
for w in r.get("warnings", []):
    print("warning:", w)
if not r.get("ok"):
    print("FAILED:", r.get("error", "unknown error"), file=sys.stderr)
    sys.exit(2)
print(f"Subs:      {r['n']}  ({r['signature']})")
if "ccdTempRange" in r:
    print(f"CCD-TEMP:  {r['ccdTempRange'][0]:.1f} to {r['ccdTempRange'][1]:.1f} C")
print(f"Rejection: {r['rejection']}")
if r.get("dryRun"):
    print(f"Dry run, nothing written. Master would be:\n  {r['path']}")
    sys.exit(0)
print(f"Rejected:  low {r['rejectedLowPct']:.3f}%  high {r['rejectedHighPct']:.3f}%")
noise = f"  noise {r['noise']:.3e}" if r.get("noise") else ""
print(f"Master:    median {r['median']:.6f}  MAD {r['mad']:.3e}{noise}  range {r['min']:.6f}..{r['max']:.6f}")
print(f"Saved:     {r['path']}")
PY
