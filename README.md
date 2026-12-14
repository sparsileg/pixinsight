# Pixinsight Scripts

Scripts and external tools to use [PixInsight](https://pixinsight.com/) more effectively.

They drive PixInsight from the command line: a bash wrapper generates a PixInsight JavaScript
(PJSR) job, runs it, and reads the result back. A job goes to your **open PixInsight** if one is
running, so you can watch it work in the Process Console, or to a **hidden (headless) instance**
if not.

## Tools

| Tool | What it does |
|---|---|
| [`bin/make-master.sh`](bin/make-master.sh) | Builds a bias, dark or dark-flat master from the subs in the current folder and files it in your master library under a consistent name. |
| [`bin/compare-rejection.sh`](bin/compare-rejection.sh) | Compares ImageIntegration's pixel-rejection algorithms on your own calibration subs and reports which gives the best master. |
| [`bin/pi-run.sh`](bin/pi-run.sh) | Runs any PJSR script in the open or a headless PixInsight, optionally waiting for a result file. |

### make-master.sh

```
cd /path/to/dark-flat-subs
make-master.sh -t darkflat -y 2027          # or -t bias / -t dark; add -n for a dry run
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

Run `make-master.sh --help` for all options.

## Documentation

- [Choosing a pixel-rejection algorithm for calibration masters](docs/rejection-algorithm-analysis.md):
  a split-half comparison of no rejection, Winsorized sigma clipping, linear fit clipping and
  Generalized ESD on 60 real dark-flat subs.

## Requirements

- PixInsight 1.9.x (tested with 1.9.6 on Linux)
- bash 4+, python3 (standard library only)
- Tested with a ZWO ASI533MC Pro and ASIAIR Plus FITS files. Other cameras and capture programs
  should work if their headers carry `IMAGETYP`, `INSTRUME`, `GAIN`, `EXPTIME` or `EXPOSURE`, and
  `SET-TEMP` or `CCD-TEMP`.

## Setup

1. Clone the repository; the scripts can be run from `bin/` or linked into your `PATH`.
2. Copy [`config.example`](config.example) to `~/.config/pixinsight-scripts/config` and set
   `PI_LIBRARY_ROOT` to the folder holding your master libraries. By default masters go to its
   `BiasLibrary/`, `DarkLibrary/` and `DarkFlatsLibrary/` subfolders, under a folder per year.
   Every setting can also be given as an environment variable.
3. If PixInsight isn't at `/opt/PixInsight`, set `PI_EXE` to its `PixInsight.sh` launcher.

To have jobs run in a PixInsight you can watch, start it in a numbered slot: `PixInsight.sh -n=1`.

## Tests

```
tests/run-tests.sh
```

These are end-to-end tests of `make-master.sh` on small synthetic FITS subs. They run PixInsight
headless and take about a minute.

## License

[MIT](LICENSE)
