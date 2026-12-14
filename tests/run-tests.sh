#!/usr/bin/env bash
# run-tests.sh — end-to-end tests for bin/pi-make-master.sh (on synthetic subs) and pi-run.sh.
# Needs PixInsight (runs it headless) and python3. Takes a couple of minutes.
# Usage: tests/run-tests.sh

set -uo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd -P) || exit 1
mm=$here/../bin/pi-make-master.sh
work=$(mktemp -d "${TMPDIR:-/tmp}/pis-tests.XXXXXX")
trap 'rm -rf "$work"' EXIT
export PIS_CONFIG=/nonexistent          # ignore the user's config
unset PI_LIBRARY_ROOT PI_BIAS_LIBRARY PI_DARK_LIBRARY PI_DARKFLAT_LIBRARY

pass=0 fail=0
ok()  { echo "PASS  $1"; pass=$((pass + 1)); }
bad() { echo "FAIL  $1"; fail=$((fail + 1)); }
assert() {  # assert PASS_NAME FAIL_NAME command...
  local yes=$1 no=$2; shift 2
  if "$@"; then ok "$yes"; else bad "$no"; fi
}
has() { [[ -f $1 ]] && grep -q -- "$2" "$1"; }          # has FILE TEXT
no_work_folder() { ! compgen -G "$1/.make-master*" >/dev/null; }

check() {  # check NAME EXPECTED_EXIT EXPECTED_OUTPUT_REGEX -- command...
  local name=$1 want=$2 re=$3; shift 4
  local out code
  out=$("$@" 2>&1); code=$?
  if [[ $code == "$want" ]] && grep -qE -- "$re" <<<"$out"; then
    ok "$name"
  else
    bad "$name (exit $code, wanted $want; output must match: $re)"
    printf '      %s\n' "${out//$'\n'/$'\n'      }"
  fi
}
gen() { python3 -I "$here/make-synthetic-subs.py" "$@"; }

gen "$work/darkflat" 30
gen "$work/bias" 20 --type Bias --exposure 3.2e-05
gen "$work/few" 5
gen "$work/mixed" 12 --odd-gain 101
gen "$work/flats" 8 --type Flat
out=$work/out

cd "$work/darkflat" || exit 1
check "darkflat master, winsorized, name" 0 "Winsorized.*" -- "$mm" -t darkflat -y 2027 -o "$out" --headless
assert "darkflat file exists" "darkflat file missing" test -f "$out/MasterDarkFlat_2027_533MC_gain100_0.5s_-10C.xisf"
check "refuses to overwrite"            2 "already exists"      -- "$mm" -t darkflat -y 2027 -o "$out" --headless
check "dark dry run name"               0 "MasterDark_2027_533MC_gain100_0.5s_-10C.xisf" -- "$mm" -t dark -y 2027 -o "$out" -n --headless
check "bias type rejects dark subs"     2 "not a bias sub"      -- "$mm" -t bias -y 2027 -o "$out" --headless
cd "$work/bias" || exit 1
check "bias master drops exposure"      0 "MasterBias_2027_533MC_gain100_-10C.xisf" -- "$mm" -t bias -y 2027 -o "$out" --headless
bias=$out/MasterBias_2027_533MC_gain100_-10C.xisf
assert "bias keyword IMAGETYP" "bias keyword IMAGETYP" has "$bias" "'Master Bias'"
assert "bias keyword EXPTIME" "bias keyword EXPTIME" has "$bias" 'name="EXPTIME" value="3.2e-05"'
cd "$work/few" || exit 1
check "percentile for 5 subs"           0 "Percentile clip"     -- "$mm" -t darkflat -y 2026 -o "$out" --headless
cd "$work/mixed" || exit 1
check "mismatched gain rejected"        2 "do not all match"    -- "$mm" -t darkflat -y 2027 -o "$out" --headless
cd "$work/flats" || exit 1
check "flat subs rejected"              2 "not a dark sub"      -- "$mm" -t darkflat -y 2027 -o "$out" --headless
cd "$work/darkflat" || exit 1
check "missing type"                    1 "--type must be"      -- "$mm" -y 2027
check "missing year"                    1 "four-digit year"     -- "$mm" -t dark
cd "$work/darkflat" || exit 1
check "no library: current folder"      0 "current folder"      -- "$mm" -t dark -y 2027 -n --headless
cd "$work/darkflat" || exit 1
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

cd "$ses" || exit 1
check "flat with no calibration master" 2 "no usable master bias" -- "${flatenv[@]}"
cd "$work/darkflat" || exit 1
"$mm" -t darkflat -y 2027 -o "$lib/DarkFlatsLibrary/2027" --headless >/dev/null 2>&1
cd "$ses/flats" || exit 1
check "flat from flats/, dark flat"    0 "master dark flat: .*MasterDarkFlat_2027" -- "${flatenv[@]}"
assert "master flat in session masters/" "master flat missing" \
  has "$ses/masters/MasterFlat_FILTER_ircut_20261208.xisf" "'Master Flat'"
assert "work folder removed" "work folder left behind" no_work_folder "$ses/masters"
cd "$old" || exit 1
check "older data/ layout, bias fallback" 0 "FALLING BACK" -- env PI_LIBRARY_ROOT="$work/emptylib" "$mm" --headless
assert "master flat in data/masters/" "data/masters flat missing" test -f "$old/data/masters/MasterFlat_FILTER_duo_20261207.xisf"
loose=$work/loose
gen "$loose" 8 --type Flat --level 30000 --filter duo
cp "$old/data/masters"/MasterBias_* "$loose/"
cd "$loose" || exit 1
check "flats outside a session"         0 "Saved: .*/loose/MasterFlat_FILTER_duo_20261209" -- env PI_LIBRARY_ROOT="$work/emptylib" "$mm" --headless
check "rerun ignores masters as subs"   2 "already exists"      -- env PI_LIBRARY_ROOT="$work/emptylib" "$mm" --headless

gen "$work/leak" 10 --level 4000
cd "$work/leak" || exit 1
check "light leak is flagged"          0 "far from the expected" -- "$mm" -t darkflat -y 2027 -o "$work/out-leak" --headless
cd "$work/darkflat" || exit 1
check "good dark flat passes"          0 "Check: +OK"          -- "$mm" -t darkflat -y 2027 -o "$work/out-ok" --headless
check "no-check skips it"              0 "Saved:"              -- "$mm" -t darkflat -y 2028 -o "$work/out-ok" --headless --no-check
check "compared with library master"   0 "compared with MasterDarkFlat_2027" -- env PI_LIBRARY_ROOT="$lib" "$mm" -t darkflat -y 2028 -o "$work/out-cmp" --headless
gen "$work/T-z-sess-20261206/flats" 8 --type Flat --level 6000 --filter duo
mkdir -p "$work/T-z-sess-20261206/masters"; cp "$old/data/masters"/MasterBias_* "$work/T-z-sess-20261206/masters/"
cd "$work/T-z-sess-20261206" || exit 1
check "dim flat is flagged"            0 "underexposed"        -- env PI_LIBRARY_ROOT="$work/emptylib" "$mm" --headless

cd "$work/darkflat" || exit 1
# util-linux "script" gives the command a terminal, so the progress bar should appear.
check "progress bar on a terminal"     0 "100%"                -- env TERM=xterm script -qec "'$mm' -t darkflat -y 2027 -o '$work/out-tty' --headless" /dev/null
out=$(TERM=xterm "$mm" -t darkflat -y 2027 -o "$work/out-pipe" --headless 2>&1)
assert "no escape codes when captured" "escape codes in captured output" test "${out//$'\e'/}" = "$out"

pr=$here/../bin/pi-run.sh
echo 'var x = 1;'               > "$work/good.js"
echo 'throw new Error("boom");' > "$work/throws.js"
echo 'var = ;'                  > "$work/syntax.js"
cat > "$work/writes.js" <<JS
var f = new File; f.createForWriting("$work/res.txt"); f.outTextLn("written"); f.close();
JS
check "pi-run: good script"            0 ""                    -- "$pr" --headless "$work/good.js"
check "pi-run: result file"            0 "written"             -- "$pr" --headless "$work/writes.js" "$work/res.txt"
check "pi-run: script throws"          2 "script failed.*boom" -- "$pr" --headless "$work/throws.js"
check "pi-run: throws, result wanted"  2 "script failed.*boom" -- "$pr" --headless "$work/throws.js" "$work/res2.txt"
check "pi-run: syntax error"           2 "script failed"       -- "$pr" --headless "$work/syntax.js"

echo; echo "$pass passed, $fail failed"
((fail == 0))
