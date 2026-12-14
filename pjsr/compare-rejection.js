// compare-rejection.js — body of the PixInsight (PJSR) script run by bin/pi-compare-rejection.sh.
// Compares pixel-rejection algorithms for a calibration stack (no normalization, equal weights)
// with an odd/even split-half test; see docs/rejection-algorithm-analysis.md for the method.
// Not runnable on its own: the wrapper prepends
//   var CFG = { dir, outDir, resultPath, live };
// Reads the subs only; writes masters, rejection maps and the JSON result to CFG.outDir.
#include <pjsr/ImageOp.jsh>
var DIR = CFG.dir;
var OUT = CFG.outDir;
var II = ImageIntegration.prototype, ADU = 65535;

function log(s) { Console.writeln("[compare] " + s); processEvents(); }

var ALGS = [
   { key: "none",   label: "No rejection (reference)",       alg: II.NoRejection,         set: function (P) {} },
   { key: "winsor", label: "Winsorized sigma clip 4/3",       alg: II.WinsorizedSigmaClip, set: function (P) { P.sigmaLow = 4; P.sigmaHigh = 3; } },
   { key: "linfit", label: "Linear fit clip 5/4",             alg: II.LinearFit,           set: function (P) { P.linearFitLow = 5; P.linearFitHigh = 4; } },
   { key: "esd",    label: "Generalized ESD 0.3/0.05/1",      alg: II.Rejection_ESD,       set: function (P) { P.esdOutliersFraction = 0.3; P.esdAlpha = 0.05; P.esdLowRelaxation = 1; } }
];

function closeId(id) { if (id) { var w = ImageWindow.windowById(id); if (!w.isNull) w.forceClose(); } }

function integrate(list, a, tag, keep) {
   var P = new ImageIntegration;
   P.images = list.map(function (f) { return [true, f, "", ""]; });
   P.combination = II.Average; P.weightMode = II.DontCare; P.normalization = II.NoNormalization;
   P.rejection = a.alg; P.rejectionNormalization = II.NoRejectionNormalization; a.set(P);
   P.clipLow = true; P.clipHigh = true; P.rangeClipLow = false; P.rangeClipHigh = false;
   P.mapRangeRejection = false; P.reportRangeRejection = false;
   P.largeScaleClipLow = false; P.largeScaleClipHigh = false;
   P.generateIntegratedImage = true; P.generate64BitResult = false; P.generateDrizzleData = false;
   P.generateRejectionMaps = keep && a.alg != II.NoRejection; P.generateSlopeMaps = false;
   P.subtractPedestals = false; P.truncateOnOutOfRange = false;
   P.evaluateNoise = true; P.evaluateSNR = false; P.closePreviousImages = false;
   P.autoMemorySize = true; P.useCache = true; P.noGUIMessages = true; P.showImages = false;
   log(a.label + " — " + tag + " (" + list.length + " subs)");
   if (!P.executeGlobal()) throw new Error("ImageIntegration failed: " + a.key + " " + tag);
   var w = ImageWindow.windowById(P.integrationImageId);
   var img = new Image(w.mainView.image);
   var r = { rejLowPct: 100 * P.totalRejectedLowRK / P.totalPixels,
             rejHighPct: 100 * P.totalRejectedHighRK / P.totalPixels,
             iiNoise: P.finalNoiseEstimateRK * ADU, medianNoiseReduction: P.medianNoiseReductionRK };
   if (keep) {
      w.saveAs(OUT + "/master_" + a.key + ".xisf", false, false, false, false);
      [[P.lowRejectionMapImageId, "rejlow"], [P.highRejectionMapImageId, "rejhigh"]].forEach(function (m) {
         if (m[0]) { var x = ImageWindow.windowById(m[0]); if (!x.isNull) x.saveAs(OUT + "/" + m[1] + "_" + a.key + ".xisf", false, false, false, false); }
      });
   }
   [P.integrationImageId, P.lowRejectionMapImageId, P.highRejectionMapImageId, P.slopeMapImageId].forEach(closeId);
   return { img: img, r: r };
}

// Stats of a - b in ADU, computed on float arrays (no integer truncation, no MAD quantization):
// iterative 5-sigma-clipped std dev = random noise; outliers = pixels beyond 6 clipped sigmas.
function diff(a, b) {
   var n = a.width * a.height, x = new Float32Array(n), y = new Float32Array(n);
   a.getSamples(x); b.getSamples(y);
   for (var i = 0; i < n; ++i) x[i] = (x[i] - y[i]) * ADU;
   var mean = 0, sum2 = 0;
   for (var i = 0; i < n; ++i) mean += x[i];
   mean /= n;
   for (var i = 0; i < n; ++i) { var v = x[i] - mean; sum2 += v * v; }
   var std = Math.sqrt(sum2 / n), m = mean, s = std, kept = n;
   for (var it = 0; it < 8; ++it) {
      var lo = m - 5 * s, hi = m + 5 * s, sm = 0, ss = 0, k = 0;
      for (var i = 0; i < n; ++i) { var v = x[i]; if (v >= lo && v <= hi) { sm += v; ss += v * v; ++k; } }
      var m2 = sm / k, s2 = Math.sqrt(Math.max(0, ss / k - m2 * m2));
      kept = k; if (Math.abs(s2 - s) < 1e-6 * s) { m = m2; s = s2; break; } m = m2; s = s2;
   }
   var n6 = 0, t = 6 * s;
   for (var i = 0; i < n; ++i) { var v = x[i] - m; if (v > t || v < -t) ++n6; }
   return { sigma: s, std: std, mean: mean, clippedMean: m, outliers6: n6, n: n };
}

var res = { ok: false, algs: {} };
try {
   if (CFG.live) Console.show();
   var files = [];
   [".fit", ".fits", ".fts", ".xisf", ".FIT", ".FITS", ".FTS", ".XISF"].forEach(function (e) {
      searchDirectory(DIR + "/*" + e, false).forEach(function (p) { if (files.indexOf(p) < 0) files.push(p); });
   });
   files.sort();
   if (files.length < 14) throw new Error("need at least 14 subs (7 per half), found " + files.length);
   var odd = files.filter(function (f, i) { return i % 2 == 0; });
   var even = files.filter(function (f, i) { return i % 2 == 1; });
   res.n = files.length; res.half = odd.length;
   log(files.length + " subs; halves " + odd.length + "/" + even.length);

   // Single-frame random noise from two consecutive subs.
   var w1 = ImageWindow.open(files[0])[0], w2 = ImageWindow.open(files[1])[0];
   var single = diff(w1.mainView.image, w2.mainView.image);
   w1.forceClose(); w2.forceClose();
   res.singleSigma = single.sigma / Math.SQRT2; res.singleStd = single.std / Math.SQRT2; res.singleOutliers6 = single.outliers6;
   res.idealHalfSigma = res.singleSigma / Math.sqrt(odd.length);
   log(format("single-sub random noise %.3f ADU; ideal for %d-frame average %.4f ADU", res.singleSigma, odd.length, res.idealHalfSigma));

   var ref = null;
   ALGS.forEach(function (a) {
      var full = integrate(files, a, "all", true);
      var o = integrate(odd, a, "odd half", false), e = integrate(even, a, "even half", false);
      var hd = diff(o.img, e.img);
      var r = full.r;
      r.label = a.label;
      r.halfSigma = hd.sigma / Math.SQRT2;               // random noise of a half-stack master (clipped)
      r.halfStd = hd.std / Math.SQRT2;                   // same, sensitive to leftover outliers
      r.efficiency = Math.pow(res.idealHalfSigma / r.halfSigma, 2);
      r.halfOutliers6 = hd.outliers6;                    // pixels where the two halves disagree > 6 sigma
      var st = full.img; r.median = st.median() * ADU; r.mean = st.mean() * ADU; r.max = st.maximum() * ADU;
      if (!ref) ref = full.img;
      else { var b = diff(full.img, ref); r.biasVsRefMean = b.mean; r.biasVsRefClippedMean = b.clippedMean; r.changedVsRef = b.outliers6; }
      res.algs[a.key] = r;
      log(format("%s: rej low %.3f%% high %.3f%%, half-stack noise %.4f ADU (eff %.3f), outliers>6σ %d",
                 a.label, r.rejLowPct, r.rejHighPct, r.halfSigma, r.efficiency, r.halfOutliers6));
      o = e = null; gc();
   });
   res.ok = true;
} catch (x) { res.error = String(x); log("ERROR " + res.error); }
var f = new File; f.createForWriting(CFG.resultPath); f.outTextLn(JSON.stringify(res, null, 1)); f.close();
log("done");
