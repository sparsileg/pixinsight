#!/usr/bin/env bash
# pi-compare-rejection.sh — compare ImageIntegration pixel-rejection algorithms on a set of
# calibration subs (bias, darks or dark flats) and report which gives the best master.
#
# Integrates the subs with no rejection, Winsorized sigma clipping (4/3), linear fit
# clipping (5/4) and Generalized ESD (defaults), each on all subs and on the odd and even
# halves, then measures each master's random noise, leftover outliers and bias from the
# difference of the two half-masters. Method: docs/rejection-algorithm-analysis.md.
#
# Usage: pi-compare-rejection.sh -o OUTDIR [options] [SUBS_DIR]
#   SUBS_DIR            folder of subs (default: current folder); at least 14 subs
#   -o, --outdir DIR    where to write compare.json, the masters and rejection maps (required)
#       --live          run in the open PixInsight (fail if none is running)
#       --headless      run in a new hidden PixInsight even if one is open
#       --timeout SEC   how long to wait for PixInsight (default 3600)
#   -h, --help
# The subs are only read. Takes about a minute for 60 subs of 9 Mpx.

#gui title "Compare rejection"
#gui order 80
#gui section "Other tools"
#gui arg SUBS_DIR folder "label=Subs folder" cwd
#gui option --outdir folder "label=Output folder"
#gui one-of --live --headless label=PixInsight "neither=auto: the open PixInsight if there is one, otherwise a new hidden one"
#gui option --timeout "label=Timeout (s)"

{  # read in full before any of it runs, so editing this file can't break a run
set -euo pipefail
# shellcheck source=../lib/pi-common.sh
source "$(dirname "$(realpath "$0")")/../lib/pi-common.sh"
pis_load_config

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

outdir="" mode=auto timeout=3600 subdir=""
while (($#)); do
  case "$1" in
    -o|--outdir) pis_need_value "$@"; outdir=$2; shift 2 ;;
    --live)      mode=live; shift ;;
    --headless)  mode=headless; shift ;;
    --timeout)   pis_need_value "$@"; timeout=$2; shift 2 ;;
    -h|--help)   usage; exit 0 ;;
    -*)          usage >&2; pis_die "unknown option: $1" ;;
    *)           [[ -z $subdir ]] || pis_die "only one subs folder can be given"
                 subdir=$1; shift ;;
  esac
done
subdir=${subdir:-.}
[[ -n $outdir ]] || pis_die "an output folder is required (-o DIR)"
[[ -d $subdir ]] || pis_die "no such folder: $subdir"
[[ $timeout =~ ^[0-9]+$ ]] || pis_die "timeout must be a number of seconds"
pis_require

subdir=$(realpath "$subdir")
mkdir -p "$outdir"; outdir=$(realpath "$outdir")
slot=$(pis_choose_slot "$mode")
live=false; [[ -n $slot ]] && live=true

tmp=$(mktemp -d "${TMPDIR:-/tmp}/compare-rejection.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
js=$tmp/compare_rejection.js
result=$outdir/compare.json
{ pis_cfg_line dir "$subdir" outDir "$outdir" resultPath "$result" live "$live"
  cat "$PIS_ROOT/pjsr/compare-rejection.js"; } > "$js"

pis_run_pjsr "$js" "$result" "$timeout" "$slot" "$tmp/pixinsight.log" || exit 3

python3 -I - "$result" <<'PY'
import json, os, sys
r = json.load(open(sys.argv[1]))
if not r.get("ok"):
    print("FAILED:", r.get("error", "unknown error"), file=sys.stderr); sys.exit(2)
print(f"{r['n']} subs, half-stacks of {r['half']}. Single-sub noise {r['singleSigma']:.3f} ADU; "
      f"ideal half-stack noise {r['idealHalfSigma']:.4f} ADU (16-bit ADU)\n")
print(f"{'Method':<30}{'Rej low':>9}{'Rej high':>10}{'Noise':>9}{'Eff':>7}{'Outliers':>10}{'Bias':>9}")
for a in r["algs"].values():
    bias = a.get("biasVsRefMean")
    print(f"{a['label']:<30}{a['rejLowPct']:>8.3f}%{a['rejHighPct']:>9.3f}%{a['halfSigma']:>9.4f}"
          f"{100*a['efficiency']:>6.1f}%{a['halfOutliers6']:>10}{'' if bias is None else f'{bias:+.3f}':>9}")
cands = {k: a for k, a in r["algs"].items() if k != "none"}
best = min(cands.values(), key=lambda a: (a["halfSigma"], a["halfOutliers6"]))
print(f"\nLowest noise: {best['label']}  (noise and outliers from the odd/even half-master difference)")
if os.environ.get("PI_PROGRESS") == "lines":   # the outcome for the GUI's job card
    print(f"@result ok Lowest noise: {best['label']} ({r['n']} subs)", file=sys.stderr)
PY
echo "Results, masters and rejection maps: $outdir"
exit
}
