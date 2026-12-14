#!/usr/bin/env bash
# run-tests.sh — end-to-end tests for bin/pi-make-master.sh (on synthetic subs), pi-run.sh,
# pi-subframes.sh and pi-wbpp.sh (on synthetic sessions).
# Needs PixInsight (runs it headless) and python3. Takes a couple of minutes.
# Usage: tests/run-tests.sh

set -uo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd -P) || exit 1
mm=$here/../bin/pi-make-master.sh
work=$(mktemp -d "${TMPDIR:-/tmp}/pis-tests.XXXXXX")
trap 'rm -rf "$work"' EXIT
export PIS_CONFIG=/nonexistent          # ignore the user's config
unset PI_LIBRARY_ROOT PI_BIAS_LIBRARY PI_DARK_LIBRARY PI_DARKFLAT_LIBRARY PI_WBPP_ICONS \
  PI_SITE_MIDNIGHT PI_WORK_DIR
export PI_TIMINGS=$work/timings.json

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

# --- pi-subframes.sh and pi-wbpp.sh -------------------------------------------
sf=$here/../bin/pi-subframes.sh
wb=$here/../bin/pi-wbpp.sh
proj=$work/P
broad=$proj/T-ircut-sess-20261209      # frame 3 cloudy, 5 trailed, 7 bright sky
narrow=$proj/T-duo-sess-20261208       # 4 FITS and 2 header-only XISF lights, with a bias
fitsm=$work/T-duo-sess-20261207        # masters left as FITS
mixed=$work/T-duo-sess-20261206        # two exposures
bare=$work/T-duo-sess-20261205         # no optics or site in the headers
sess() { python3 -I "$here/make-synthetic-session.py" "$@"; }
sess "$broad" ircut 10 --exposure 20 --cloudy 3 --trailed 5 --bright 7
sess "$narrow" duo 4 --bias --xisf-headers 2
sess "$fitsm" duo 3
sess "$mixed" duo 2
sess "$mixed" duo 1 --exposure 60
sess "$bare" duo 2 --bare
# ImageCalibration only takes XISF masters, so PixInsight converts them.
cat >"$work/to-xisf.js" <<JS
#engine v8
["$broad/masters", "$narrow/masters", "$mixed/masters", "$bare/masters"].forEach(function (d) {
   var ff = new FileFind, names = [];
   if (ff.begin(d + "/*.fit")) do names.push(ff.name); while (ff.next());
   names.forEach(function (n) {
      var w = ImageWindow.open(d + "/" + n)[0];
      if (!w.saveAs(d + "/" + File.extractName(n) + ".xisf", false, false, false, false))
         throw new Error("not saved: " + n);
      w.forceClose();
      File.remove(d + "/" + n);
   });
});
JS
"$pr" --headless "$work/to-xisf.js" >/dev/null 2>&1 || bad "converting the test masters to XISF"
sfenv=(env PI_PROGRESS=0 "$sf")

cd "$broad" || exit 1
check "subframes: broadband formula"    0 "^Approval: .*&& Median < 1\.5\*MedianMedian$" -- "${sfenv[@]}" -f ircut -n
check "subframes: no bias is fine"      0 "master bias: none"   -- "${sfenv[@]}" -f ircut -n
check "subframes: -a sets the formula"  0 "^Approval: Stars > 10$" -- "${sfenv[@]}" -f ircut -a 'Stars > 10' -n
check "subframes: settings from headers" 0 '0\.9634"/px, gain 1\.0056 e-/ADU, 16-bit, local midnight 5 UTC' -- "${sfenv[@]}" -f ircut -n
check "subframes: options override"     0 '2\.0000"/px, gain 0\.5000 e-/ADU, 14-bit, local midnight 3 UTC' \
  -- "${sfenv[@]}" -f ircut --scale 2 --gain 0.5 --bits 14 --midnight 3 -n
check "subframes: bits must be real"    1 "must be 8, 10, 12, 14 or 16" -- "${sfenv[@]}" -f ircut --bits 13 -n
cd "$narrow" || exit 1
check "subframes: narrowband formula"   0 "^Approval: Eccentricity < 0\.9 && Stars > 0\.5\*StarsMedian$" -- "${sfenv[@]}" -f duo -n
check "subframes: fit and xisf by default" 0 "^6 light frames"  -- "${sfenv[@]}" -f duo -n
check "subframes: -x xisf"              0 "^2 light frames"     -- "${sfenv[@]}" -f duo -x xisf -n
check "subframes: -x fit"               0 "^4 light frames"     -- "${sfenv[@]}" -f duo -x fit -n
check "subframes: bias, dark by exposure, flat by filter" 0 \
  "master bias: MasterBias.*master dark: MasterDark_2027_533MC_gain100_300s_-20C\.xisf.*master flat: MasterFlat_FILTER_duo" \
  -- bash -c '"$@" 2>&1 | tr "\n" " "' _ "${sfenv[@]}" -f duo -n
cd "$proj" || exit 1
check "subframes: project skips sessions" 0 "T-ircut-sess-20261209.*no light frames with filter duo: skipped" \
  -- bash -c '"$@" 2>&1 | tr "\n" " "' _ "${sfenv[@]}" -f duo -n
cd "$bare" || exit 1
check "subframes: nominal settings"     0 '1\.0000"/px, gain 1\.0000 e-/ADU, 16-bit, local midnight 0 UTC' -- "${sfenv[@]}" -f duo -n
check "subframes: notes the nominal ones" 0 "note: no XPIXSZ and FOCALLEN.*note: no EGAIN.*note: no SITELONG" \
  -- bash -c '"$@" 2>&1 | tr "\n" " "' _ "${sfenv[@]}" -f duo -n
cd "$fitsm" || exit 1
check "subframes: FITS masters refused" 1 "must be XISF"        -- "${sfenv[@]}" -f duo -n
cd "$mixed" || exit 1
check "subframes: mixed exposures"      1 "more than one exposure" -- "${sfenv[@]}" -f duo -n
rm "$mixed"/lights/Light_T_60s_* "$mixed"/masters/MasterDark_*300s*   # one exposure, no dark for it
check "subframes: missing dark"         1 "no 300s master dark" -- "${sfenv[@]}" -f duo -n

cd "$broad" || exit 1
mkdir -p results/.sfs-work
check "subframes: refuses a busy work folder" 1 "work folder exists" -- "${sfenv[@]}" -f ircut
assert "busy work folder left alone" "busy work folder deleted" test -d results/.sfs-work
rmdir results/.sfs-work
check "subframes: real run"             0 "Measured 10, rejected 3" -- "${sfenv[@]}" -f ircut
list=$broad/analysis/rejected_ircut.txt
rejected_ok() {
  grep -q "^lights/.*_0003\.fit  # Stars > 0\.5\*StarsMedian" "$list" &&
    grep -q "^lights/.*_0005\.fit  # .*Eccentricity < 0\.9" "$list" &&
    grep -q "^lights/.*_0007\.fit  # Median < 1\.5\*MedianMedian" "$list" &&
    (($(grep -vc '^#' "$list") == 3))
}
assert "cloudy, trailed, bright rejected" "wrong rejection list" rejected_ok
# shellcheck disable=SC2016 # expanded by the inner bash
assert "measurements CSV written" "no measurements CSV" \
  bash -c 'grep -q "^Index,Approved,Locked,File,Weight" "$1"/analysis/subframes_ircut_*.csv' _ "$broad"
assert "subframes work folder removed" "subframes work folder left behind" test ! -e results/.sfs-work
# shellcheck disable=SC2016
assert "raw lights untouched" "raw lights changed" bash -c '(($(ls "$1"/lights | wc -l) == 10))' _ "$broad"

check "wbpp: rejected frames left out"  0 "not loading 3 frames rejected.*light +20s +7 file" \
  -- bash -c '"$@" 2>&1 | tr "\n" " "' _ "$wb" -n
check "wbpp: --no-reject loads them"    0 "light +20s +10 file" -- "$wb" -n --no-reject
sed -i '/_0005\.fit/d' "$list"
check "wbpp: edited list restores a frame" 0 "not loading 2 frames rejected" -- "$wb" -n
check "wbpp: CC icon from the repository" 0 "CC: CC"            -- "$wb" -n
check "wbpp: estimate from the seed"    0 "Estimated time: .*seed values" -- "$wb" -n
check "wbpp: estimate by step"          0 "Drizzle integration +[0-9]+ s" -- "$wb" -n -v

# --- timing model (on a trimmed log of a real run: 241 frames of 9 MP, 2 masters) ---------
tm=$here/../lib/wbpp-timings.py
sample=$here/wbpp-sample.log
step() {  # step MODEL STEP: print the step's value
  python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["steps"][sys.argv[2]]["value"])' "$@"
}
# shellcheck disable=SC2016
check "timings: parse a WBPP log"       0 '"local_normalization": \{\s*"seconds": 138' \
  -- bash -c 'python3 -I "$1" parse "$2" | tr -d "\n"' _ "$tm" "$sample"
# shellcheck disable=SC2016
check "timings: the LN reference holds its integrations" 0 '"ln_reference": \{\s*"seconds": 45' \
  -- bash -c 'python3 -I "$1" parse "$2" | tr -d "\n"' _ "$tm" "$sample"
# shellcheck disable=SC2016
check "timings: unfinished log refused" 2 "did not finish" \
  -- bash -c 'head -n 50 "$2" >"$3" && python3 -I "$1" parse "$3"' _ "$tm" "$sample" "$work/cut.log"
m1=$work/model1.json
check "timings: learn"                  0 "learned from this run" -- "$wb" --learn "$sample"
PI_TIMINGS=$m1 "$wb" --learn "$sample" 2>/dev/null
# first sample replaces the seed: 138 s / 241 frames (9.05 MP) = 0.5696
assert "timings: first run replaces the seed" "timings: first run" test "$(step "$m1" local_normalization)" = 0.5696
# the per-run overhead needs the wall time; from a log alone the seed stays
assert "timings: per-run seed kept without --wall" "timings: per-run" test "$(step "$m1" per_run)" = 30
# a second run 20% slower moves the model 30% of the way: 0.5696 + 0.3 * 0.1139 = 0.6038
python3 -I - "$sample" "$work/slow.log" <<'PY'
import re, sys, datetime
lines = open(sys.argv[1]).read().splitlines()
t0 = None
out = []
for l in lines:
    m = re.match(r"\[(.{19})\](.*)", l)
    t = datetime.datetime.strptime(m.group(1), "%Y-%m-%d %H:%M:%S")
    t0 = t0 or t
    t = t0 + (t - t0) * 1.2
    body = m.group(2).replace("11:58.96", "14:22.75")
    out.append("[" + t.strftime("%Y-%m-%d %H:%M:%S") + "]" + body)
open(sys.argv[2], "w").write("\n".join(out) + "\n")
PY
PI_TIMINGS=$m1 python3 -I "$tm" learn "$m1" "$work/slow.log" --wall 900 2>/dev/null
v=$(step "$m1" local_normalization)
assert "timings: EWMA update ($v)" "timings: EWMA update ($v, wanted about 0.60)" \
  python3 -c 'import sys; sys.exit(not 0.59 < float(sys.argv[1]) < 0.62)' "$v"
assert "timings: per-run learned from --wall" "timings: per-run not learned" \
  test "$(step "$m1" per_run)" != 30
# a run three times slower (a machine that slept) is not learned
python3 -I - "$sample" "$work/sleep.log" <<'PY'
import re, sys, datetime
lines = open(sys.argv[1]).read().splitlines()
t0 = None
out = []
for l in lines:
    m = re.match(r"\[(.{19})\](.*)", l)
    t = datetime.datetime.strptime(m.group(1), "%Y-%m-%d %H:%M:%S")
    t0 = t0 or t
    out.append("[" + (t0 + (t - t0) * 4).strftime("%Y-%m-%d %H:%M:%S") + "]" + m.group(2))
open(sys.argv[2], "w").write("\n".join(out) + "\n")
PY
check "timings: far-off run not learned" 0 "not learned, the run took" \
  -- python3 -I "$tm" learn "$m1" "$work/sleep.log"
assert "timings: model unchanged by it" "timings: model changed by a far-off run" test "$(step "$m1" local_normalization)" = "$v"
# a new PixInsight version learns faster
sed 's/PixInsight Core 1.9.6/PixInsight Core 1.9.7/' "$work/sleep.log" >"$work/newpi.log"
check "timings: version change noticed" 0 "1.9.6.*-> PixInsight 1.9.7.*learning faster" \
  -- python3 -I "$tm" learn "$m1" "$work/newpi.log"
# a step WBPP took from its execution cache is not learned
awk '{print} /Begin cosmetic/ && !d++ {print "[2026-12-14 11:16:20] Cosmetic Correction: all 73 files are cached, execution is skipped."}' \
  "$sample" >"$work/cached.log"
check "timings: cached step not learned" 0 "execution cache not learned: Cosmetic correction" \
  -- python3 -I "$tm" learn "$m1" "$work/cached.log"
# shellcheck disable=SC2016
check "timings: failed run not learned" 0 "did not succeed" \
  -- bash -c 'echo "{\"ok\": false}" >"$3" && python3 -I "$1" learn "$2" "$4" --result "$3"' _ "$tm" "$m1" "$work/r.json" "$sample"

echo; echo "$pass passed, $fail failed"
((fail == 0))
