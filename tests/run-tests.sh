#!/usr/bin/env bash
# run-tests.sh — end-to-end tests for bin/pi-make-master.sh (on synthetic subs), pi-run.sh,
# pi-reject-subframes.sh and pi-wbpp.sh (on synthetic sessions), pi-archive.sh and
# pi-restore-archive.sh (on a synthetic project), pi-new-session.sh and pi-live-copy.sh (on a
# fake dark library and ASIAIR share), and pyx's parts that need no browser
# (tests/gui-tests.py).
# Needs PixInsight (runs it headless) and python3. Takes a couple of minutes.
# Usage: tests/run-tests.sh

set -uo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd -P) || exit 1
mm=$here/../bin/pi-make-master.sh
work=$(mktemp -d "${TMPDIR:-/tmp}/pis-tests.XXXXXX")
trap 'rm -rf "$work"' EXIT
export PIS_CONFIG=/nonexistent          # ignore the user's config
unset PI_LIBRARY_ROOT PI_BIAS_LIBRARY PI_DARK_LIBRARY PI_DARKFLAT_LIBRARY PI_WBPP_ICONS \
  PI_SITE_MIDNIGHT PI_WORK_DIR PI_ARCHIVE_DIR PI_TARGETS_DIR PI_ASIAIR_DIR PI_ASIAIR_URL PI_LIVE_STACK_DIR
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

# Every script is one { ... } block that ends in exit, so bash reads it all before running any
# of it: a script edited while it runs (a long WBPP run, a night of live copying) can't then
# run a mangled line.
for f in "$here"/../bin/*.sh "$here"/../bin/pyx; do
  n=${f##*/}
  if awk 'NR == 1 { next } /^\{( |$)/ { found = 1; exit } /^[^#]/ { exit } END { exit !found }' "$f" \
     && [[ $(tail -n 2 "$f") =~ ^(exit|exec)[^$'\n']*$'\n'\}$ ]]; then
    ok "$n is read in full before it runs"
  else
    bad "$n must open with { before its first command and end with exit and }"
  fi
done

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

# --- pi-reject-subframes.sh and pi-wbpp.sh -------------------------------------------
sf=$here/../bin/pi-reject-subframes.sh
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
check "subframes: auto, each session's filter" 0 \
  "T-duo-sess-20261208 Filter: duo \(from the session name\).*T-ircut-sess-20261209 Filter: ircut \(from the session name\).*Median < 1\.5\*MedianMedian" \
  -- bash -c '"$@" 2>&1 | tr "\n" " "' _ "${sfenv[@]}" -f auto -n
mkdir -p "$work/plain" && cp -r "$narrow/lights" "$narrow/masters" "$work/plain/"
check "subframes: auto from the FILTER keyword" 0 "Filter: duo \(from the first light frame's FILTER\)" \
  -- "${sfenv[@]}" -f auto -n "$work/plain"
rm -rf "$work/plain"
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
rmdir results/.sfs-work results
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
assert "subframes leaves no empty results/" "subframes left an empty results/" test ! -e results
# shellcheck disable=SC2016
assert "raw lights untouched" "raw lights changed" bash -c '(($(ls "$1"/lights | wc -l) == 10))' _ "$broad"

check "wbpp: rejected frames left out"  0 "not loading 3 frames rejected.*light +20s +7 file" \
  -- bash -c '"$@" 2>&1 | tr "\n" " "' _ "$wb" -n
check "wbpp: --no-reject loads them"    0 "light +20s +10 file" -- "$wb" -n --no-reject
# a project: the processed images at its top level are not frames
cp "$narrow"/masters/MasterFlat*.xisf "$proj/final.xisf"
mkdir -p "$proj/extras" && cp "$proj/final.xisf" "$proj/extras/stars.xisf"
# shellcheck disable=SC2016
check "wbpp: project skips top-level images" 0 "not loading 2 image\(s\) outside the session folders: +extras/stars\.xisf +final\.xisf" \
  -- bash -c 'cd "$1" && "$2" -n 2>&1 | tr "\n" " "' _ "$proj" "$wb"
rm -r "$proj/final.xisf" "$proj/extras"
sed -i '/_0005\.fit/d' "$list"
check "wbpp: edited list restores a frame" 0 "not loading 2 frames rejected" -- "$wb" -n
check "wbpp: CC icon from the repository" 0 "CC: CC"            -- "$wb" -n
check "wbpp: no --output (always results/)" 1 "unknown option: --output" -- "$wb" -n --output "$work/elsewhere"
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

# --- pi-archive.sh ---------------------------------------------------------------
ar=$here/../bin/pi-archive.sh
export PI_ARCHIVE_CATALOG=$work/catalog
unset PI_BACKUP_DIR PI_B2_REMOTE
proj=$work/arch-src/M99-Test
mkdir -p "$proj"/M99-duo-sess-20261201/{lights,results} "$proj"/M99-ircut-sess-20261202/lights
seq 100000 >"$proj"/M99-duo-sess-20261201/lights/a.fit
seq 200000 >"$proj"/M99-ircut-sess-20261202/lights/b.fit
seq 50000 >"$proj/master.xisf"
seq 60000 >"$proj/final.XISF"
for f in history.xpsm final.jpg "final annotated.jpeg" processing-history.md other.pdf; do echo x >"$proj/$f"; done
arch=$work/arch-dest
copy=$arch/M99-Test
run() { "$@" 2>&1 | tr "\n" " "; return "${PIPESTATUS[0]}"; }    # output on one line
check "archive: dry run passes checks"   0 "Checks: OK"            -- "$ar" -n -o "$arch" "$proj"
check "archive: no work folder"          1 "no folder for the work copy"        -- "$ar" "$proj"
check "archive: dest inside project"     1 "can't be inside"       -- "$ar" -o "$proj/sub" "$proj"
check "archive: project required"        1 "give one project folder" -- "$ar" -o "$arch"
check "archive: session refused"         1 "a session, not a project" -- "$ar" -o "$arch" "$proj/M99-duo-sess-20261201"
check "archive: non-project refused"     1 "no session folders"    -- "$ar" -o "$arch" "$work/arch-src"
check "archive: --bu needs PI_BACKUP_DIR" 1 "set PI_BACKUP_DIR"    -- "$ar" --bu -o "$arch" "$proj"
check "archive: --b2 needs PI_B2_REMOTE"  1 "set PI_B2_REMOTE"     -- "$ar" --b2 -o "$arch" "$proj"
check "archive: compresses and verifies" 0 "Work copy done.*Verified: all 9 items" -- run "$ar" -o "$arch" "$proj"
for f in M99-duo-sess-20261201.7z M99-ircut-sess-20261202.7z master.xisf.7z final.XISF.7z \
         history.xpsm final.jpg "final annotated.jpeg" processing-history.md other.pdf archive.json; do
  assert "archive: $f made" "archive: $f missing" test -f "$copy/$f"
done
# shellcheck disable=SC2016
assert "archive: no .part left" "archive: .part file left" bash -c '! compgen -G "$1/*.part" >/dev/null' _ "$copy"
assert "archive: original untouched" "archive: original changed" test -f "$proj/master.xisf"
mkdir -p "$work/arch-x"
# shellcheck disable=SC2016
assert "archive: session restores intact" "archive: restored session differs" bash -c \
  'cd "$1" && 7z x -bso0 -bsp0 "$2" && cmp -s M99-ircut-sess-20261202/lights/b.fit "$3"' \
  _ "$work/arch-x" "$copy/M99-ircut-sess-20261202.7z" "$proj/M99-ircut-sess-20261202/lights/b.fit"
assert "archive: catalog copy written" "archive: no catalog copy" cmp -s "$copy/archive.json" "$PI_ARCHIVE_CATALOG/M99-Test.json"
# shellcheck disable=SC2016
assert "archive: manifest lists files and CRCs" "archive: manifest incomplete" python3 -I -c '
import json, sys
m = json.load(open(sys.argv[1]))
i = {x["name"]: x for x in m["items"]}
f = i["M99-ircut-sess-20261202"]["files"]
assert m["project"] == "M99-Test" and len(m["items"]) == 9 and m["verifications"][-1]["ok"]
assert f == [{"path": "M99-ircut-sess-20261202/lights/b.fit", "size": 1288895, "crc32": f[0]["crc32"]}]
assert i["processing-history.md"]["kind"] == "copy" and len(i["processing-history.md"]["sha256"]) == 64' "$copy/archive.json"
digest() { python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["digest"])' "$copy/archive.json"; }
# shellcheck disable=SC2016
assert "archive: digest is the documented sha256sum" "archive: digest differs from sha256sum" bash -c \
  'cd "$1" && test "$(ls -A | grep -vx archive.json | LC_ALL=C sort | xargs -d "\n" sha256sum | sha256sum | cut -d" " -f1)" = "$2"' \
  _ "$copy" "$(digest)"
check "archive: rerun knows it is done"  0 "Already compressed.*\(verified\)" -- "$ar" -o "$arch" "$proj"
check "archive: --verify alone"          0 "Verified: all 9 items" -- "$ar" --verify -o "$arch" "$proj"

# a change in the project: --verify catches it, a rerun remakes only that item
d1=$(digest)
echo changed >>"$proj/M99-ircut-sess-20261202/lights/b.fit"
check "archive: changed source caught"   4 "size differs.*b\.fit" -- "$ar" --verify -o "$arch" "$proj"
touch "$proj/M99-duo-sess-20261201/lights/new.fit" "$proj/late.txt"
check "archive: added file caught"       4 "in the project, not in the archive: M99-duo-sess-20261201/lights/new.fit" -- "$ar" --verify -o "$arch" "$proj"
check "archive: added top item caught"   4 "MISSING +late\.txt"   -- "$ar" --verify -o "$arch" "$proj"
rm "$proj/other.pdf"
check "archive: rerun remakes changed only" 0 "kept +final\.XISF.*compress \(changed\) +M99-duo.*compress \(changed\) +M99-ircut.*copy +late\.txt.*remove \(gone\) +other\.pdf.*Verified: all 9 items" \
  -- run "$ar" -o "$arch" "$proj"
assert "archive: gone item removed" "archive: gone item left in the copy" test ! -e "$copy/other.pdf"
assert "archive: digest changed" "archive: digest unchanged" test "$(digest)" != "$d1"
rm "$proj/late.txt" "$proj/M99-duo-sess-20261201/lights/new.fit"
check "archive: rerun after removal"     0 "remove \(gone\) +late\.txt.*Verified: all 8 items" -- run "$ar" -o "$arch" "$proj"

# damage in the archive copy: caught, and remade once its file is deleted
printf 'X' | dd of="$copy/master.xisf.7z" bs=1 seek=100 conv=notrunc status=none
check "archive: damaged 7z caught"       4 "master\.xisf\.7z.*SHA-256 differs" -- run "$ar" --verify -o "$arch" "$proj"
check "archive: damaged copy not trusted" 4 "master\.xisf\.7z.*SHA-256 differs" -- run "$ar" -o "$arch" "$proj"
rm "$copy/master.xisf.7z"
check "archive: damaged item remade"     0 "compress +master\.xisf.*Verified" -- run "$ar" -o "$arch" "$proj"
# a run that was stopped before the manifest was written keeps the finished 7z files
mv "$copy/archive.json" "$work/manifest.bak"
check "archive: stopped run resumed"     0 "kept +M99-ircut-sess-20261202\.7z \(from a run that was stopped\).*Verified" -- run "$ar" -o "$arch" "$proj"

# --bu
bu=$work/backup
mkdir -p "$bu/M99-Test"
echo old >"$bu/M99-Test/old.7z"
check "archive: work copy in backup refused" 1 "backup folder itself" -- env PI_BACKUP_DIR="$bu" "$ar" -n --bu -o "$bu" "$proj"
check "archive: --bu refuses a foreign folder" 5 "did not make it" -- env PI_BACKUP_DIR="$bu" "$ar" --bu -o "$arch" "$proj"
rm -r "$bu/M99-Test"
check "archive: --bu not mounted"        1 "is the backup drive plugged in" -- env PI_BACKUP_DIR="$work/nodrive" "$ar" --bu --keep -o "$arch" "$proj"
# shellcheck disable=SC2016
check "archive: --no-verify blocks --bu"  5 "only a verified" -- bash -c 'echo y >>"$1/processing-history.md" && env PI_BACKUP_DIR="$2" "$3" --bu --no-verify -o "$4" "$5"' _ "$proj" "$bu" "$ar" "$arch" "$proj"
check "archive: --bu copies and checks"  0 "Backup drive: copied and checked" -- env PI_BACKUP_DIR="$bu" "$ar" --bu --keep -o "$arch" "$proj"
# shellcheck disable=SC2016
assert "archive: backup holds the copy" "archive: backup differs" bash -c \
  'diff -r -x archive.json "$1" "$2" && grep -q "\"to\": \"backup\"" "$2/archive.json"' _ "$copy" "$bu/M99-Test"
check "archive: --bu again skipped"      0 "already there"         -- env PI_BACKUP_DIR="$bu" "$ar" --bu --keep -o "$arch" "$proj"
# a backup file damaged with its size and time kept: rsync skips it, the check catches it,
# the second pass (by contents) copies it again
printf 'X' | dd of="$bu/M99-Test/final.XISF.7z" bs=1 seek=100 conv=notrunc status=none
touch -r "$copy/final.XISF.7z" "$bu/M99-Test/final.XISF.7z"
echo z >>"$proj/processing-history.md"
check "archive: damaged backup recopied" 0 "DIFFERS +final\.XISF\.7z.*Copying again.*copied and checked" \
  -- run env PI_BACKUP_DIR="$bu" "$ar" --bu --keep -o "$arch" "$proj"

# --b2, with a local folder standing in for the bucket
b2=$work/fake-b2
mkdir -p "$b2/M99-Test" && echo old >"$b2/M99-Test/x"
check "archive: --b2 refuses a foreign folder" 5 "did not make it" -- env PI_B2_REMOTE="$b2" "$ar" --b2 --keep -o "$arch" "$proj"
rm -r "$b2/M99-Test"
check "archive: --bu --b2 together"      0 "already there.*uploaded and checked" -- run env PI_BACKUP_DIR="$bu" PI_B2_REMOTE="$b2" "$ar" --bu --b2 --keep -o "$arch" "$proj"
# shellcheck disable=SC2016
assert "archive: B2 holds the copy" "archive: B2 copy differs" bash -c \
  'diff -r "$1" "$2" && diff "$1/archive.json" "$3/archive.json" && grep -q "\"to\": \"b2\"" "$2/archive.json"' _ "$copy" "$b2/M99-Test" "$bu/M99-Test"
check "archive: --b2 again skipped"      0 "B2: this archive is already there" -- env PI_B2_REMOTE="$b2" "$ar" --b2 --keep -o "$arch" "$proj"
assert "archive: --keep keeps the work copy" "archive: work copy deleted despite --keep" test -f "$copy/archive.json"

# an update of both copies stopped part way (rsync and "rclone copy" fail): the old manifests
# are set aside as archive.json.updating, so neither copy looks complete; the next run finishes
fakebin=$work/fakebin
mkdir -p "$fakebin"
printf '#!/bin/sh\nexit 1\n' >"$fakebin/rsync"
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1" = copy ] && exit 1\nexec %q "$@"\n' "$(command -v rclone)" >"$fakebin/rclone"
chmod +x "$fakebin/rsync" "$fakebin/rclone"
echo w >>"$proj/processing-history.md"
check "archive: stopped update fails"    5 "backup copy failed.*upload failed" \
  -- run env PATH="$fakebin:$PATH" PI_BACKUP_DIR="$bu" PI_B2_REMOTE="$b2" "$ar" --bu --b2 --keep -o "$arch" "$proj"
# shellcheck disable=SC2016
assert "archive: stopped update marked" "archive: stopped update looks complete" bash -c \
  'for d; do test ! -e "$d/archive.json" && test -f "$d/archive.json.updating" || exit 1; done' _ "$bu/M99-Test" "$b2/M99-Test"
check "archive: stopped update finished" 0 "Backup drive: copied and checked.*B2: uploaded and checked" \
  -- run env PI_BACKUP_DIR="$bu" PI_B2_REMOTE="$b2" "$ar" --bu --b2 --keep -o "$arch" "$proj"
# shellcheck disable=SC2016
assert "archive: update marker gone" "archive: update marker left" bash -c \
  'for d; do test -f "$d/archive.json" && test ! -e "$d/archive.json.updating" || exit 1; done' _ "$bu/M99-Test" "$b2/M99-Test"
# shellcheck disable=SC2016
assert "archive: updated copies match" "archive: updated copies differ" bash -c \
  'diff -r "$1" "$2" && diff -r "$1" "$3"' _ "$copy" "$b2/M99-Test" "$bu/M99-Test"

# one run at a time per project name: a second run stops while the lock is held; a dry run goes on
export XDG_RUNTIME_DIR=$work/run
mkdir -p "$XDG_RUNTIME_DIR"
lockf=$XDG_RUNTIME_DIR/pi-archive-$(printf '%s' M99-Test | sha256sum | cut -c1-16).lock
check "archive: second run refused"      1 "another pi-archive.sh or pi-restore-archive.sh run for project M99-Test" \
  -- flock "$lockf" "$ar" -o "$arch" "$proj"
check "archive: --verify refused too"    1 "another pi-archive.sh or pi-restore-archive.sh run" -- flock "$lockf" "$ar" --verify -o "$arch" "$proj"
check "archive: dry run takes no lock"   0 "Already compressed"    -- flock "$lockf" "$ar" -n -o "$arch" "$proj"
check "archive: lock let go at exit"     0 "Verified: all"         -- "$ar" --verify -o "$arch" "$proj"

# --- pi-restore-archive.sh --------------------------------------------------------
rs=$here/../bin/pi-restore-archive.sh
export PI_ARCHIVE_DIR=$arch PI_BACKUP_DIR=$bu PI_B2_REMOTE=$b2
rd=$work/restore
mkdir -p "$rd"/{a,b,c,d,e,f}
check "restore: dry run lists, writes nothing" 0 "restore +M99-duo-sess-20261201.*Restored size" -- run "$rs" -n M99-Test "$rd/a"
assert "restore: dry run wrote nothing" "restore: dry run wrote something" test ! -e "$rd/a/M99-Test"
check "restore: name, not a path"        1 "not a path"            -- "$rs" "$proj" "$rd/a"
check "restore: no such copy"            1 "no archive copy of M99-Nope" -- "$rs" M99-Nope "$rd/a"
check "restore: all from the backup drive" 0 "Catalog: +the same archive copy.*Restored: 8 item\(s\), each checked" -- run "$rs" M99-Test "$rd/a"
assert "restore: restored as the project" "restore: restored differs from the project" diff -r "$proj" "$rd/a/M99-Test"
assert "restore: no work folder left" "restore: work folder left" test ! -e "$rd/a/M99-Test/.restore-work"
check "restore: never overwrites"        1 "never overwritten.*M99-duo-sess-20261201" -- run "$rs" M99-Test "$rd/a"
check "restore: unknown item"            1 "not in the archive: nope"  -- "$rs" --only nope M99-Test "$rd/b"
check "restore: one session from the work copy" 0 "Restored: 1 item" -- "$rs" --from archive --only M99-ircut-sess-20261202 M99-Test "$rd/b"
# shellcheck disable=SC2016
assert "restore: only that session" "restore: more than that session" bash -c \
  'test "$(ls -A "$1")" = M99-ircut-sess-20261202 && diff -r "$2/M99-ircut-sess-20261202" "$1/M99-ircut-sess-20261202"' _ "$rd/b/M99-Test" "$proj"
check "restore: the rest beside it"      0 "Restored: 2 item" -- "$rs" --from backup --only final.XISF --only processing-history.md M99-Test "$rd/b"
check "restore: all from B2"             0 "Downloading from B2.*Restored: 8 item" -- run "$rs" --from b2 M99-Test "$rd/c"
assert "restore: B2 restore as the project" "restore: B2 restore differs" diff -r "$proj" "$rd/c/M99-Test"
check "restore: --check the backup"      0 "Checked: the copy is whole" -- "$rs" --check --from backup M99-Test "$rd/d"
assert "restore: --check restores nothing" "restore: --check restored something" test ! -e "$rd/d/M99-Test"
check "restore: --check B2"              0 "Checked: the copy is whole" -- "$rs" --check --from b2 M99-Test "$rd/d"
assert "restore: --check B2 leaves nothing" "restore: --check B2 left files" test ! -e "$rd/d/M99-Test"
check "restore: refused while archiving" 1 "another pi-archive.sh or pi-restore-archive.sh run" -- flock "$lockf" "$rs" M99-Test "$rd/d"
# a damaged file on the backup drive: refused, nothing restored
cp -p "$bu/M99-Test/master.xisf.7z" "$work/good.7z"
printf 'X' | dd of="$bu/M99-Test/master.xisf.7z" bs=1 seek=100 conv=notrunc status=none
check "restore: damaged copy refused"    3 "DIFFERS +master\.xisf\.7z.*damaged.*nothing restored" -- run "$rs" --from backup M99-Test "$rd/d"
assert "restore: nothing from a damaged copy" "restore: restored from a damaged copy" test ! -e "$rd/d/M99-Test"
mv "$work/good.7z" "$bu/M99-Test/master.xisf.7z"
# a copy left half updated by a stopped pi-archive.sh run: refused
mv "$bu/M99-Test/archive.json" "$bu/M99-Test/archive.json.updating"
check "restore: half-updated copy refused" 3 "half updated" -- "$rs" --from backup M99-Test "$rd/d"
mv "$bu/M99-Test/archive.json.updating" "$bu/M99-Test/archive.json"
# a copy in a folder of its own, with its manifest changed
alt=$work/alt/M99-Test
mkdir -p "$work/alt" && cp -a "$copy" "$alt"
python3 -I -c 'import json, sys; p = sys.argv[1]; m = json.load(open(p)); m["digest"] = "0" * 64; json.dump(m, open(p, "w"))' "$alt/archive.json"
check "restore: manifest not whole refused" 3 "not whole" -- "$rs" --from "$alt" M99-Test "$rd/e"
cp "$copy/archive.json" "$alt/archive.json"
# a 7z whose files differ from the manifest: that item is left out, the others restored
python3 -I -c '
import json, sys
p = sys.argv[1]; m = json.load(open(p))
i = next(i for i in m["items"] if i["name"] == "M99-duo-sess-20261201")
i["files"][0]["crc32"] = "00000000"
json.dump(m, open(p, "w"))' "$alt/archive.json"
check "restore: item that differs left out" 4 "DIFFERS +M99-duo-sess-20261201.*CRC32.*NOT restored: 1 item" -- run "$rs" --from "$alt" M99-Test "$rd/f"
# shellcheck disable=SC2016
assert "restore: only the good items restored" "restore: the bad item was restored" bash -c \
  'test ! -e "$1/M99-duo-sess-20261201" && test -d "$1/M99-ircut-sess-20261202" && test ! -e "$1/.restore-work"' _ "$rd/f/M99-Test"
unset PI_ARCHIVE_DIR PI_BACKUP_DIR PI_B2_REMOTE

# the work copy deleted once every copy asked for is made; later runs work from the backup
# drive's copy
check "archive: work copy deleted"       0 "already there.*Work copy deleted" -- run env PI_BACKUP_DIR="$bu" "$ar" --bu -o "$arch" "$proj"
assert "archive: work copy gone" "archive: work copy left" test ! -e "$copy"
check "archive: unchanged, from the backup" 0 "Nothing changed since the backup drive's copy.*already there" \
  -- run env PI_BACKUP_DIR="$bu" "$ar" --bu -o "$arch" "$proj"
assert "archive: no work copy made" "archive: a work copy was made" test ! -e "$copy"
check "archive: --verify the backup copy" 0 "Verifying .*/backup/M99-Test.*Verified: all 8 items" \
  -- run env PI_BACKUP_DIR="$bu" "$ar" --verify -o "$arch" "$proj"
b2b=$work/fake-b2-other    # a bucket this archive hasn't gone to yet
check "archive: --b2 from the backup copy" 0 "before uploading.*verified +master\.xisf\.7z.*from .*/backup/M99-Test.*B2: uploaded and checked" \
  -- run env PI_BACKUP_DIR="$bu" PI_B2_REMOTE="$b2b" "$ar" --b2 -o "$arch" "$proj"
# shellcheck disable=SC2016
assert "archive: B2 matches the backup" "archive: B2 differs from the backup" bash -c \
  'diff -r "$1" "$2" && grep -q "fake-b2-other" "$1/archive.json"' _ "$bu/M99-Test" "$b2b/M99-Test"
assert "archive: still no work copy" "archive: a work copy was made" test ! -e "$copy"
# a change: only the changed item goes into the work copy; B2 alone can't take that
echo v >>"$proj/processing-history.md"
check "archive: changed item only"       5 "kept +M99-duo.*copy \(changed\) +processing-history\.md.*Verified: all 8 items.*give --bu too.*Work copy kept" \
  -- run env PI_BACKUP_DIR="$bu" PI_B2_REMOTE="$b2" "$ar" --b2 -o "$arch" "$proj"
assert "archive: work copy holds the change only" "archive: work copy holds more" \
  test "$(find "$copy" -mindepth 1 -printf '%f\n' | LC_ALL=C sort | tr '\n' ' ')" = "archive.json processing-history.md "
check "archive: partial work copy finished" 0 "Backup drive: copied and checked.*B2: uploaded and checked.*Work copy deleted" \
  -- run env PI_BACKUP_DIR="$bu" PI_B2_REMOTE="$b2" "$ar" --bu --b2 -o "$arch" "$proj"
# shellcheck disable=SC2016
assert "archive: both copies brought up to date" "archive: a copy is out of date" bash -c \
  'test ! -e "$4" && diff -r "$1" "$2" && cmp "$3/processing-history.md" "$1/processing-history.md"' \
  _ "$bu/M99-Test" "$b2/M99-Test" "$proj" "$copy"
mkdir -p "$rd/g"
check "restore: default is the backup drive" 0 "Restore from: .*/backup/M99-Test.*Checked: the copy is whole" \
  -- run env PI_BACKUP_DIR="$bu" "$rs" --check M99-Test "$rd/g"

# the checks
echo r >"$proj/M99-duo-sess-20261201/results/r"
check "archive: full results stops"      2 "M99-duo-sess-20261201/results$" -- "$ar" -n -o "$arch" "$proj"
check "archive: names the option"        2 "Fix them, or give --ignore-results to go on" -- "$ar" -n -o "$arch" "$proj"
check "archive: --ignore-results goes on" 0 "WARNING \(going on\): results" -- "$ar" -n --ignore-results -o "$arch" "$proj"
mkdir -p "$proj/M99-ircut-sess-20261202/data/Flats"
check "archive: empty flats folder fine" 0 "WARNING \(going on\): results" -- "$ar" -n --ignore-results -o "$arch" "$proj"
echo f >"$proj/M99-ircut-sess-20261202/data/Flats/f.fit"
check "archive: flats folder stops"      2 "M99-ircut-sess-20261202/data/Flats$" -- "$ar" -n --ignore-results --allow-incomplete -o "$arch" "$proj"
check "archive: no option skips flats"   2 "no option skips them" -- "$ar" -n --ignore-results --allow-incomplete -o "$arch" "$proj"
check "archive: says which option helps" 2 "--ignore-results would skip 1, but no option skips the other 1" -- "$ar" -n -o "$arch" "$proj"
rm -r "$proj/M99-ircut-sess-20261202/data/Flats"
rm "$proj/processing-history.md" "$proj/final.jpg" "$proj/master.xisf" "$proj/history.xpsm"
check "archive: missing files listed"    2 "1 \.xisf.*no \.xpsm.*1 JPEG.*no processing-history\.md" -- run "$ar" -n --ignore-results -o "$arch" "$proj"
check "archive: --allow-incomplete"      0 "WARNING \(going on\): no \.xpsm" -- "$ar" -n --ignore-results --allow-incomplete -o "$arch" "$proj"

# --- pi-process-history.sh (no PixInsight needed: the defaults are already cached) ---------
ph=$here/../bin/pi-process-history.sh hp=$work/hist-proj hd=$work/hist-defaults.json
mkdir -p "$hp"
cat >"$hp/m99.xpsm" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<!--
Generated on 2026-12-16T05:39:57.000Z
PixInsight Core 1.9.6 (x64)
-->
<xpsm version="1.0" xmlns="http://www.pixinsight.com/xpsm">
   <instance class="ProcessContainer" id="m99_processing_instance">
      <instance class="ImageIdentifier" version="256" enabled="true">
         <time start="2026-12-16T02:15:00.000Z" span="0.01"/>
         <parameter id="id" value="results"/>
      </instance>
      <instance class="BlurXTerminator" version="1" enabled="true">
         <time start="2026-12-16T02:20:00.000Z" span="10"/>
         <parameter id="correct_only" value="false"/>
         <parameter id="sharpen_stars" value="0.50"/>
      </instance>
      <instance class="CurvesTransformation" version="256" enabled="true">
         <time start="2026-12-16T03:00:00.000Z" span="0.2"/>
         <table id="K" rows="3">
            <tr><td id="x" value="0.00000"/><td id="y" value="0.00000"/></tr>
            <tr><td id="x" value="0.35900"/><td id="y" value="0.58000"/></tr>
            <tr><td id="x" value="1.00000"/><td id="y" value="1.00000"/></tr>
         </table>
         <parameter id="Kt" value="AkimaSubsplines"/>
         <table id="R" rows="2">
            <tr><td id="x" value="0.00000"/><td id="y" value="0.00000"/></tr>
            <tr><td id="x" value="1.00000"/><td id="y" value="1.00000"/></tr>
         </table>
         <parameter id="Rt" value="AkimaSubsplines"/>
         <mask id="star_mask" inverted="true" deleted="true"/>
      </instance>
      <instance class="Script" version="256" enabled="true">
         <time start="2026-12-16T03:10:00.000Z" span="5"/>
         <parameter id="filePath" value="$PXI_SRCDIR/scripts/AdP/ImageSolver.js"/>
         <table id="parameters" rows="2">
            <tr><td id="id">solver_catalog</td><td id="value">Gaia DR3</td></tr>
            <tr><td id="id">metadata_focal</td><td id="value">806.0</td></tr>
         </table>
      </instance>
   </instance>
   <instance class="PixelMath" id="PixelMath_instance" version="256" enabled="false">
      <parameter id="expression">$T*2</parameter>
      <parameter id="useSingleExpression" value="true"/>
   </instance>
</xpsm>
XML
python3 -I - "$hd" <<'PY'
import json, sys
json.dump({"core": "1.9.6", "classes": {
  "BlurXTerminator": '<instance class="BlurXTerminator" id="B"><parameter id="correct_only" value="true"/><parameter id="sharpen_stars" value="0.50"/></instance>',
  "CurvesTransformation": '<instance class="CurvesTransformation" id="C"><table id="K" rows="2"><tr><td id="x" value="0"/><td id="y" value="0"/></tr><tr><td id="x" value="1"/><td id="y" value="1"/></tr></table><parameter id="Kt" value="AkimaSubsplines"/><table id="R" rows="2"><tr><td id="x" value="0"/><td id="y" value="0"/></tr><tr><td id="x" value="1"/><td id="y" value="1"/></tr></table><parameter id="Rt" value="AkimaSubsplines"/></instance>',
  "PixelMath": '<instance class="PixelMath" id="P"><parameter id="useSingleExpression" value="true"/></instance>'}},
  open(sys.argv[1], "w"))
PY
phe() { env PI_PROCESS_DEFAULTS="$hd" "$ph" "$@"; }
check "history: project required"        1 "give one project folder" -- phe
check "history: no .xpsm"                 2 "no \.xpsm files"   -- phe "$work/arch-src"
check "history: dry run prints"           0 "# Processing history: hist-proj" -- phe -n "$hp"
assert "history: dry run writes nothing" "history: dry run wrote the file" test ! -e "$hp/processing-history.md"
check "history: written"                  0 "Written: .*processing-history\.md" -- phe --headless "$hp"
hcheck() { assert "history: $1" "history: no $1" grep -qE -- "$2" "$hp/processing-history.md"; }
hcheck "section named from container"   '^## 1\. m99_processing$'
# shellcheck disable=SC2016
hcheck "steps in order"                 '^1\. \*\*ImageIdentifier\*\*: image named `results`'
hcheck "script by name, solver summary" '^4\. \*\*ImageSolver \(script\)\*\*: catalogue: Gaia DR3; focal length: 806 mm'
hcheck "only changed settings"          '^2\. \*\*BlurXTerminator\*\*: correct only: off$'
# shellcheck disable=SC2016
hcheck "curve points, identity hidden"  '^3\. \*\*CurvesTransformation\*\* \(mask `star_mask` inverted \(since deleted\)\): RGB/K: 0\.359 → 0\.580$'
# shellcheck disable=SC2016
hcheck "loose icons, disabled, expression" '^1\. \*\*PixelMath\*\* \(disabled\): `\$T\*2`$'
# shellcheck disable=SC2016
assert "history: --no-defaults lists everything" "history: --no-defaults hid settings" bash -c \
  '"$1" -n --no-defaults "$2" 2>/dev/null | grep -q "sharpen stars: 0.50"' _ "$ph" "$hp"

# --- pi-new-session.sh and pi-live-copy.sh (no PixInsight needed) -------------------------
ns=$here/../bin/pi-new-session.sh lc=$here/../bin/pi-live-copy.sh
nl=$work/nslib tg=$work/targets air=$work/air stk=$work/stack
mkdir -p "$nl/DarkLibrary/2026" "$nl/DarkLibrary/2027" "$tg" "$stk"
for f in 2027/MasterDark_2027_533MC_gain100_300s_-20C 2026/MasterDark_2026_533MC_gain100_300s_-20C \
         2027/MasterDark_2027_533MC_gain100_0.5s_-20C 2027/MasterDark_2027_533MC_gain100_60s_-10C \
         2027/MasterDark_2027_294MC_gain120_60s_-10C; do
  echo "$f" >"$nl/DarkLibrary/$f.xisf"
done
nse() { env PI_LIBRARY_ROOT="$nl" PI_TARGETS_DIR="$tg" "$ns" "$@"; }
s1=$tg/M99-Galaxy/M99-ircut-sess-20261208
check "session: dry run"                 0 "would copy dark .*2027_533MC_gain100_300s_-20C" -- nse -n M99-Galaxy ircut -d 20261208 -e 300.0 -T -20
assert "session: dry run makes nothing" "session: dry run made a folder" test ! -e "$tg/M99-Galaxy"
check "session: made, newest dark"       0 "copy dark .*/2027/MasterDark_2027_533MC_gain100_300s_-20C" -- nse M99-Galaxy ircut -d 20261208 -e 300 -T -20
assert "session: folders made" "session: folders missing" test -d "$s1/lights" -a -d "$s1/flats" -a -d "$s1/masters" -a -d "$s1/analysis"
assert "session: dark copied" "session: dark not copied" has "$s1/masters/MasterDark_2027_533MC_gain100_300s_-20C.xisf" 2027
check "session: second dark added"       0 "adding only what's missing" -- nse M99-Galaxy ircut -d 20261208 -e 0.50 -T -20
assert "session: 0.50 is the 0.5s dark" "session: 0.5s dark missing" test -f "$s1/masters/MasterDark_2027_533MC_gain100_0.5s_-20C.xisf"
check "session: two darks match"         1 "more than one master dark" -- nse M99-Galaxy ircut -d 20261208 -e 60 -T -10
check "session: --sensor chooses"        0 "294MC_gain120_60s" -- nse M99-Galaxy ircut -d 20261208 -e 60 -T -10 -s 294MC
check "session: no dark matches"         1 "no master dark for 45s" -- nse M99-Galaxy ircut -d 20261208 -e 45 -T -10
check "session: bad date"                1 "YYYYMMDD" -- nse M99-Galaxy ircut -d 20261308
check "session: exposure needs temp"     1 "both --exposure and --temp" -- nse M99-Galaxy ircut -e 30
check "session: no --object"             1 "unknown option" -- nse -o NGC4254 M99-Galaxy duo -d 20261209
check "session: project must be OBJECT-NAME" 1 "must be OBJECT-NAME" -- nse M99 duo -d 20261209
check "session: path, no targets dir"    0 "make session .*/P/X-proj/X-duo-sess-20261209" -- env PIS_CONFIG=/nonexistent "$ns" "$work/P/X-proj" duo -d 20261209

lights=$air/ASIAIR/Autorun/Light/M99
mkdir -p "$lights" "$air/ASIAIR/Plan/Light"
for i in 1 2 3; do head -c 20000 /dev/urandom >"$lights/Light_M99_300.0s_000$i.fit"; done
touch -d '-5 min' "$lights"/*.fit
head -c 5000 /dev/urandom >"$lights/Light_M99_300.0s_0004.fit"     # still being written
echo jpg >"$lights/thumb.jpg"
lce() { env PI_ASIAIR_DIR="$air" PI_LIVE_STACK_DIR="$stk" "$lc" "$@"; }
check "live: Autorun or Plan required"   1 "--autorun or --plan" -- lce --once "$s1"
check "live: not both"                   1 "not both" -- lce --autorun --plan --once "$s1"
check "live: dry run lists old frames"   0 "3 frame\(s\) would be copied" -- lce --autorun -n "$s1"
assert "live: dry run copies nothing" "live: dry run copied" test -z "$(ls -A "$s1/lights")"
check "live: --once copies whole frames" 0 "1 frame\(s\) still being written" -- lce --autorun --once "$s1"
assert "live: copied to lights/" "live: lights/ wrong" cmp -s "$lights/Light_M99_300.0s_0002.fit" "$s1/lights/Light_M99_300.0s_0002.fit"
assert "live: copied to the stack" "live: stack wrong" test -f "$stk/Light_M99_300.0s_0003.fit"
assert "live: only FITS copied" "live: a JPEG was copied" test ! -e "$s1/lights/thumb.jpg"
assert "live: no .part left" "live: .part left" test -z "$(find "$s1/lights" "$stk" -name '*.part')"
rm "$s1/lights/Light_M99_300.0s_0002.fit"
from_lights() { (cd "$s1/lights" && env PI_ASIAIR_DIR="$air" "$lc" --autorun --once --no-stack); }
check "live: deleted frame not recopied" 0 "^0 frame\(s\) copied" -- from_lights
assert "live: deleted frame stays gone" "live: deleted frame came back" test ! -e "$s1/lights/Light_M99_300.0s_0002.fit"
head -c 5000 /dev/urandom >"$lights/Light_M99_300.0s_0005.fit"     # written while the loop looks
( for _ in 1 2; do sleep 0.7; head -c 3000 /dev/urandom >>"$lights/Light_M99_300.0s_0005.fit"; done ) &
check "live: loop copies once it stops growing" 0 "Light_M99_300.0s_0005.fit" -- lce --autorun -i 1 --until "now + 6 seconds" "$s1"
wait
assert "live: grown frame whole" "live: grown frame differs" cmp -s "$lights/Light_M99_300.0s_0005.fit" "$s1/lights/Light_M99_300.0s_0005.fit"
exec 7>>"$s1/analysis/live-copied.txt"; flock 7
check "live: second run refused"         1 "another pi-live-copy.sh run" -- lce --autorun --once "$s1"
exec 7>&-
check "live: --plan folder"              1 "no such folder on the ASIAIR: .*/Plan/Light/M99" -- lce --plan --once "$s1"
mkdir -p "$air/ASIAIR/Plan/Light/M 99"
check "live: target with a space refused" 1 "saving this target as \"M 99\", not M99" -- lce --plan --once "$s1"
check "live: ... while waiting too"     1 "rename the target in the ASIAIR to M99" -- lce --plan -i 1 --until "now + 3 seconds" "$s1"
rmdir "$air/ASIAIR/Plan/Light/M 99"
check "live: no --object"                1 "unknown option" -- lce --autorun -o M99 --once "$s1"
check "live: --autorun folder"           0 "From: .*/Autorun/Light/M99" -- lce --autorun -n "$s1"
check "live: not a session"              1 "not in a session folder" -- lce --autorun --once "$tg"
check "live: not an ASIAIR share"        1 "not an ASIAIR image share" -- lce --autorun --once -s "$work" "$s1"
check "live: --finish not yet"           1 "not implemented yet" -- "$lc" --finish

# --- pyx (no PixInsight or browser needed) ----------------------------------------
while IFS= read -r line; do
  case $line in
    PASS\ *) ok "${line#PASS  }" ;;
    FAIL\ *) bad "${line#FAIL  }" ;;
    *) echo "      $line" ;;
  esac
done < <(python3 -I "$here/gui-tests.py" "$work/gui" 2>&1)

echo; echo "$pass passed, $fail failed"
((fail == 0))
