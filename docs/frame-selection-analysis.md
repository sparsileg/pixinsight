# Frame selection and weighting: SubframeSelector or WBPP?

*Analysis of one 60-frame broadband session, 14 December 2026, run in PixInsight 1.9.6 with
WBPP 3.3.1*

## Summary

A common workflow runs SubframeSelector (SFS) first: an approval formula prunes the light frames,
a weighting formula writes a weight into each frame's `SSWEIGHT` keyword, and the approved frames
go into WBPP in the belief that WBPP integrates them with those weights. **It doesn't.** WBPP 3.3.1
never reads `SSWEIGHT`. It measures the frames again after calibration and registration, weights
them by its own method (PSF Signal Weight by default), writes that weight to `WBPPWGHT`, and
ImageIntegration uses `WBPPWGHT`. Hours spent tuning an SFS weighting formula change nothing in a
WBPP stack.

To find out whether the SFS weights *should* be used, one session was integrated four ways with
WBPP's own ImageIntegration settings. A carefully tuned, sharpness-heavy SFS weighting made the
stars about 3% smaller (under 0.1″, a tenth of a pixel) and 0.01 rounder, and cost 13–15% more
noise. Neither star change is visible, and deconvolution (BlurXTerminator) does far more for star
size while working better on a cleaner stack. Pruning frames that WBPP would have kept also added
noise.

So the pipeline now works like this:

1. **`pi-reject-subframes.sh`** calibrates each session's lights the way WBPP does, measures
   them with SFS, and rejects only gross failures with a loose formula measured against the
   session's median. It writes a rejection list to the session's `analysis/` folder and deletes
   its temporary files.
2. **`pi-wbpp.sh`** runs WBPP on the original raw frames of every session, skips the frames on
   the rejection lists, and leaves weighting to WBPP.

## How WBPP weights and rejects frames

All references are to the WBPP 3.3.1 sources in `src/scripts/BatchPreprocessing`.

- **Weighting.** WBPP measures the calibrated frames and weights them by the method chosen in its
  window: PSF Signal Weight (the default), PSF SNR, PSF Scale SNR, SNR, or "custom". "Custom" is
  a fixed mix of sliders (FWHM, eccentricity, SNR, stars, PSF signal, PSF SNR), not a formula. The
  weight is written to `WBPPWGHT`, and ImageIntegration is set to
  `weightKeyword = WBPPWGHT` (`BPP-Processing.js`). `SSWEIGHT` isn't read anywhere.
- **Minimum weight.** Frames whose weight falls below 0.05 of the best frame's weight are dropped
  (`BPP-Operations.js`).
- **Frame Selection.** WBPP 3.3.1 can also reject frames by absolute thresholds on FWHM (pixels),
  eccentricity, PSF Signal Weight, median and star count, plus one custom formula over those
  measurements (`BPP-FrameSelection.js`, with automation parameters in `BPP-Automation.js`). The
  thresholds are absolute: there are no set statistics such as the median of a measurement over a
  session. It runs on post-processing groups, and when sessions are grouped with a keyword used in
  pre-processing only, those groups merge the sessions. One threshold then has to suit nights with
  different seeing and sky.

SFS approval and weights only matter in a manual SubframeSelector → ImageIntegration workflow,
where ImageIntegration is told to read the weight from a FITS keyword.

## Test

**Data.** One broadband session: 60 lights of 20 s through an IR-cut filter, with a 115 mm f/7
refractor and an ASI533MC Pro (0.963″/px). WBPP registered 57 of them.

**SFS formulas** (the strict set in use before this analysis):

```
Approval:  FWHMSigma < 3 && Eccentricity < 0.85 && StarsSigma >= -2.0
           && PSFSignalWeightSigma >= -1.5 && MedianSigma <= 2.5
Weighting: Stars^0.5 × max(PSFSNR, 0.00001) / (max(FWHM, 1)^2.6 × max(Eccentricity, 0.35)^1.7)
```

The approval formula rejected 10 of the 60 frames.

**Method.** WBPP's own light ImageIntegration instance, taken from the process container in its
logs (local normalization, Generalized ESD rejection, minimum weight 0.05), was run again
on WBPP's registered frames. Only the weights and the frame list were changed. SFS weights were
supplied through ImageIntegration's CSV weights file. Each stack was then measured with SFS.

| Variant | Frames | Effective frames | Noise (G) | FWHM | Eccentricity | PSF SNR |
|---|---:|---:|---:|---:|---:|---:|
| A: WBPP weights (PSF Signal Weight), all frames | 57 | 52.3 | baseline | 2.671″ | 0.472 | 19.7 |
| B: SFS weights, all frames | 56¹ | 41.2 | +12.6% | 2.589″ | 0.459 | 16.0 |
| C: SFS weights, SFS-approved frames | 50 | 39.7 | +14.9% | 2.577″ | 0.460 | 15.4 |
| D: WBPP weights, SFS-approved frames | 50 | 47.1 | +5.6% | 2.635″ | 0.473 | 18.0 |

¹ One frame fell below the 0.05 minimum weight.

"Effective frames" is (Σw)² / Σw²: how many equally weighted frames the weighted stack is worth.

The two weightings rank the frames much the same way (Spearman correlation 0.915). The SFS
formula spreads the weights much more widely, though: relative weights run from 0.02 to 1,
against 0.22 to 1 for PSF Signal Weight. With FWHM raised to the power 2.6, a few sharp frames
dominate the stack and the rest add little signal.

## Conclusions

- **The star gain is invisible.** Variant C's stars are 0.09″ smaller than variant A's, less than
  a tenth of a pixel, and 0.012 rounder. No one could see that in a finished image, and
  deconvolution with BlurXTerminator tightens stars far more than that. Deconvolution also works
  better on a stack with less noise.
- **The noise cost is real.** The SFS weighting raises the stack's noise by 13–15%, worth about
  a quarter of the integration time.
- **Weighting beats pruning.** With either weighting, removing frames that are merely below
  average added noise (B → C, A → D). A weighted frame that is a bit soft still contributes
  signal; a pruned one contributes nothing.
- **Keep WBPP's weighting** (PSF Signal Weight) and use SFS only to catch frames that are clearly
  broken.

## The approval formula

SFS still earns its place: some frames are broken, not just below average. They show cloud, a
bump to the mount, a guiding failure, wind, or a dawn or moonlit sky. The approval formula is now
loose and relative to the session's median:

```
Narrowband (duo, Ha, OIII...):  Eccentricity < 0.9 && Stars > 0.5*StarsMedian
Broadband (IR-cut, L, RGB...):  the same && Median < 1.5*MedianMedian
```

- **Eccentricity < 0.9** catches trailed or elongated stars: a mount bump, wind, or lost guiding.
- **Stars > half the session median** catches cloud, haze, dew and frames out of focus.
- **Median < 1.5 × the session median** (broadband only) catches sky glow from the moon, cloud
  lit by the town, or twilight. Behind a dual-narrowband filter the background barely moves, so
  the clause would only flag trivial changes.
- **FWHM is left out.** A soft frame is down-weighted by WBPP's weighting and still adds signal.

**Ratios, not sigmas.** A sigma threshold (`XSigma < 3`) measures distance from the median in
units of the session's spread. On a steady night the spread is tiny, and a sigma limit then
rejects good frames for trivial differences. A ratio to the median rejects a frame only when it
is substantially worse than that night's typical frame, however steady the night was. A ratio on
the median only works on calibrated frames: on raw frames the camera's offset is part of the
median and hides changes in the sky. That is one reason the frames are now measured after
calibration.

On the test session the loose formula rejected 4 of the 60 frames, all for having too few stars.
Three of them are frames WBPP's registration or minimum weight also dropped. The strict formula
had rejected 10.

## The new pipeline

### `pi-reject-subframes.sh -f FILTER` (per session)

For each session, in one hidden PixInsight run:

1. Light frames of the filter are picked by their headers. The session's masters come from
   `masters/`: the dark of the lights' exposure, the flat of their filter, and the bias if there
   is one.
2. The frames are calibrated as WBPP calibrates lights, 8 at a time, into a work folder:
   ImageCalibration (WBPP's settings for lights), CosmeticCorrection (the process icon in
   `pjsr/cosmetic-correction.xpsm`, which `pi-wbpp.sh` also gives WBPP), and Debayer (VNG).
3. SubframeSelector measures each calibrated batch, and the batch's files are deleted.
4. The approval formula is evaluated over the whole session, so medians are session medians.
5. The script writes `analysis/rejected_FILTER.txt` (each rejected frame with the condition it
   failed) and `analysis/subframes_FILTER_TIME.csv` (every measurement, in the format of
   SubframeSelector's CSV export). It then removes the work folder.

Run from a project folder, it does each session in turn.

### `pi-wbpp.sh` (per project or session)

This script loads the original raw frames of every session into WBPP, file by file, and leaves
out the frames on the sessions' rejection lists (`--no-reject` loads them anyway). WBPP then
calibrates, measures, weights, registers and integrates them, grouping by session with the `SESS`
keyword.

### Cosmetic correction settings live in the repository

The two passes are independent: the first runs CosmeticCorrection itself, and the second has WBPP
calibrate the original frames again from scratch, cosmetic correction included. Both passes must
use the same settings. Otherwise the first pass measures frames that differ from the ones WBPP
stacks.

WBPP can't be given CosmeticCorrection parameters. Its cosmetic correction option for a group
takes only the name of a process icon, which it loads with `ProcessInstance.fromIcon()`. So the
settings have to exist as an icon, and the first pass reads that same icon rather than keeping
its own copy of the parameters. One copy can't drift away from another.

The icon file is `pjsr/cosmetic-correction.xpsm`, and both scripts open it by default. Keeping it
in the repository means:

- no outside file to set up or lose: the scripts work without `PI_WBPP_ICONS`;
- the settings are under version control, beside the code that uses them;
- one place to change them: edit the file (or save a new icon over it from PixInsight), and both
  passes pick up the change.

Its settings are automatic hot-pixel detection at 3 sigma, amount 1.0, with cold-pixel and
master-dark detection off. To use different settings without changing the repository, point
`PI_WBPP_ICONS` in the config file, or `-i FILE`, at another icon file with an icon named `CC`
(or name the icon with `-t`).

## Benefits

- **Sessions are judged on their own terms.** Rejection is relative to each session's own median
  star count, eccentricity and sky. A hazy night is compared with itself, not with the best night
  of the project. WBPP's Frame Selection can only apply absolute thresholds to merged groups.
- **Frames are measured as WBPP sees them.** Calibration removes the camera offset, flat-field
  vignetting and hot pixels before measurement. Star counts and sky levels then reflect the sky,
  not the sensor.
- **WBPP's weighting is kept.** PSF Signal Weight gave the lowest-noise stack in the test, with
  no visible loss of sharpness.
- **Only broken frames are pruned,** with a few reasons that are easy to explain. Below-average
  frames stay in the stack and still contribute signal.
- **The original frames are kept.** Raw lights are only read, never moved, rewritten or
  replaced by copies. WBPP processes the originals, so no SSWEIGHT copies are needed and none
  are left to go stale.
- **Rejection is auditable and reversible.** The rejection list is a text file with the reason
  for each frame. Deleting a line brings that frame back, and `--no-reject` brings them all back.
  The CSV keeps every measurement for later study.
- **Nothing depends on WBPP's internals for selection.** The calibration step uses
  ImageCalibration, CosmeticCorrection, Debayer and SubframeSelector through their documented
  process parameters. A WBPP update can't break it, and WBPP itself is only given a list of files.
- **Little disk space is needed.** Calibrated files exist only one batch at a time (about 1.5 GB
  for a 9 MP colour camera) and are deleted as soon as they are measured. `PI_WORK_DIR` can put
  them on a faster disk.
- **It is fast.** The 60-frame session took about a minute.

## Caveats

- Frames that an earlier workflow already pruned and replaced with SFS copies can't be restored.
  The new pipeline protects new sessions, where the original files are kept.
- The thresholds (0.9, 0.5, 1.5) come from judgment and one test session, not from a large
  survey. The `-a` option of `pi-reject-subframes.sh` overrides the formula, and the CSV makes it
  easy to see where other thresholds would fall.
- The calibration in `pi-reject-subframes.sh` follows WBPP's settings for lights. It doesn't need
  to match WBPP exactly, because it only has to rank frames within a session, and WBPP calibrates
  the originals again itself.
- ImageCalibration only accepts XISF masters, so `pi-reject-subframes.sh` refuses FITS masters
  before it starts PixInsight. WBPP's own masters are XISF already.
