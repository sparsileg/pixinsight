#!/usr/bin/env bash
# pi-correct.sh — correct an image in the PixInsight project: BlurXTerminator (correct only),
# then SpectrophotometricFluxCalibration, run on the image VIEW, and the project saved with them
# in the image's history.
#
# Usage: pi-correct.sh [options] VIEW
#   VIEW                   the image's identifier in the project, as in PixInsight's view list
#                          (e.g. MasterLight_ircut)
#       --no-bxt           skip BlurXTerminator
#       --no-spfc          skip SpectrophotometricFluxCalibration
#       --narrowband       SPFC in narrowband mode: Ha (656.3 nm) and OIII (500.7 nm), for a
#                          dual-band filter; otherwise broadband, with PixInsight's default
#                          filters (the Sony colour sensor curves with a UV/IR-cut filter)
#       --bandwidth NM     with --narrowband: the filter's bandwidth (default: PixInsight's, 3)
#       --timeout S        give PixInsight up to S seconds (default 1800)
#   -n, --dry-run          check the project and the image, and say what would be done
#   -h, --help
#
# The project is the one chosen at the top of pyx's page (PI_PROJECT; see config.example), so
# the command names only the image. A hidden PixInsight loads the project, runs the steps on the
# image, and saves the project beside the old one; only when everything worked does the new copy
# take the old one's place. So the project needs as much free space again on its drive while
# this runs. Close the project in PixInsight first: if it is open there, saving it there later
# would undo this. The image needs an astrometric solution for SPFC (WBPP's masters have one).
#
# Exit codes: 0 ok, 1 usage/environment error, 2 the project has no such image, 3 PixInsight
# failed (the project is left as it was).

#gui title "BXT + SPFC"
#gui order 52
#gui section "Process"
#gui pxproject
#gui nocwd
#gui arg VIEW view "label=Image"
#gui option --no-bxt invert "label=BlurXTerminator"
#gui option --no-spfc invert "label=SPFC"
#gui option --bandwidth "label=Bandwidth (nm)"
#gui option --timeout "label=Timeout (s)"

{  # read in full before running, so editing this file can't change a run
set -euo pipefail
# shellcheck source=../lib/pi-common.sh
source "$(dirname "$(realpath "$0")")/../lib/pi-common.sh"
pis_load_config

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

bxt=true spfc=true narrowband=false bandwidth="" timeout=1800 dry=false args=()
while (($#)); do
  case "$1" in
    --no-bxt)      bxt=false; shift ;;
    --no-spfc)     spfc=false; shift ;;
    --narrowband)  narrowband=true; shift ;;
    --bandwidth)   pis_need_value "$@"; bandwidth=$2; shift 2 ;;
    --timeout)     pis_need_value "$@"; timeout=$2; shift 2 ;;
    -n|--dry-run)  dry=true; shift ;;
    -h|--help)     usage; exit 0 ;;
    -*)            usage >&2; pis_die "unknown option: $1" ;;
    *)             args+=("$1"); shift ;;
  esac
done
((${#args[@]} == 1)) || { usage >&2; pis_die "give one image identifier"; }
view=${args[0]}
[[ $view =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || pis_die "not an image identifier: $view (letters, digits and _)"
[[ $bxt == true || $spfc == true ]] || pis_die "--no-bxt and --no-spfc: nothing to do"
[[ $timeout =~ ^[1-9][0-9]*$ ]] || pis_die "--timeout: a number of seconds, not $timeout"
if [[ -n $bandwidth ]]; then
  [[ $narrowband == true ]] || pis_die "--bandwidth is for --narrowband"
  [[ $bandwidth =~ ^[0-9]+(\.[0-9]+)?$ ]] || pis_die "--bandwidth: a number of nanometres, not $bandwidth"
fi
pis_require
pis_project
[[ $PI_PROJECT != *'"'* ]] || pis_die "the project's path has a \" in it, which PixInsight's commands can't take"

echo "Project: $PI_PROJECT"
mapfile -t views < <(pis_project_views)
found=false
for v in "${views[@]}"; do [[ $v == "$view" ]] && found=true; done
if [[ $found != true ]]; then
  echo "error: the project has no image $view; its images:" >&2
  printf '  %s\n' "${views[@]}" >&2
  pis_result bad "The project has no image $view"
  exit 2
fi

steps=()
[[ $bxt == true ]] && steps+=("BlurXTerminator (correct only)")
if [[ $spfc == true ]]; then
  if [[ $narrowband == true ]]; then steps+=("SPFC, narrowband${bandwidth:+, $bandwidth nm}")
  else steps+=("SPFC, broadband"); fi
fi
plan=$(printf '%s, then ' "${steps[@]}"); plan=${plan%, then }

parent=$(dirname "$PI_PROJECT") name=$(basename "$PI_PROJECT")
size=$(du -sb "$PI_PROJECT" | cut -f1)
free=$(df -B1 --output=avail "$parent" | tail -1 | tr -d ' ')
need=$((size + size / 10 + 100 * 1024 * 1024))
if ((free < need)); then
  pis_die "not enough room beside the project: it takes $((size / 1048576)) MiB, and saving needs about $((need / 1048576)) MiB free on its drive ($((free / 1048576)) MiB are)"
fi

if [[ $dry == true ]]; then
  echo "Would run on $view: $plan; then save the project."
  pis_result ok "Dry run: $view is in the project; would run $plan"
  exit 0
fi

slot=$(pis_find_slot)
if [[ -n $slot ]]; then
  echo "Note: PixInsight is open (slot $slot). If this project is open in it, close it without saving" >&2
  echo "      once this has finished, then open it again; saving it there would undo this." >&2
fi

new=$parent/.${name%.pxiproject}.pyx-new.pxiproject
old=$parent/.${name%.pxiproject}.pyx-old.pxiproject
[[ ! -e $old ]] || pis_die "an earlier run left $old: look in it, and remove it or put it back"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/correct.XXXXXX")
trap 'rm -rf "$tmp"; [[ -n ${new:-} && -d $new ]] && rm -rf -- "$new"' EXIT
rm -rf -- "$new"   # left by a run that was stopped

js=$tmp/correct.js result=$tmp/result.json scp=$tmp/correct.scp
{ pis_cfg_line view "$view" bxt "$bxt" spfc "$spfc" narrowband "$narrowband" bandwidth "$bandwidth" \
               resultPath "$result" progressPath "$tmp/progress"
  cat "$PIS_ROOT/pjsr/correct.js"; } > "$js"
# PixInsight's own commands: load the project, run the steps, save it as a new copy. The copy is
# saved even when a step fails (a command script can't stop part way); it is then thrown away.
printf 'project load "%s"\nrun "%s"\nproject save "%s"\n' "$PI_PROJECT" "$js" "$new" > "$scp"

echo "Running on $view: $plan."
pis_run_pjsr "$scp" "$result" "$timeout" "" "$tmp/pixinsight.log" "$tmp/progress" || exit 3

python3 -I - "$result" <<'PY' || exit 3
import json, sys
r = json.load(open(sys.argv[1]))
def result(level, text):   # the outcome for the GUI's job card (see pis_result)
    import os
    if os.environ.get("PI_PROGRESS") == "lines":
        print(f"@result {level} {text}", file=sys.stderr)
if not r.get("ok"):
    print(f"error: {r.get('error')}", file=sys.stderr)
    if r.get("log"):
        print("PixInsight's console, last lines:", file=sys.stderr)
        print(r["log"], file=sys.stderr)
    result("bad", f"Not done, the project is as it was: {r.get('error')}")
    sys.exit(1)
for s in r["steps"]:
    extra = ""
    if s.get("filters"):
        extra = f" ({', '.join(s['filters'])}; catalog {s.get('catalog')})"
    print(f"  {s['name']}: {s['seconds']:.0f} s{extra}")
if r.get("gaia"):
    print(f"  Gaia databases, as in the usual PixInsight: {', '.join(r['gaia'])}")
PY

[[ -f $new/project.xosm ]] && grep -q "<MainView id=\"$view\"" "$new/project.xosm" \
  || { pis_result bad "PixInsight didn't save the project; it is as it was"; pis_die "PixInsight didn't save the project (see above); it is as it was"; }
mv -- "$PI_PROJECT" "$old"
if ! mv -- "$new" "$PI_PROJECT"; then
  mv -- "$old" "$PI_PROJECT"
  pis_die "could not put the new copy in place; the project is as it was"
fi
rm -rf -- "$old"
echo "Saved the project, with $plan in $view's history."
pis_result ok "$view: $plan; project saved"
exit 0
}
