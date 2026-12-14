#!/usr/bin/env bash
# run-tests.sh — end-to-end tests for bin/make-master.sh on synthetic subs.
# Needs PixInsight (runs it headless) and python3. Takes about a minute.
# Usage: tests/run-tests.sh

set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
mm=$here/../bin/make-master.sh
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
check "missing type"                    1 "--type must be"      -- "$mm" -y 2027
check "missing year"                    1 "four-digit year"     -- "$mm" -t dark
check "no library configured"           1 "no library folder"   -- "$mm" -t dark -y 2027
cd "$work/darkflat"
check "env library used for dry run"    0 "/lib/DarkLibrary/2027/MasterDark_2027" -- env PI_LIBRARY_ROOT="$work/lib" "$mm" -t dark -y 2027 -n --headless

echo; echo "$pass passed, $fail failed"
((fail == 0))
