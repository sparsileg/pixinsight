# Finishing touches: noise, local contrast and colour before the stars go back in

*A tutorial built from one real session: IC 410 (the Tadpoles), duo-band (Ha + Oiii) on an
ASI533MC Pro, with RGB stars from a separate IR-cut stack. PixInsight 1.9.6. Worked on
14 December 2026.*

## What this covers

The image was finished and looked good at screen size. A closer look found three things worth
fixing: a milky, low-contrast core; over-smoothed texture from too much noise reduction; and a
blue cast in the background. This tutorial walks through how each problem was confirmed, what
was tried, what went wrong, and the settings that worked. Every check is done with numbers
from PixInsight's own tools, so you can repeat the work without anyone else looking at the
image. That matters if you can't trust your eyes for colour; the author of this image is
colour-blind, and every colour decision here was made from measured values.

The steps all happen on the **starless** image, after the stretch and before ImageBlend puts
the stars back. That order is the first lesson:

1. Check suspected artifacts before fixing anything.
2. Noise reduction: once, and before contrast.
3. Local contrast, through a luminance mask.
4. Oiii/Ha balance in the core.
5. Background colour cast.
6. ImageBlend with the stars.
7. Export a reduced copy for sharing.

Each step changes something the next step measures, which is why they run in this order.
Contrast enhancement amplifies whatever noise is left, so noise reduction comes first. Colour
changes come after contrast, because contrast work shifts colour slightly. Everything happens
before the stars return, so the stars, which have their own calibrated colour, are never
touched by processes meant for the nebula.

---

## Part 1: Measuring instead of looking

Every decision in this tutorial was made from a number. These are the PixInsight tools that
produce those numbers.

### Previews: your measuring boxes

Draw a preview (Alt+N, or the preview tool on the toolbar) over each area you care about.
For this image there were six:

| Preview | What it covers | Why |
|---|---|---|
| `core` | the bright Oiii region | the area that looked milky |
| `dust` | the edge of the big central dust complex | where contrast and halos show first |
| `tadpoles` | the two Tadpoles | the fine detail you most want to protect |
| `shell` | the faint gold Ha shell on the left | faint signal that noise reduction and curves can damage |
| `sky` | a star-free patch of background | for the colour cast and background noise |
| `centre` | the cluster and dust in the middle | a general before/after check |

Keep the previews in place for the whole session. A process applied to the main image also
applies to its previews, so each measurement compares the same pixels before and after.
Undo and redo (Ctrl+Z / Ctrl+Y) flip between the two states for any check.

### Statistics: the main measuring tool

*Process › Image › Statistics.* Select a preview and it lists, per channel: **mean**,
**median**, **stdDev** (standard deviation), avgDev, MAD, minimum and maximum. Set the range to
Normalized Real [0, 1] so the values match the other tools.

Three numbers matter here:

- **Median per channel** tells you a region's colour. If the sky preview's R, G and B medians
  differ a lot, there's a colour cast. More on that in Part 6.
- **stdDev in the core preview** measures contrast: how far the brightness varies inside that
  area. A milky core has a low stdDev compared with how bright it is. Measure it on the
  starless image, because stars inflate stdDev.
- **Median in the dust preview** shows whether local contrast lifted the dark areas.

### Readout: point at a pixel and read it

Hover over the image and the bottom bar shows the R, G and B values under the cursor. One
pixel is noisy, so open *Edit › Readout Options* and set the probe to a **9×9** or **15×15**
mean. Set the data range to [0, 1] to match Statistics. Readout is the fastest way to check a
single spot, such as "what colour is the sky here?"

### NoiseEvaluation: a number for noise

*Script › Image Analysis › NoiseEvaluation* reports an estimated noise level, σ, per channel.
Run it on a preview before and after noise reduction to see how much noise was actually
removed. That's useful when the change is too small to see, as the final NXT pass in Part 3
was.

### PixelMath difference images: see what a process removed

Before a process you're unsure of, duplicate the image (drag its view tab onto the workspace)
and rename the copy, for example `before`. Run the process on the original. Then run PixelMath
with **Create new image** checked:

```
(before - $T)*5 + 0.5
```

The result is mid-grey wherever nothing changed. Anything that isn't grey is what the process
took away (or added), magnified five times. Part 3 explains how to read it.

### DynamicPSF: are the stars getting softer?

*Process › Image › DynamicPSF.* Click 8–10 stars of different brightness and it fits each one
and reports its **FWHM** (size). Do it before and after a process. If FWHM grows, the process
blurred the stars.

### ChannelExtraction and grayscale views

To judge structure without colour getting in the way, extract the CIE L\* (luminance) channel
or view a single channel. This was how the lower-right "edge" in Part 2 was checked against a
survey image.

---

## Part 2: Confirm an artifact before you fix it

The first critique of this image listed six possible problems. Two of them turned out not to
be problems. Testing before fixing saved two rounds of pointless reprocessing.

### Example 1: a straight edge that was real

**What it looked like:** in the lower right, the faint brown dust ended in an almost straight
line, top to bottom. Straight edges in nebulae are suspicious. They often mean a stacking edge,
where one session was framed differently, or a gradient-correction artifact.

**How it was tested:**

1. **Is it a coverage edge?** On the *linear* stack, put two previews side by side across the
   line and run Statistics on each. A coverage edge has **fewer frames on one side, so more
   noise**: avgDev or MAD jumps at the line. Here the brightness dropped by about 7% across the
   line, but the noise did *not* jump (it kept falling gently along with the brightness, as
   noise does), so it wasn't a coverage edge.
2. **Does it run the full frame?** A framing difference between sessions leaves an edge across
   the whole image. Measuring along the line in bands of rows showed it only in the bottom
   1,200 rows.
3. **Is it in the sky?** It was compared with a DSS2 survey image of the same field (Aladin,
   or any planetarium program that shows DSS2). Both images were converted to grayscale and
   stretched hard, with stars suppressed by a median filter. The same bright ridge with a dark
   knot appeared in both. It's real dust.

**Lesson:** check the linear stack first. If the feature is already there, gradient correction
didn't create it. Then a noise comparison tells a coverage edge from real structure, and a
survey image settles whether it's in the sky.

### Example 2: "colour fringes" that were star colours

**What it looked like:** a few close stars appeared red on one side and blue on the other. That
is the classic sign of a star image slightly misaligned with the starless image, or of
chromatic aberration.

**How it was tested:**

1. **Measure alignment across the field.** Misalignment is systematic: every star shifts the
   same way. Use ChannelExtraction to split the final image into R, G and B images. Then use
   DynamicPSF on the *same* 10–20 stars in the R image and in the B image, in each of several
   areas (centre, corners). Compare the fitted X/Y positions. Here R and B agreed within
   0.1–0.2 px everywhere, which is no misalignment.
2. **Enlarge the suspect.** At 8× magnification, the "fringed" star was three or four separate
   stars: a white one beside an orange one. That's real colour.

**Lesson:** a real problem appears across the whole field and in a consistent direction. One
odd-looking star is usually just an odd star.

---

## Part 3: Noise reduction, and how to tell it's too much

### What went wrong

The saved process history (`all_processes.xpsm`; open it in the Process Explorer or drag it to
the workspace) showed three noise-reduction passes on the duo-band image:

| Step | Process | Strength | When |
|---|---|---|---|
| 13 | NoiseXTerminator | 0.52 | after LRGBCombination |
| 17 | MLDenoise | 0.90 | after ImageBlend, so the stars were in |
| 18 | MLDenoise | 0.90 | again, straight after |

**Always check the history.** It's easy to lose count of noise-reduction passes over a long
session, and each one removes some real detail along with the noise. The two MLDenoise passes
also ran *after* the stars were blended back, so they softened the stars too.

### Testing the fix

The image was rebuilt without the two MLDenoise passes. Fine-scale texture was compared using
the difference between each image and a slightly blurred copy of itself (2 px), which isolates
the finest detail. NoiseEvaluation gives the same kind of answer in PixInsight.

| Area | Three passes | NXT only | NXT + an extra NXT at 0.5 |
|---|---|---|---|
| Core | 0.70 | 0.77 | **0.48** |
| Centre | 1.09 | 1.40 | **0.86** |
| Tadpoles | 0.91 | — | **0.65** |

Removing MLDenoise brought back about 30% of the detail in the centre. Adding a single extra
NXT pass at 0.5 removed more than the two MLDenoise passes had. The core contrast (stdDev) was
identical in all three versions. **Noise reduction didn't change how milky the core looked**;
it only changed the texture. The milkiness was a separate problem, solved in Part 4.

Later, after LHE had amplified the remaining grain, one **light** pass of NXT at **0.25** on
the starless image cut the grain by about 27% in the core and Tadpoles, without changing the
contrast. Nobody could see the change by eye; the numbers showed it worked.

### Test 1: the difference image (best single test)

1. Duplicate the image and call the copy `before`.
2. Run the noise reduction on the original.
3. PixelMath, new image: `(before - $T)*5 + 0.5`
4. Look at the result:
   - **Even, featureless grain everywhere:** it removed only noise. Good.
   - **You can see filaments, dust edges, star outlines or the nebula's shape:** it removed
     real detail. Lower the strength.
   - **Rings around stars:** it's working on stars that should have been protected. Run it on
     the starless image, or before ImageBlend.

### Test 2: are the stars getting softer?

Use DynamicPSF on 8–10 stars before and after. If the average FWHM grows by more than a few
percent, noise reduction is blurring stars. The fix is to run noise reduction on the starless
image, before the stars go back in.

### Test 3: the texture check

Open a 1:1 preview on a smooth, mid-brightness area (not the sky, not the brightest core).
Undo/redo between before and after:

- **Watercolour look**: smooth patches with soft edges, like paint that has run. Too much.
- **Plastic or waxy look** in faint areas. Too much.
- **Fine grain that looks the same everywhere.** That's just noise, and some of it is fine.
  It disappears when you export at 50%.

### Test 4: measure it

Statistics or NoiseEvaluation on the `core`, `tadpoles` and `sky` previews, before and after:

- Noise should fall in the `sky` preview.
- **stdDev should stay about the same** in `core` and `tadpoles`. If it falls noticeably,
  structure is being flattened, not just noise.

### Rules of thumb

- **One pass, at moderate strength.** If one pass isn't enough, raise its strength rather than
  adding a second process.
- **Run it on the starless image, before ImageBlend.** Stars have their own, usually cleaner,
  data.
- **Run it before contrast enhancement**, which amplifies leftover noise. Then, if needed, a
  light final pass (about 0.25) after contrast work.
- **Protect the sky separately if you need to.** If the background is grainy but the nebula
  looks right, use an *inverted* luminance mask so the denoise only touches the sky.
- **Plan to share at 50%.** For a drizzled 2× image, downsizing hides fine grain, so you need
  less noise reduction than the 100% view suggests.

---

## Part 4: Local contrast through a luminance mask

### The problem

The bright Oiii core was the brightest part of the image (median about 0.48) but had the least
contrast (stdDev about 0.060). A weak Oiii signal stretched hard turns into a pale, even haze
that hides the structure underneath. LocalHistogramEqualization (LHE) is the right tool, but
it must be limited to the nebula, or it amplifies the sky noise.

### Step 1: build the mask

**What didn't work: RangeSelection.** Two attempts (lower limit 0.25, with and without
fuzziness and smoothness) produced masks that were essentially black and white:

- The core was solid white, so LHE at full strength.
- The sky was solid black.
- The big dark dust complexes inside the core were **black holes** in the mask.

That's wrong in two ways. A hard boundary produces a visible step in texture where LHE stops.
And the dust edges are exactly where LHE does the most good, so excluding them throws away
the main benefit. RangeSelection's *smoothness* only blurs the outline; it doesn't create
grey levels.

**What worked: a luminance mask.** It's a stretched copy of the image's own brightness, so it's
graded by nature: bright areas get the full effect, faint areas a partial one, and the sky
none.

1. On the starless image, **ChannelExtraction**, colour space **CIE L\*a\*b\***, extract only
   **L**. You get a grayscale image.
2. **HistogramTransformation** on that L image:
   - **Shadows** up until the sky just turns black. Here: **0.08**. To find your value, read
     the sky's brightness with Readout and set shadows slightly above it.
   - **Midtones** down until the core is near white. Here: **0.25**.
3. **Convolution** (Parametric tab): **StdDev 10**, **Shape 2** (a normal Gaussian),
   **Aspect ratio 1**, **Rotation 0**. This removes the fine filament detail, so LHE's strength
   doesn't flicker along every small structure.

**Checking the mask.** View the mask image itself (not the red overlay on the main image):

| Region | Should be | If not |
|---|---|---|
| Sky | black | raise shadows |
| Faint outer nebula | mid-grey, fading out gradually | lower shadows |
| Core | white or near white | lower midtones |
| Dark dust inside the core | dark grey with grey edges, **not solid black** | lower shadows slightly |
| Edges | no sharp outline anywhere | more Convolution |

This check works in grayscale, so it doesn't depend on colour vision.

### Step 2: LHE settings

Apply the mask to the starless image, then *Process › IntensityTransformations ›
LocalHistogramEqualization*:

| Setting | Value | Why |
|---|---|---|
| Kernel radius | **150** | a drizzled 2× image has large structures; small radii only sharpen texture |
| Contrast limit | **3.0** | the strongest control; see below |
| Amount | **0.5** | blends the result with the original |
| Histogram resolution | **10-bit** | smoother tones than 8-bit in subtle gradients; 8-bit is punchier but can look grainy |
| Circular kernel | **on** | avoids faint blocky patterns at large radii |

### How the settings were found

Each attempt was previewed, then core and dust contrast (stdDev) were measured against the
original:

| Attempt | Core | Dust edge | Verdict |
|---|---|---|---|
| Original | 0.058 | 0.116 | — |
| amount 0.35, limit 1.8 | +4% | +6% | clean but invisible |
| amount 0.5, limit 1.8 | +7% | +10% | still too gentle |
| **amount 0.5, limit 3.0** | **+23%** | **+19%** | clearly better, no halos |

**Contrast limit matters far more than amount.** Amount only blends the LHE result back with
the original. Contrast limit sets how hard LHE is allowed to push. Change one setting at a
time, so you know which one did what.

### Testing for overdoing it

- **Halos.** In a 1:1 preview over the edge of a big dust complex, look for a bright rim along
  the dark edge. In grayscale (extract L, or compare with the mask) a halo is easy to see as a
  pale band. None appeared at limit 3.0.
- **Dark areas getting lighter.** LHE lifts the darkest parts of each kernel. Compare the `dust`
  preview's median before and after. A small rise is normal; if dust starts to look grey and
  flat, back off.
- **Mottling in smooth areas.** LHE amplifies leftover noise. Re-run Test 4 from Part 3. Here,
  fine-scale grain rose by about 50% in the core and Tadpoles, which led to the final NXT 0.25 pass.

---

## Part 5: Balancing a weak Oiii core

LHE added structure, but the core was still a pale, washed-out blue: R, G and B fairly close
together (about 0.43 / 0.51 / 0.58) and bright. With the luminance mask still applied, the
blue channel was dimmed slightly in the mid-tones so the Ha structure could show through.

**CurvesTransformation**, **B** channel only:

| Point | Input | Output |
|---|---|---|
| endpoint | 0 | 0 |
| new | 0.500 | **0.460** |
| endpoint | 1 | 1 |

Click near the middle of the curve to add a point, then type the values into the Input and
Output fields. Don't move the endpoints.

**Result** (median, R / G / B): core from 0.42 / 0.51 / 0.60 to 0.42 / 0.51 / 0.57. Red,
green, contrast and the sky were unchanged; the mask did its job.

**Don't push this further.** A milky core is mostly *low saturation*, meaning R, G and B are
close. Pulling blue down more moves the core towards grey, not towards "less milky".

---

## Part 6: Finding and fixing a colour cast

### How to detect a cast without trusting your eyes

A neutral background has R, G and B about equal. Three ways to check in PixInsight:

1. **Statistics on the `sky` preview.** Compare the three medians. Here: **R 0.047, G 0.063,
   B 0.110**, so blue was more than twice red. That's a clear blue cast.
2. **Readout** with a 15×15 probe at several star-free spots across the background. If one
   channel is consistently higher, the whole background has a cast. If it varies from place
   to place, it's a gradient. That's a job for gradient correction, not a curve.
3. **HistogramTransformation's histogram.** With the image selected and RGB shown, the three
   channel histograms appear in their own colours. Their background peaks should sit on top of
   each other. Here the blue peak sat well to the right of red and green. For a colour-blind
   user, view each channel separately with the R, G and B buttons and note where each peak
   is: you're comparing positions, not colours.

A useful rule: if one channel's sky median is more than about 1.2× the others, most viewers
will see a tint. A slight cool tint (blue about 1.2–1.4× red) often looks good against gold Ha.
Twice is a cast.

### Fixing it with a curve, without touching the nebula

The fix is to pull down only the shadows of the over-strong channel. Here that was blue.
**CurvesTransformation**, **B** channel only, **no mask**, on the **starless** image:

| Point | Input | Output | Purpose |
|---|---|---|---|
| endpoint | 0 | 0 | unchanged |
| new | **0.110** | **0.075** | the sky's blue median goes down |
| new | **0.350** | **0.350** | anchor: everything above stays untouched |
| endpoint | 1 | 1 | unchanged |

- **Input** for the dip is the sky's measured blue median.
- **Output** is where you want it. 0.075 leaves a slight cool tint (sky about 0.043 / 0.059 /
  0.078). Matching green (here about 0.060) gives a fully neutral sky.
- **The anchor** is set above the faint nebula but below the core. Without it, the curve would
  pull blue out of the whole nebula.
- **Add each point roughly where it belongs** before typing its values. Points keep their order
  along the curve, so a point added on the wrong side of another won't move past it.

### Mistake: curve overshoot

The first attempt used the default interpolation, **Akima subsplines**. The sky came out right,
but the core's blue went **up** by about 0.024. Smooth interpolation makes the curve bulge back
above the diagonal after the anchor, which boosted the core's blue (around 0.58). The bulge is
too small to see on the graph; only measuring found it.

**Fix: set Interpolation to Linear.** The curve is then exactly straight above 0.35. (The
alternative is extra anchor points at 0.60 → 0.60 and 0.80 → 0.80.)

**General test for any curve:** measure *every* preview before and after, not just the one
you're trying to change. If an area you didn't mean to touch has changed, the curve is doing
something you didn't intend.

### Before reapplying a curve

Undo the old curve first. Applying a corrected curve on top of the first one darkens the sky
twice. Check with Readout that the sky is back at its original value before applying the new
one.

---

## Part 7: Putting the stars back, and checking the result

**Fix the background before ImageBlend, not after.** The star image comes from colour-calibrated
broadband data, so the stars' colours are already correct. A background curve applied after
blending would shift the colour of every faint star along with the sky.

After ImageBlend, **check the stars are actually in the file you saved.** Twice in this session
the JPG was saved from the starless window, not the blended result, because ImageBlend opened
its result as a new window. Quick checks:

- Zoom into a corner: you should see stars.
- Statistics on the `sky` preview: maximum near 1.0 means a star is in it; a starless preview
  tops out much lower.

Then compare all the previews with your measurements from before the finishing work. The
final numbers for this image, against the version before any of these changes:

| Area | Contrast before → after | Colour (R/G/B median) after |
|---|---|---|
| Core | 0.060 → 0.076 (+28%) | 0.43 / 0.51 / 0.58 |
| Dust edge | 0.117 → 0.143 (+22%) | 0.30 / 0.33 / 0.34 |
| Tadpoles | 0.082 → 0.098 (+20%) | — |
| Outer gold shell | 0.071 → 0.080 (+12%) | 0.23 / 0.22 / 0.15 |
| Sky | — | 0.043 / 0.059 / 0.078 (was 0.047 / 0.063 / 0.110) |

---

## Part 8: Export

Keep the full-size image as the master. For sharing, make a reduced copy:

1. Clone the final image.
2. **Resample** on the clone: mode **Relative resize**, **50%** width and height, Preserve
   aspect ratio on, interpolation **Lanczos-3**, clamping threshold at the default **0.3**.
   The clamping stops dark rings forming around bright stars.
3. Save as JPG at quality about **90**.

A 2× drizzled image is slightly soft at 100%. At 50%, it looks crisp, and the remaining fine
grain disappears.

---

## What went wrong, and the lessons

| What happened | How it was caught | Lesson |
|---|---|---|
| Three noise-reduction passes, two at 0.90, run after the stars were added | reading the process history | count NR passes; one pass, on the starless image |
| An extra NXT 0.5 pass removed more detail than it saved | fine-texture measurement | measure detail before and after; a light 0.25 pass was enough |
| The milky core was blamed on noise reduction | core stdDev didn't change when NR changed | find out what actually changes a number before choosing the fix |
| A straight dust edge was suspected as an artifact | noise comparison on the linear stack, plus a survey image | confirm an artifact before fixing it |
| "Colour fringes" were suspected | R/B star positions across the field, plus enlarging the star | real problems are systematic; one odd star is usually just a star |
| RangeSelection masks had hard edges and holes over the dust | viewing the mask itself in grayscale | use a luminance mask for contrast work |
| LHE was too gentle | contrast measured per attempt | change contrast limit before amount; change one setting at a time |
| A background fix after ImageBlend was proposed | thinking through what it would touch | colour work on the starless image, before the stars return |
| The curve raised the core's blue | measuring every preview, not just the sky | use Linear interpolation for curves with anchor points |
| The starless window was saved instead of the blended one | no stars in the JPG | check for stars before calling it done |

---

## Self-check before you call an image finished

Run through this list with your previews in place and Statistics open:

1. **Process history:** how many noise-reduction passes? Any after ImageBlend?
2. **Difference image** for your last noise reduction: featureless grain, or visible structure?
3. **DynamicPSF:** did star FWHM grow during finishing?
4. **Sky medians:** within about 1.2× of each other, or deliberately tinted?
5. **Readout around the frame:** the same sky colour everywhere, or a gradient?
6. **Core stdDev:** low compared with its brightness? Try a masked LHE.
7. **Masks:** view each mask in grayscale. Graded, with no hard edges or holes?
8. **Every curve:** did any preview you didn't target change?
9. **Halos:** a 1:1 look along the edges of the darkest dust after any contrast work.
10. **Stars:** present in the saved file, small, with no dark rings?
11. **Export:** a 50% copy for sharing, with the full-size master kept.
