#!/usr/bin/env bash
# pi-reject-subframes.sh — find the bad light frames of each session with SubframeSelector, so
# that pi-wbpp.sh leaves them out.
#
# Usage: pi-reject-subframes.sh -f FILTER [options] [FOLDER]
#   FOLDER               a session, or a project folder: each of its sessions in turn
#                        (default: the folder it's run in)
#   -f, --filter NAME    the frames' FILTER, e.g. duo or ircut, or auto: each session's own
#                        (required)
#   -x, --ext TYPE       only fit or only xisf frames (default: both)
#   -a, --approval EXPR  approval expression, or standard (the default: one expression for
#                        narrowband filters, another for the rest, below)
#   -i, --icons FILE     process icon file (.xpsm) holding the CosmeticCorrection icon
#                        (default: PI_WBPP_ICONS from the config file, else the
#                        repository's pjsr/cosmetic-correction.xpsm)
#   -t, --template NAME  name of that icon (default CC)
#       --scale ARCSEC   subframe scale, arcsec/pixel
#       --gain E         camera gain, e-/ADU
#       --bits N         camera resolution, bits (default 16)
#       --midnight H     site local midnight, UTC hour
#   -n, --dry-run        list the frames, masters and settings, and exit
#       --timeout SEC    stop PixInsight after SEC seconds (default 7200)
#   -h, --help
#
# For each session, the session's light frames of that filter are calibrated as WBPP would
# calibrate them, a few at a time, into a work folder: ImageCalibration with the session's
# masters (masters/: the dark of the lights' exposure, the flat of their filter, the bias if
# there is one), CosmeticCorrection from the process icon, Debayer. SubframeSelector measures
# the calibrated frames and the approval expression picks out the bad ones. Then:
#   analysis/rejected_FILTER.txt     the rejected frames, with the conditions they fail;
#                                    pi-wbpp.sh does not load them (delete a line to restore)
#   analysis/subframes_FILTER_TIME.csv  the measurements, as SubframeSelector's CSV export
# The calibrated files are deleted as soon as they are measured; the work folder is
# PI_WORK_DIR/SESSION if set in the config file, else the session's results/.sfs-work, and
# is removed at the end. The original frames are only read. Weighting is left to WBPP.
# Inside a session folder (NAME-sess-YYYYMMDD, or a folder in it) that session is done; in a
# folder holding sessions, each session in turn.
#
# With -f auto, each session's filter is the one in its name (OBJECT-FILTER-sess-YYYYMMDD);
# for a folder not named that way, the FILTER of its first light frame. So a project with duo
# and ircut sessions is done in one run, each session with its own filter.
#
# Approval, on the calibrated frames (XMedian: the median of X over the session's frames):
#   narrowband (duo, ha, oiii, sii and the like):  Eccentricity < 0.9 && Stars > 0.5*StarsMedian
#   other filters (ircut, L, R, G, B...):          the same && Median < 1.5*MedianMedian
# The expressions take SubframeSelector's variables, with XSigma, XMin, XMax and XMedian, and
# JavaScript (Math.abs...). The CSV's weight column is PSFSignalWeight, WBPP's default weight.
#
# Settings, unless given as options, come from the frames' headers:
#   subframe scale  206.265 x XPIXSZ / FOCALLEN, else 1 (FWHM in pixels)
#   camera gain     EGAIN, else 1 (Median and Noise in ADU)
#   resolution      16 bits, the range of the FITS data
#   local midnight  PI_SITE_MIDNIGHT from the config file, else from SITELONG, else 0 UTC
# They set the units of the measurements in the CSV. The default approval expressions use
# only ratios and counts, so they reject the same frames whatever the settings; set them when
# an expression of your own uses units, such as FWHM < 3 (arcseconds).
#
# Exit codes: 0 ok, 1 usage/environment error, 2 some frames not calibrated or measured,
# 3 no result.

#gui title "Reject subframes"
#gui order 40
#gui arg FOLDER folder "label=Session or project" cwd
#gui option --filter "choices=auto:Auto,duo,ircut" required
#gui choice --filter auto "each session's filter: the one in the session's name (OBJECT-FILTER-sess-DATE), else the FILTER of its first light frame. A project's sessions are each done with their own filter."
#gui option --ext choices=fit,xisf "label=File type"
#gui option --icons file default=$PI_WBPP_ICONS "label=Icon file"
#gui option --approval "choices=standard:Standard" other default=standard "label=Approval"
#gui choice --approval standard "keeps a frame whose stars are round (Eccentricity < 0.9) and number at least half the session's typical frame's (Stars > 0.5*StarsMedian); for ircut and other broadband filters, its sky background must also be under 1.5 times the typical frame's (Median < 1.5*MedianMedian). Typical: the median over the session's frames."
#gui option --template "label=Icon name"
#gui option --scale "label=Scale (″/px)"
#gui option --gain "label=Gain (e-/ADU)"
#gui option --bits "label=Bit depth"
#gui option --midnight "label=Local midnight (UTC h)"
#gui option --timeout "label=Timeout (s)"

{  # read in full before any of it runs, so editing this file can't break a run
set -euo pipefail
# shellcheck source=../lib/pi-common.sh
source "$(dirname "$(realpath "$0")")/../lib/pi-common.sh"
pis_load_config

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

APPROVAL_NARROWBAND='Eccentricity < 0.9 && Stars > 0.5*StarsMedian'
APPROVAL_BROADBAND="$APPROVAL_NARROWBAND && Median < 1.5*MedianMedian"
WEIGHTING='PSFSignalWeight'
BATCH=8

filter="" ext="" approval="" icons=$PI_WBPP_ICONS template=CC scale="" gain="" bits=""
midnight=${PI_SITE_MIDNIGHT:-} dry=false timeout=7200 args=()
while (($#)); do
  case "$1" in
    -f|--filter)   pis_need_value "$@"; filter=$2; shift 2 ;;
    -x|--ext)      pis_need_value "$@"; ext=${2,,}; shift 2 ;;
    -a|--approval) pis_need_value "$@"; approval=$2; shift 2 ;;
    -i|--icons)    pis_need_value "$@"; icons=$2; shift 2 ;;
    -t|--template) pis_need_value "$@"; template=$2; shift 2 ;;
    --scale)       pis_need_value "$@"; scale=$2; shift 2 ;;
    --gain)        pis_need_value "$@"; gain=$2; shift 2 ;;
    --bits)        pis_need_value "$@"; bits=$2; shift 2 ;;
    --midnight)    pis_need_value "$@"; midnight=$2; shift 2 ;;
    -n|--dry-run)  dry=true; shift ;;
    --timeout)     pis_need_value "$@"; timeout=$2; shift 2 ;;
    -h|--help)     usage; exit 0 ;;
    -*)            usage >&2; pis_die "unknown option: $1" ;;
    *)             args+=("$1"); shift ;;
  esac
done
((${#args[@]} <= 1)) || { usage >&2; exit 1; }
[[ -n $filter ]] || { usage >&2; pis_die "give the filter: -f duo, -f ircut or -f auto"; }
[[ ${filter,,} == auto ]] && filter=auto
[[ $ext == fits ]] && ext=fit
[[ -z $ext || $ext == fit || $ext == xisf ]] || { usage >&2; pis_die "-x wants fit or xisf"; }
for v in scale gain bits midnight; do
  [[ -z ${!v} || ${!v} =~ ^([0-9]+(\.[0-9]*)?|\.[0-9]+)$ ]] || pis_die "--$v wants a number: ${!v}"
  [[ ${!v} != .* ]] || printf -v "$v" '0%s' "${!v}"   # .96 -> 0.96
done
[[ $timeout =~ ^[0-9]+$ ]] || pis_die "--timeout wants whole seconds: $timeout"
[[ -f $icons ]] || pis_die "no such icon file: $icons"
icons=$(realpath "$icons")
dir=$(realpath "${args[0]:-.}"); [[ -d $dir ]] || pis_die "no such folder: ${args[0]}"
pis_require

pis_find_scope "$dir"
dir=$scope_dir
# A project: each session in turn, by running this script on it.
if [[ $scope_kind == project ]]; then
  opts=(-f "$filter" -i "$icons" -t "$template" --timeout "$timeout")
  [[ -n $approval ]] && opts+=(-a "$approval")
  [[ -n $ext ]] && opts+=(-x "$ext")
  for v in scale gain bits midnight; do [[ -n ${!v} ]] && opts+=("--$v" "${!v}"); done
  $dry && opts+=(-n)
  status=0
  for s in "$dir"/*-sess-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]/; do
    echo >&2
    code=0
    PIS_SKIP_EMPTY=1 "$0" "${opts[@]}" "${s%/}" || code=$?
    ((code > status)) && status=$code
  done
  exit "$status"
fi
echo "Session: $dir" >&2
if [[ $filter == auto ]]; then
  name=${dir##*/} base=${dir##*/}; base=${base%-sess-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]}
  if [[ $base != "$name" && $base == *-* && -n ${base##*-} ]]; then
    filter=${base##*-}
    echo "Filter: $filter (from the session name)" >&2
  else
    code=0
    filter=$(python3 -I "$PIS_ROOT/lib/select-lights.py" --filter-of "$dir" "$ext") || code=$?
    if ((code == 4)) && [[ -n ${PIS_SKIP_EMPTY:-} ]]; then
      echo "  no ${ext:+$ext }light frames with a FILTER: skipped" >&2
      exit 0
    fi
    ((code == 0)) || pis_die "-f auto: no filter in the folder's name, and no ${ext:+$ext }light frame with a FILTER below $dir"
    echo "Filter: $filter (from the first light frame's FILTER)" >&2
  fi
fi
if [[ -z $approval || $approval == standard ]]; then
  case ${filter,,} in
    duo|ha|h-alpha|halpha|oiii|o3|sii|s2|*extreme*|*enhance*|*ultimate*|*nbz*|alp-t*) approval=$APPROVAL_NARROWBAND ;;
    *) approval=$APPROVAL_BROADBAND ;;
  esac
fi

# --- frames, masters and settings ---------------------------------------------
tmp=$(mktemp -d "${TMPDIR:-/tmp}/pi-reject-subframes.XXXXXX")
work=""
made_results=""   # a results/ folder this run made for its work folder, removed again if empty
# shellcheck disable=SC2329  # run by trap, which ShellCheck misses inside { }
cleanup() {
  rm -rf "$tmp"; [[ -n $work ]] && rm -rf "$work"
  [[ -n $made_results ]] && rmdir "$made_results" 2>/dev/null
  return 0
}
trap cleanup EXIT
trap 'echo >&2; exit 130' INT TERM
sel=$tmp/selection.json
code=0
python3 -I "$PIS_ROOT/lib/select-lights.py" "$dir" "$ext" "$filter" \
  "$midnight" "$scale" "$gain" "$bits" >"$sel" || code=$?
if ((code == 4)) && [[ -n ${PIS_SKIP_EMPTY:-} ]]; then
  echo "  no ${ext:+$ext }light frames with filter $filter: skipped" >&2
  exit 0
elif ((code)); then
  python3 -I -c 'import json,sys; print("error: " + json.load(open(sys.argv[1]))["error"], file=sys.stderr)' "$sel"
  exit 1
fi
python3 -I - "$sel" <<'PY' || exit 1
import json, os, sys
s = json.load(open(sys.argv[1]))
p, m = s["params"], s["masters"]
print(f'{len(s["files"])} light frames, {s["equipment"]}', file=sys.stderr)
print(f'  subframe scale {p["scale"]:.4f}"/px, gain {p["gain"]:.4f} e-/ADU, '
      f'{p["bits"]}-bit, local midnight {p["midnight"]} UTC', file=sys.stderr)
for n in s["notes"]:
    print("  note: " + n, file=sys.stderr)
for k in ("bias", "dark", "flat"):
    print(f'  master {k}: {os.path.basename(m[k]) if m[k] else "none"}', file=sys.stderr)
for problem in m["problems"]:
    print("error: " + problem, file=sys.stderr)
sys.exit(1 if m["problems"] else 0)
PY
echo "Approval: $approval" >&2
if $dry; then
  python3 -I -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1]))["files"]))' "$sel"
  exit 0
fi

# --- run ----------------------------------------------------------------------
if [[ -n ${PI_WORK_DIR:-} ]]; then w=$PI_WORK_DIR/$(basename "$dir").sfs-work
else w=$dir/results/.sfs-work
fi
# The work folder is removed at the end, so it must be this run's own.
[[ -e $w ]] && pis_die "work folder exists (another run, or one that was killed?): $w"
[[ $w == "$dir/results/"* && ! -e $dir/results ]] && made_results=$dir/results
mkdir -p "$w" "$dir/analysis"
work=$w
result=$tmp/result.json job=$tmp/job.js
stamp=$(date +%Y%m%d-%H%M%S)
csv=$dir/analysis/subframes_${filter,,}_$stamp.csv
rejected=$dir/analysis/rejected_${filter,,}.txt
{
  echo '#engine v8'
  python3 -I - "$sel" "$result" "$tmp/progress" "$approval" "$WEIGHTING" "$csv" "$work" "$template" "$BATCH" <<'PY'
import json, sys
sel, result, progress, approval, weighting, csv, work, template, batch = sys.argv[1:]
s = json.load(open(sel))
cfg = dict(s["params"], files=s["files"], masters=s["masters"], approval=approval,
           weighting=weighting, csvPath=csv, workDir=work, template=template, batch=int(batch),
           resultPath=result, progressPath=progress)
print("var CFG = " + json.dumps(cfg) + ";")
PY
  cat "$PIS_ROOT/pjsr/subframes.js"
} >"$job"
# Process icons are opened by a command script, which then runs the job.
printf 'open "%s"\nrun -x "%s"\n' "$icons" "$job" >"$tmp/start.scp"

pis_run_pjsr "$tmp/start.scp" "$result" "$timeout" "" "$tmp/pixinsight.log" "$tmp/progress" || exit 3

python3 -I - "$result" "$csv" "$rejected" "$dir" "$filter" "$approval" "$stamp" <<'PY'
import json, os, sys
result, csv, rejected, session, filt, approval, stamp = sys.argv[1:]
r = json.load(open(result))
if not r["ok"]:
    print("error: " + r["error"], file=sys.stderr)
    sys.exit(2)
rows = r["rows"]
bad = [x for x in rows if not x["approved"]]
print(f"Measured {len(rows)}, rejected {len(bad)}", file=sys.stderr)
problems = len(r["notCalibrated"]) + len(r["notMeasured"])
if os.environ.get("PI_PROGRESS") == "lines":   # the outcome for the GUI's job card
    text = f"{os.path.basename(session)}: rejected {len(bad)} of {len(rows)} frames"
    if problems:
        text += f"; {problems} not calibrated or measured"
    print(f"@result {'bad' if problems else 'ok'} {text}", file=sys.stderr)
lines = [f"# Light frames of filter {filt} that pi-reject-subframes.sh rejected ({stamp[:8]} {stamp[9:11]}:{stamp[11:13]}).",
         "# pi-wbpp.sh does not load them. Delete a line to restore that frame, or this file for all.",
         f"# Approval: {approval}"]
for x in bad:
    why = "; ".join(f'{c} ({c.split()[0]} = {x.get(c.split()[0], float("nan")):.4g})' for c in x["failing"])
    print(f"  rejected  {os.path.basename(x['path'])}: {why}", file=sys.stderr)
    lines.append(f"{os.path.relpath(x['path'], session)}  # {why}")
with open(rejected, "w") as f:
    f.write("\n".join(lines) + "\n")
for e in r.get("calibrationErrors", []):
    print("ImageCalibration: " + e, file=sys.stderr)
for k, what in (("notCalibrated", "not calibrated"), ("notMeasured", "not measured")):
    for f in r[k]:
        print(f"{what}: {f}", file=sys.stderr)
print(f"Rejection list:   {rejected}", file=sys.stderr)
print(f"Measurements CSV: {csv}", file=sys.stderr)
sys.exit(2 if r["notCalibrated"] or r["notMeasured"] else 0)
PY
exit
}
