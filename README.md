# Pixinsight Scripts

Scripts and external tools to use [PixInsight](https://pixinsight.com/) more effectively.

They drive PixInsight from the command line: a bash wrapper generates a PixInsight JavaScript
(PJSR) job, runs it, and reads the result back. A job goes to your **open PixInsight** if one is
running, so you can watch it work in the Process Console, or to a **hidden (headless) instance**
if not.

## Tools

| Tool | What it does |
|---|---|
| [`bin/pi-make-master.sh`](bin/pi-make-master.sh) | Builds a library master (bias, dark, dark flat) or an imaging session's master flat, and files it under a consistent name. |
| [`bin/pi-compare-rejection.sh`](bin/pi-compare-rejection.sh) | Compares ImageIntegration's pixel-rejection algorithms on your own calibration subs and reports which gives the best master. |
| [`bin/pi-subframes.sh`](bin/pi-subframes.sh) | Calibrates each session's lights into a work folder, measures them with SubframeSelector and lists the clearly bad frames in the session's `analysis/rejected_FILTER.txt`. |
| [`bin/pi-wbpp.sh`](bin/pi-wbpp.sh) | Runs WBPP headless on a session or project, leaving out the rejected frames; WBPP does the weighting. Estimates how long the run will take, and learns from each run. |
| [`bin/pi-run.sh`](bin/pi-run.sh) | Runs any PJSR script in the open or a headless PixInsight, optionally waiting for a result file. |

### pi-make-master.sh

```
cd /path/to/dark-flat-subs
pi-make-master.sh -t darkflat -y 2027          # or -t bias / -t dark; add -n for a dry run
```

- **Naming:** `MasterDarkFlat_2027_533MC_gain100_0.5s_-10C.xisf`, i.e.
  `<Type>_<year>_<sensor>_gain<N>_<exposure>s_<temp>C.xisf`. Bias masters leave out the exposure.
  The year comes from the command line; the rest comes from the FITS/XISF headers (`INSTRUME`,
  `GAIN`, `EXPTIME`, `SET-TEMP`).
- **Checks first:** stops without writing anything if any file isn't the expected frame type, a
  keyword is missing, or the subs differ in camera, gain, offset, exposure, set point, binning,
  size or Bayer pattern. It never overwrites an existing master.
- **Integration:** Average, no normalization, equal weights, no rejection normalization, low and
  high clipping. Rejection is percentile clipping for 6 subs or fewer and Winsorized sigma
  clipping (4/3) from 7 up, following WBPP and [this analysis](docs/rejection-algorithm-analysis.md).
- **Header:** the master gets `IMAGETYP` `Master Bias` or `Master Dark`, so WBPP recognizes it, plus
  `NCOMBINE` and the subs' acquisition keywords.

#### Session master flats

```
cd /path/to/Target/Target-filter-sess-20261208     # or its flats/ folder
pi-make-master.sh                                     # add -n for a dry run
```

- **Folders:** the session folder's name ends in `-sess-YYYYMMDD`; `flats/` and `masters/` sit
  directly in it, or under `data/`. Parent folders don't matter.
- **Calibration:** each flat has the matching master dark flat from the library subtracted. If none
  matches, the master bias in the session's `masters/` is used instead, with a warning.
- **Integration:** multiplicative normalization with equalize-fluxes rejection normalization.
- **Output:** `masters/MasterFlat_FILTER_<filter>_<date>.xisf`, with the filter from the `FILTER`
  header and the date from the session folder.
- **Elsewhere:** if the session, its `masters/` or the library folder can't be found, the master
  goes in the folder you ran the script from.

In a terminal, a progress bar shows the step and percentage. It is left out when the output is
piped, redirected or captured by another script, and `PI_PROGRESS=0` turns it off.

#### Sanity check

Each finished master is checked and reported as `Check: OK` or `Check: LOOK AT THIS` with reasons:
level, noise, evenness, banding and hot pixels for bias, darks and dark flats, plus the change from
an earlier library master with the same settings; brightness, saturation and corner falloff for
flats. It only warns, and `--no-check` turns it off. The limits are first estimates, and it can't
tell whether a flat will correct your lights.

Run `pi-make-master.sh --help` for all options.

## Documentation

- [Choosing a pixel-rejection algorithm for calibration masters](docs/rejection-algorithm-analysis.md):
  a split-half comparison of no rejection, Winsorized sigma clipping, linear fit clipping and
  Generalized ESD on 60 real dark-flat subs.
- [Frame selection and weighting: SubframeSelector or WBPP?](docs/frame-selection-analysis.md):
  why WBPP ignores SSWEIGHT, a four-way integration test, and why `pi-subframes.sh` only rejects
  gross failures and leaves weighting to WBPP.

## Requirements

- PixInsight 1.9.x (tested with 1.9.6 on Linux)
- bash 4+, python3 (standard library only)
- Tested with a ZWO ASI533MC Pro and ASIAIR Plus FITS files. Other cameras and capture programs
  should work if their headers carry `IMAGETYP`, `INSTRUME`, `GAIN`, `EXPTIME` or `EXPOSURE`, and
  `SET-TEMP` or `CCD-TEMP`.

## Setup

1. Clone the repository and run `./install.sh`, which links the scripts into `~/.local/bin` (or the
   folder you give it) so they run from anywhere.
2. Copy [`config.example`](config.example) to `~/.config/pixinsight-scripts/config` and set
   `PI_LIBRARY_ROOT` to the folder holding your master libraries. By default masters go to its
   `BiasLibrary/`, `DarkLibrary/` and `DarkFlatsLibrary/` subfolders, under a folder per year.
   Every setting can also be given as an environment variable.
3. If PixInsight isn't at `/opt/PixInsight`, set `PI_EXE` to its `PixInsight.sh` launcher.

`pi-subframes.sh` and `pi-wbpp.sh` share the cosmetic correction settings in
[`pjsr/cosmetic-correction.xpsm`](pjsr/cosmetic-correction.xpsm). WBPP takes cosmetic correction
only as a process icon, so the settings are kept as one icon that both scripts use, which keeps the
two passes in step ([why](docs/frame-selection-analysis.md#cosmetic-correction-settings-live-in-the-repository)).
Set `PI_WBPP_ICONS` only to use your own icon file.

`pi-wbpp.sh` estimates each run from a timing model: seconds per frame for each WBPP step,
scaled by the frames' pixel count, plus a time per master and per run. It starts from the values
in [`timings.example.json`](timings.example.json) and keeps what it learns in `PI_TIMINGS`
(default `~/.config/pixinsight-scripts/timings.json`). After each headless run that succeeds it
reads WBPP's log and blends the step times in (a moving average, so recent runs count most).
It skips steps WBPP took from its execution cache and runs far off the estimate, and learns
faster after a PixInsight or WBPP update. To teach it from logs of earlier runs:
`pi-wbpp.sh --learn results/logs/*.log`.

To have jobs run in a PixInsight you can watch, start it in a numbered slot: `PixInsight.sh -n=1`.

## Tests

```
tests/run-tests.sh
```

These are end-to-end tests that run PixInsight headless and take a few minutes. They cover
`pi-make-master.sh` on small synthetic FITS subs, and `pi-subframes.sh` and `pi-wbpp.sh` on
synthetic sessions made by `tests/make-synthetic-session.py`. In those sessions one frame has
clouds, one has trailed stars and one has a bright sky, and the tests check that each is rejected
for the right reason and left out of WBPP. The timing model is tested on
`tests/wbpp-sample.log`, a trimmed log of a real WBPP run.

The bash scripts are kept clean under [ShellCheck](https://www.shellcheck.net/):

```
shellcheck install.sh bin/*.sh lib/*.sh tests/*.sh
```

## License

[MIT](LICENSE)
