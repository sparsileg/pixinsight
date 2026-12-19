#!/usr/bin/env bash
# pi-new-session.sh — make an imaging session's folder, ready for a night's capture:
#   <targets>/PROJECT/OBJECT-FILTER-sess-DATE/ holding lights/ flats/ masters/ analysis/
# with the matching master dark from the dark library copied into masters/.
#
# Usage: pi-new-session.sh [options] PROJECT FILTER
#   PROJECT               the project's folder, named OBJECT-NAME, e.g. IC410-Tadpoles: a name,
#                         under PI_TARGETS_DIR, or a path. It's made if it doesn't exist. The
#                         sessions are named after its OBJECT part, e.g. IC410-ircut-sess-DATE
#   FILTER                the filter, as the FITS FILTER keyword has it (duo, ircut, ...)
#   -d, --date YYYYMMDD   the session's date: the date of the night's astronomical dusk, even
#                         when the session runs past midnight (default: today; before noon,
#                         yesterday, so a run in the small hours names last night's session)
#   -e, --exposure SEC    the lights' exposure, for the master dark (e.g. 300 or 0.5)
#   -T, --temp C          the sensor set point, for the master dark (e.g. -20)
#   -g, --gain N          the gain, if the library holds darks at more than one
#   -s, --sensor NAME     the sensor (533MC, ...), if the library holds darks of more than one
#   -n, --dry-run         print what would be made and copied; change nothing
#   -h, --help
#
# The master dark is MasterDark_<year>_<sensor>_gain<gain>_<exposure>s_<temp>C.xisf from
# PI_DARK_LIBRARY (default PI_LIBRARY_ROOT/DarkLibrary), newest year first. With no -e and -T
# no dark is copied; run the script again with them to add one (or a second, for another
# exposure). Dark flats aren't copied: pi-make-master.sh takes the matching one from the
# library when it makes the session's master flat.
#
# If the session already exists, only what's missing is added; nothing is overwritten.
# Exit codes: 0 ok, 1 usage error or no matching master dark.

#gui title "New session"
#gui order 10
#gui section "Capture"
#gui arg PROJECT folder
#gui project PROJECT
#gui nocwd
#gui option --date fill=night
#gui arg FILTER choices=duo,ircut
#gui option --exposure "label=Exposure (s)"
#gui option --temp "label=Set point (°C)"

{  # read in full before any of it runs, so editing this file can't break a run
set -euo pipefail
# shellcheck source=../lib/pi-common.sh
source "$(dirname "$(realpath "$0")")/../lib/pi-common.sh"
pis_load_config

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

date=$(if (($(date +%-H) < 12)); then date -d yesterday +%Y%m%d; else date +%Y%m%d; fi)
exposure="" temp="" gain="" sensor="" dry=false
args=()
while (($#)); do
  case $1 in
    -d|--date)     pis_need_value "$@"; date=$2; shift ;;
    -e|--exposure) pis_need_value "$@"; exposure=$2; shift ;;
    -T|--temp)     pis_need_value "$@"; temp=$2; shift ;;
    -g|--gain)     pis_need_value "$@"; gain=$2; shift ;;
    -s|--sensor)   pis_need_value "$@"; sensor=$2; shift ;;
    -n|--dry-run)  dry=true ;;
    -h|--help)     usage; exit 0 ;;
    --)            shift; args+=("$@"); break ;;
    -?*)           pis_die "unknown option: $1 (see --help)" ;;
    *)             args+=("$1") ;;
  esac
  shift
done
((${#args[@]} == 2)) || { usage >&2; pis_die "give the project and the filter"; }
project=${args[0]%/} filter=${args[1]}

{ [[ $date =~ ^[0-9]{8}$ ]] && date -d "$date" >/dev/null 2>&1; } ||
  pis_die "--date must be a date as YYYYMMDD: $date"
[[ $filter =~ ^[A-Za-z0-9._+]+$ ]] || pis_die "the filter must be one word, with no spaces or dashes: $filter"
if [[ $project == */* ]]; then
  pdir=$project
else
  [[ -n ${PI_TARGETS_DIR:-} ]] ||
    pis_die "give the project as a path, or set PI_TARGETS_DIR in the config file"
  [[ -d $PI_TARGETS_DIR ]] || pis_die "PI_TARGETS_DIR not found: $PI_TARGETS_DIR"
  pdir=$PI_TARGETS_DIR/$project
fi
pname=${pdir##*/}
[[ -n $pname && $pname != . && $pname != .. ]] || pis_die "not a project folder: $project"
[[ $pname =~ ^([A-Za-z0-9._+]+)-[^[:space:]]+$ ]] ||
  pis_die "the project's name must be OBJECT-NAME, with no spaces, e.g. IC410-Tadpoles: $pname"
object=${BASH_REMATCH[1]}
session=$pdir/$object-$filter-sess-$date

# --- the master dark -----------------------------------------------------------------------
dark=""
if [[ -n $exposure || -n $temp ]]; then
  [[ -n $exposure && -n $temp ]] || pis_die "give both --exposure and --temp for the master dark"
  [[ $exposure =~ ^([0-9]+(\.[0-9]*)?|\.[0-9]+)$ ]] || pis_die "--exposure must be seconds: $exposure"
  [[ $temp =~ ^-?[0-9]+$ ]] || pis_die "--temp must be whole degrees C, e.g. -20: $temp"
  [[ -z $gain || $gain =~ ^[0-9]+$ ]] || pis_die "--gain must be a number: $gain"
  exposure=$(sed -E 's/^\./0./; s/\.$//; s/(\.[0-9]*[1-9])0+$/\1/; s/\.0+$//' <<<"$exposure")   # 300.0 -> 300, .50 -> 0.5
  [[ -n ${PI_DARK_LIBRARY:-} ]] ||
    pis_die "no dark library: set PI_LIBRARY_ROOT (or PI_DARK_LIBRARY) in the config file"
  [[ -d $PI_DARK_LIBRARY ]] || pis_die "dark library not found: $PI_DARK_LIBRARY"
  re="^MasterDark_([0-9]{4})_(${sensor:-[^_]+})_gain(${gain:-[0-9]+})_${exposure//./\\.}s_${temp}C\.xisf$"
  best="" found=()
  while IFS= read -r f; do
    [[ ${f##*/} =~ $re ]] || continue
    y=${BASH_REMATCH[1]}
    if [[ -z $best || $y > $best ]]; then best=$y found=("$f")
    elif [[ $y == "$best" ]]; then found+=("$f"); fi
  done < <(find "$PI_DARK_LIBRARY" -maxdepth 2 -type f -name 'MasterDark_*.xisf' | sort)
  if ((${#found[@]} == 0)); then
    pis_die "no master dark for ${exposure}s at ${temp}C${gain:+, gain $gain}${sensor:+, sensor $sensor} in $PI_DARK_LIBRARY"
  elif ((${#found[@]} > 1)); then
    echo "error: more than one master dark matches; choose with --gain or --sensor:" >&2
    printf '  %s\n' "${found[@]}" >&2
    exit 1
  fi
  dark=${found[0]}
fi

# --- make it -------------------------------------------------------------------------------
say() { if $dry; then echo "would $*"; else echo "$*"; fi; }
[[ -d $pdir ]] || { say "make project  $pdir"; $dry || mkdir -p -- "$pdir"; }
if [[ -d $session ]]; then
  echo "Session exists: $session (adding only what's missing)"
else
  say "make session  $session"
fi
for sub in lights flats masters analysis; do
  [[ -d $session/$sub ]] && continue
  say "make          $session/$sub/"
  $dry || mkdir -p -- "$session/$sub"
done
if [[ -n $dark ]]; then
  to=$session/masters/${dark##*/}
  if [[ -e $to ]]; then
    echo "already there: masters/${dark##*/}"
  else
    say "copy dark     $dark"
    $dry || { cp -p -- "$dark" "$to.part" && mv -- "$to.part" "$to"; } ||
      pis_die "could not copy $dark"
  fi
else
  echo "No master dark copied (give --exposure and --temp to copy one)."
fi
pis_result ok "$($dry && echo "Dry run: would make" || echo "Ready:") ${session##*/}$([[ -z $dark ]] && echo " (no master dark copied)")"
exit
}
