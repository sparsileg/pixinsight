#!/usr/bin/env bash
# run-tests.sh — end-to-end tests for bin/pi-make-master.sh on synthetic subs.
# Needs PixInsight (runs it headless) and python3. Takes a couple of minutes.
# Usage: tests/run-tests.sh

set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
mm=$here/../bin/pi-make-master.sh
work=$(mktemp -d "${TMPDIR:-/tmp}/pis-tests.XXXXXX")
trap 'rm -rf "$work"' EXIT
export PIS_CONFIG=/nonexistent          # ignore the user's config
unset PI_LIBRARY_ROOT PI_BIAS_LIBRARY PI_DARK_LIBRARY PI_DARKFLAT_LIBRARY

pass=0 fail=0
check() {  # check NAME EXPECTED_EXIT EXPECTED_OUTPUT_REGEX -- command...
  local name=$1 want=$2 re=$3; shift 4
  local out code
  out=$("$@" 2>&1); code=$?
  if [[ $code == "$want" ]] && grep -qE -- "$re" <<<"$out"; then
    echo "PASS  $name"; ((pass++))
  else
    echo "FAIL  $name (exit $code, wanted $want; output must match: $re)"; sed 's/^/      /' <<<"$out"; ((fail++))
  fi
}
gen() { python3 -I "$here/make-synthetic-subs.py" "$@"; }

gen "$work/darkflat" 30
gen "$work/bias" 20 --type Bias --exposure 3.2e-05
gen "$work/few" 5
gen "$work/mixed" 12 --odd-gain 101
gen "$work/flats" 8 --type Flat
out=$work/out

cd "$work/darkflat"
check "darkflat master, winsorized, name" 0 "Winsorized.*" -- "$mm" -t darkflat -y 2027 -o "$out" --headless
[[ -f $out/MasterDarkFlat_2027_533MC_gain100_0.5s_-10C.xisf ]] && { echo "PASS  darkflat file exists"; ((pass++)); } \
  || { echo "FAIL  darkflat file missing"; ((fail++)); }
check "refuses to overwrite"            2 "already exists"      -- "$mm" -t darkflat -y 2027 -o "$out" --headless
check "dark dry run name"               0 "MasterDark_2027_533MC_gain100_0.5s_-10C.xisf" -- "$mm" -t dark -y 2027 -o "$out" -n --headless
check "bias type rejects dark subs"     2 "not a bias sub"      -- "$mm" -t bias -y 2027 -o "$out" --headless
cd "$work/bias"
check "bias master drops exposure"      0 "MasterBias_2027_533MC_gain100_-10C.xisf" -- "$mm" -t bias -y 2027 -o "$out" --headless
grep -q "'Master Bias'" "$out/MasterBias_2027_533MC_gain100_-10C.xisf" && grep -q 'name="EXPTIME" value="3.2e-05"' "$out/MasterBias_2027_533MC_gain100_-10C.xisf" \
  && { echo "PASS  bias keywords (IMAGETYP, EXPTIME)"; ((pass++)); } || { echo "FAIL  bias keywords"; ((fail++)); }
cd "$work/few"
check "percentile for 5 subs"           0 "Percentile clip"     -- "$mm" -t darkflat -y 2026 -o "$out" --headless
cd "$work/mixed"
check "mismatched gain rejected"        2 "do not all match"    -- "$mm" -t darkflat -y 2027 -o "$out" --headless
cd "$work/flats"
check "flat subs rejected"              2 "not a dark sub"      -- "$mm" -t darkflat -y 2027 -o "$out" --headless
cd "$work/darkflat"
check "missing type"                    1 "--type must be"      -- "$mm" -y 2027
check "missing year"                    1 "four-digit year"     -- "$mm" -t dark
cd "$work/darkflat"
check "no library: current folder"      0 "current folder"      -- "$mm" -t dark -y 2027 -n --headless
cd "$work/darkflat"
mkdir -p "$work/lib/DarkLibrary"
check "env library used for dry run"    0 "/lib/DarkLibrary/2027/MasterDark_2027" -- env PI_LIBRARY_ROOT="$work/lib" "$mm" -t dark -y 2027 -n --headless

# Session flats: current layout, and the older one with data/.
lib=$work/lib
ses=$work/T-x-sess-20261208
old=$work/T-y-sess-20261207
gen "$ses/flats" 8 --type Flat --level 30000 --filter ircut
gen "$old/data/flats" 8 --type Flat --level 30000 --filter duo
gen "$work/biassubs" 10 --type Bias --exposure 3.2e-05
mkdir -p "$lib" "$ses/masters" "$old/data/masters"
(cd "$work/biassubs" && "$mm" -t bias -y 2027 -o "$old/data/masters" --headless >/dev/null 2>&1)
flatenv=(env PI_LIBRARY_ROOT="$lib" "$mm" --headless)

cd "$ses"
check "flat with no calibration master" 2 "no usable master bias" -- "${flatenv[@]}"
cd "$work/darkflat"
"$mm" -t darkflat -y 2027 -o "$lib/DarkFlatsLibrary/2027" --headless >/dev/null 2>&1
cd "$ses/flats"
check "flat from flats/, dark flat"    0 "master dark flat: .*MasterDarkFlat_2027" -- "${flatenv[@]}"
[[ -f $ses/masters/MasterFlat_FILTER_ircut_20261208.xisf ]] && grep -q "'Master Flat'" "$ses/masters/MasterFlat_FILTER_ircut_20261208.xisf" \
  && { echo "PASS  master flat in session masters/"; ((pass++)); } || { echo "FAIL  master flat missing"; ((fail++)); }
[[ -z $(ls -A "$ses/masters" | grep '^\.make-master') ]] && { echo "PASS  work folder removed"; ((pass++)); } \
  || { echo "FAIL  work folder left behind"; ((fail++)); }
cd "$old"
check "older data/ layout, bias fallback" 0 "FALLING BACK" -- env PI_LIBRARY_ROOT="$work/emptylib" "$mm" --headless
[[ -f $old/data/masters/MasterFlat_FILTER_duo_20261207.xisf ]] && { echo "PASS  master flat in data/masters/"; ((pass++)); } \
  || { echo "FAIL  data/masters flat missing"; ((fail++)); }
loose=$work/loose
gen "$loose" 8 --type Flat --level 30000 --filter duo
cp "$old/data/masters"/MasterBias_* "$loose/"
cd "$loose"
check "flats outside a session"         0 "Saved: .*/loose/MasterFlat_FILTER_duo_20261209" -- env PI_LIBRARY_ROOT="$work/emptylib" "$mm" --headless
check "rerun ignores masters as subs"   2 "already exists"      -- env PI_LIBRARY_ROOT="$work/emptylib" "$mm" --headless

echo; echo "$pass passed, $fail failed"
((fail == 0))
