# Choosing a pixel-rejection algorithm for calibration masters

*Analysis of 60 ASI533MC Pro dark-flat subs, 13 December 2026, run in PixInsight 1.9.6 (Lockhart)*

## Summary

Four ImageIntegration configurations were compared on real dark-flat data: no rejection, Winsorized
sigma clipping, linear fit clipping and Generalized ESD. **Winsorized sigma clipping (low 4, high 3)
gave the best master.** It reached the noise level ideal averaging would give, left the fewest outlier
pixels, and its only cost was a downward bias of 0.06 ADU, which doesn't matter for calibration. At its
default settings, linear fit clipping rejected almost nothing on this data and left as many outliers as
no rejection at all.

The result matches the rule built into WBPP in this PixInsight version, which always uses Winsorized
sigma clipping for bias and dark frames. `bin/pi-make-master.sh` now uses that rule for bias, dark and
dark-flat masters: percentile clipping for 6 frames or fewer, Winsorized sigma clipping (4/3) from
7 frames up.

## Data

| Property | Value |
|---|---|
| Subs | 60 raw FITS from ASIAIR Plus, header `IMAGETYP = 'Dark'` (dark flats) |
| Camera | ZWO ASI533MC Pro, 3008 × 3008, RGGB Bayer, integrated as raw CFA |
| Settings | Gain 100, offset 70, 0.5 s, set point −10 °C (measured −10.1 to −9.5 °C), 1×1 binning |
| Master level | ≈ 2777.7 ADU (16-bit scale) |

All values below are in 16-bit ADU. The 533's ADC is 14-bit, so one ADU at the sensor equals 4 ADU here.

## Method

Every integration used the settings chosen for calibration masters, with only the rejection algorithm
changing:

- Combination: Average
- Normalization: none; Weights: Don't care (all = 1)
- Rejection normalization: none
- Clip low and high pixels on; range clipping off; large-scale rejection off
- 32-bit result, no pedestal subtraction, no truncation

| Configuration | Parameters |
|---|---|
| No rejection | baseline |
| Winsorized sigma clipping | σ low 4, σ high 3 |
| Linear fit clipping | low 5, high 4 (PixInsight defaults) |
| Generalized ESD | outliers fraction 0.3, significance 0.05, low relaxation 1 (PixInsight defaults) |

For each configuration, ImageIntegration ran three times:

1. **All 60 subs**, to get the rejection rates and the full master.
2. **The odd-numbered 30** and **the even-numbered 30**, as two independent half-masters. Interleaving
   the frames keeps any slow drift (temperature, for example) the same in both halves.

### Why compare split halves

A master holds fixed structure (bias pattern, dark signal, hot pixels, amp glow) plus random error.
Only the random error matters when comparing rejection methods, and it's hidden under the fixed
structure. Subtracting the two independent half-masters cancels everything fixed and leaves:

- **Random noise:** σ(master) = σ(odd − even) / √2.
- **Unrejected outliers:** pixels where the two halves disagree by far more than the noise. A cosmic
  ray or a flickering pixel that got through in one half shows up here.

A rejection method can't make two *independent* halves agree any better than the data allows. A lower
noise in this test is therefore a real improvement in how repeatable the master is, not a clipping
artifact.

### Ideal reference

The noise of a single sub comes from the difference of the first two subs: σ₁ = σ(sub₁ − sub₂) / √2.
A perfect average of N Gaussian frames has noise σ₁ / √N. With N = 30 for a half-master, the ideal is
**0.888 ADU**. Efficiency is defined as (ideal σ / measured σ)². 100% means every frame contributes
fully, as in a perfect average.

### Statistics

Every statistic was computed in PixInsight's JavaScript engine (PJSR) on 32-bit float pixel arrays:

- **σ:** standard deviation after iterative 5-sigma clipping (up to 8 passes). This measures the
  Gaussian core without letting the outliers inflate it.
- **Std dev:** the plain, unclipped standard deviation, which does include the outliers.
- **Outliers:** pixels whose difference lies more than 6 clipped σ from the clipped mean. For pure
  Gaussian noise over 9.05 million pixels you'd expect about 0.02 such pixels, so every count here
  comes from non-Gaussian behaviour.
- **Bias:** mean of (full master − no-rejection full master), both plain and clipped.

The analysis is `bin/pi-compare-rejection.sh`, which runs `pjsr/compare-rejection.js`.

## Results

**Single sub:** σ₁ = 4.865 ADU (1.22 ADU at the sensor ≈ 1.2 e⁻ at `EGAIN` 1.006 e⁻/ADU). The plain
std dev is 5.684 ADU, and 32,478 pixels are more than 6σ out. The data has heavy tails.

| Method | Rejected low | Rejected high | Half-master σ (ideal 0.888) | Efficiency | Half-master std dev | Outliers (> 6σ) | Bias, plain mean | Bias, clipped mean |
|---|---|---|---|---|---|---|---|---|
| No rejection | 0 % | 0 % | 0.9244 | 92.3 % | 1.0391 | 23,502 | — | — |
| **Winsorized 4/3** | 0.182 % | 0.523 % | **0.8889** | **99.9 %** | **0.9614** | **15,042** | −0.061 | −0.037 |
| Linear fit 5/4 | 0.038 % | 0.088 % | 0.9054 | 96.2 % | 1.0205 | 23,851 | −0.017 | 0.000 |
| Generalized ESD | 0.149 % | 0.194 % | 0.9005 | 97.3 % | 0.9900 | 18,645 | −0.014 | −0.002 |

The full raw results are in [`results/rejection-comparison-2026-12-13.json`](results/rejection-comparison-2026-12-13.json).

## Interpretation

### The data isn't purely Gaussian

With no rejection, the half-masters are 4% noisier than ideal, and over 23,000 pixels disagree by
more than 6σ. Read noise alone would give almost none. The excess most likely comes from cosmic-ray
hits and from CMOS random telegraph signal (RTS): pixels that flip between two levels from one frame
to the next. Such pixels should be rejected, because their state in any single frame is noise, not
signal.

The rejection rates show the same thing. For Gaussian data, a 4σ low threshold should reject about
0.003% of samples, yet Winsorized rejected 0.18% on the low side. That's sixty times more, all from
the heavy tails, mostly the low states of flickering pixels.

### Winsorized sigma clipping

- **Noise:** 0.8889 ADU against an ideal of 0.888, so essentially perfect efficiency. It's the only
  method that removes the excess noise from the heavy tails completely.
- **Outliers:** 15,042, 36% fewer than with no rejection and the lowest of the four.
- **Bias:** the master is 0.06 ADU lower than a plain average, because the high threshold (3σ) is
  tighter than the low one (4σ) and trims slightly more of the upper tail. That's 0.015 ADU at the
  sensor. Subtracted from flats at tens of thousands of ADU, it's a few parts per million and has no
  practical effect. The bias is also the same in every flat, so normalizing the flats removes it
  anyway.

### Generalized ESD

- It comes second on noise (97% efficiency) and on outliers (18,645).
- It's nearly unbiased (−0.002 ADU, clipped mean).
- It's a sound, well-founded choice and its significance level means the same thing at any frame
  count, but at its default settings it doesn't clean this data as thoroughly as Winsorized.

### Linear fit clipping

- At its defaults (5/4) it rejected only 0.13% of samples in total, and it left **23,851 outliers**,
  no better than the 23,502 with no rejection.
- Its small noise improvement comes from removing only the most extreme values.
- Linear fit is designed for light frames, where pixel values drift from frame to frame (changing sky,
  for example). In a constant, unnormalized calibration stack there's no drift to model, and its
  thresholds are too loose to catch the outliers that matter here.
- WBPP's source in this install says the same: at its default settings it rejects inconsistently as
  the frame count changes. WBPP no longer picks it automatically.

## Decision

Winsorized sigma clipping (4/3) for calibration masters, as WBPP does for bias and darks:

| Frames | Algorithm |
|---|---|
| 6 or fewer | Percentile clipping (low 0.2, high 0.1) |
| 7 or more | Winsorized sigma clipping (σ low 4, σ high 3) |

Implemented in `bin/pi-make-master.sh` for `--type bias|dark|darkflat`.

## Limitations

- **One data set:** 60 dark flats at 0.5 s and −10 °C from one camera. Long darks, which collect
  more cosmic rays and dark current, could behave differently, though Winsorized should do even
  better there. Repeating the test on a set of 300 s darks would confirm it.
- **Half-stacks:** the noise test used 30-frame half-masters, not the full 60. The ranking should
  hold for 60 frames, but the efficiency figures belong to 30.
- **Default settings only:** ESD and linear fit weren't tuned. Tighter linear fit thresholds or a
  higher ESD significance would narrow the gap, but Winsorized wins without any tuning.

## Notes on the measurement

The first attempt at the analysis gave unusable numbers, for two reasons worth remembering:

1. **Integer truncation.** Raw subs open as 16-bit unsigned images. Subtracting them inside
   PixInsight clips negative differences to zero, so the single-sub noise came out as 0. Converting
   the pixels to floating-point arrays before subtracting fixed it.
2. **Quantized MAD.** Each half-master pixel is an average of 30 integers, so its values move in
   steps of 1/30 ADU. The median absolute deviation (MAD) of the difference then snaps to the same
   step, and all four methods gave the same noise (0.8387). The iterative sigma-clipped standard
   deviation is continuous and separates them.

## Reproducing

Run the comparison on any folder of calibration subs (at least 14). It only reads the subs:

```
bin/pi-compare-rejection.sh -o <output folder> <subs folder>
```

It runs in the open PixInsight if there is one, otherwise headless, and takes about a minute for
60 subs of 9 Mpx (12 integrations). It prints the comparison table and writes `compare.json`, the
four full masters and the low and high rejection maps (XISF) to the output folder, for visual
inspection.
