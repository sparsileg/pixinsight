// make-master.js — body of the PixInsight (PJSR) script run by bin/pi-make-master.sh.
// Not runnable on its own: the wrapper prepends a line defining CFG:
//   var CFG = { type: "bias"|"dark"|"darkflat"|"flat", dir, outDir, year, dryRun, live, resultPath };
// plus check (bool) and library (for comparison with earlier masters);
// and for flats also { date, darkFlatLibrary, sessionMasters, workDir }.
// It validates the subs (and calibrates flats), integrates them with ImageIntegration, saves the master, and writes
// a JSON result to CFG.resultPath for the wrapper to report.

#include <pjsr/DataType.jsh>

var II = ImageIntegration.prototype;

var TYPES = {
   bias:     { prefix: "MasterBias",     subType: /bias/i, label: "bias",
               masterType: "'Master Bias'", masterComment: "Master bias", needsExposure: false },
   dark:     { prefix: "MasterDark",     subType: /dark/i, label: "dark",
               masterType: "'Master Dark'", masterComment: "Master dark", needsExposure: true },
   darkflat: { prefix: "MasterDarkFlat", subType: /dark/i, label: "dark",
               masterType: "'Master Dark'", masterComment: "Master dark flat (dark for flats)",
               needsExposure: true },
   flat:     { prefix: "MasterFlat",     subType: /flat/i, label: "flat",
               masterType: "'Master Flat'", masterComment: "Master flat", needsExposure: true }
};
var T = TYPES[CFG.type];

function log(s) { Console.writeln("[make-master " + CFG.type + "] " + s); }

function writeResult(o) {
   var f = new File;
   f.createForWriting(CFG.resultPath);
   f.outTextLn(JSON.stringify(o));
   f.close();
}

// How far along the job is, for the wrapper's progress bar.
function progress(percent, label) {
   if (!CFG.progressPath) return;
   var f = new File;
   f.createForWriting(CFG.progressPath);
   f.outTextLn(Math.round(percent) + " " + label);
   f.close();
}

function listSubs(dir) {
   var seen = {}, out = [];
   [".fit", ".fits", ".fts", ".xisf"].forEach(function (e) {
      [e, e.toUpperCase()].forEach(function (x) {
         searchDirectory(dir + "/*" + x, false).forEach(function (p) {
            if (!seen[p]) { seen[p] = true; out.push(p); }
         });
      });
   });
   return out.sort();
}

function readHeader(path) {
   var F = new FileFormat(File.extractExtension(path).toLowerCase(), true, false);
   if (F.isNull) throw new Error("no file format for " + path);
   var ff = new FileFormatInstance(F);
   if (ff.isNull) throw new Error("cannot create a reader for " + path);
   var d = ff.open(path, "raw cfa verbosity 0");
   if (!d || d.length < 1) throw new Error("cannot open " + path);
   var info = d[0].info || d[0];
   var kw = {}, raw = {};
   ff.keywords.forEach(function (k) {
      var n = k.name.trim().toUpperCase();
      if (!(n in kw)) { kw[n] = k.strippedValue.trim(); raw[n] = k; }
   });
   ff.close();
   return { path: path, kw: kw, raw: raw, width: info.width, height: info.height,
            channels: info.numberOfChannels };
}

function num(kw, names) {
   for (var i = 0; i < names.length; ++i)
      if (names[i] in kw && kw[names[i]] !== "") {
         var v = parseFloat(kw[names[i]]);
         if (!isNaN(v)) return v;
      }
   return undefined;
}

function fmtExposure(s) { return parseFloat(s.toFixed(3)).toString() + "s"; }
// Night of a sub, for flats outside a session folder: the local time stamp in the file name
// if there is one, else the (UTC) DATE-OBS.
function dateOf(sub) {
   var m = /_(\d{8})-\d{6}_/.exec(File.extractName(sub.path));
   if (m) return m[1];
   var k = sub.raw["DATE-OBS"];
   m = k && /(\d{4})-(\d\d)-(\d\d)/.exec(k.value);
   if (!m) throw new Error("no date for the master flat: no DATE-OBS in " + sub.path);
   return m[1] + m[2] + m[3];
}

function fmtTemp(t) { var r = Math.round(t); return (r === 0 ? 0 : r) + "C"; }
function sensorOf(instr) {
   var m = /ASI\s*(\d+[A-Z]*)/i.exec(instr);
   return m ? m[1].toUpperCase() : instr.replace(/[^A-Za-z0-9]/g, "");
}

// Does a master's header agree with the flats? Returns "" if so, else the first difference.
// With strict, every value must be present; otherwise absent values are accepted.
function mismatch(h, s, strict) {
   var kw = h.kw;
   var checks = [
      ["GAIN", num(kw, ["GAIN"]), s.gain], ["OFFSET", num(kw, ["OFFSET"]), s.offset],
      ["XBINNING", num(kw, ["XBINNING", "CCDXBIN"]), s.xbin],
      ["YBINNING", num(kw, ["YBINNING", "CCDYBIN"]), s.ybin]];
   if (strict)
      checks.push(["EXPTIME", num(kw, ["EXPTIME", "EXPOSURE"]), s.exp],
                  ["SET-TEMP", num(kw, ["SET-TEMP", "SET_TEMP"]), s.temp]);
   if (h.width != s.w || h.height != s.h) return "size";
   if (kw["INSTRUME"] ? kw["INSTRUME"] != s.instr : strict) return "INSTRUME";
   for (var i = 0; i < checks.length; ++i) {
      var k = checks[i][0], have = checks[i][1], want = checks[i][2];
      if (have === undefined || want === undefined) { if (strict && have !== want) return k; }
      else if (Math.abs(have - want) > 0.001) return k;
   }
   return "";
}

function subfolders(dir) {
   var out = [], f = new FileFind;
   if (f.begin(dir + "/*"))
      do { if (f.isDirectory && f.name != "." && f.name != "..") out.push(dir + "/" + f.name); }
      while (f.next());
   return out;
}

// A matching master dark flat from the library (newest year first); failing that, the
// master bias in the session's masters folder (the current folder if there is none).
function findFlatCalibration(s, warnings) {
   var dirs = [];
   if (CFG.darkFlatLibrary) {
      dirs = subfolders(CFG.darkFlatLibrary).sort().reverse();
      dirs.push(CFG.darkFlatLibrary);
   }
   for (var i = 0; i < dirs.length; ++i) {
      var found = listSubs(dirs[i]).reverse().filter(function (p) {
         var h = readHeader(p);
         return /master\s*dark/i.test(h.kw["IMAGETYP"] || "") && mismatch(h, s, true) === "";
      });
      if (found.length) return { path: found[0], kind: "master dark flat" };
   }
   var why = "no master dark flat in " + (CFG.darkFlatLibrary || "(no library)") + " matches gain " + s.gain +
             ", offset " + s.offset + ", " + s.exp + "s, " + s.temp + "C";
   var rejected = [];
   var bias = listSubs(CFG.sessionMasters).filter(function (p) {
      if (!/^master_?bias/i.test(File.extractName(p))) return false;
      var d = mismatch(readHeader(p), s, false);
      if (d) rejected.push(File.extractNameAndExtension(p) + " (" + d + " differs)");
      return !d;
   });
   if (bias.length > 1)
      throw new Error(why + ", and several master biases fit in " + CFG.sessionMasters);
   if (!bias.length)
      throw new Error(why + ", and there is no usable master bias in " + CFG.sessionMasters +
                      (rejected.length ? ": " + rejected.join(", ") : ""));
   warnings.push(why + "; FALLING BACK to a master bias");
   return { path: bias[0], kind: "master bias (fallback)" };
}

// Subtract the master from every flat; returns the calibrated files, written to CFG.workDir.
function calibrateFlats(subs, master) {
   var C = new ImageCalibration;
   C.targetFrames = subs.map(function (x) { return [true, x.path]; });
   C.enableCFA = true;
   C.masterBiasEnabled = true;
   C.masterBiasPath = master;
   C.masterDarkEnabled = false;
   C.masterFlatEnabled = false;
   C.outputDirectory = CFG.workDir;
   C.outputExtension = ".xisf";
   C.outputPostfix = "_c";
   C.outputSampleFormat = ImageCalibration.prototype.f32;
   C.outputPedestal = 0;
   C.evaluateNoise = false;
   C.evaluateSignal = false;
   C.overwriteExistingFiles = true;
   C.noGUIMessages = true;
   log("calibrating " + subs.length + " flats with " + master);
   if (!C.executeGlobal()) throw new Error("ImageCalibration failed (see the PixInsight console)");
   var out = searchDirectory(CFG.workDir + "/*_c.xisf", false).sort();
   if (out.length != subs.length)
      throw new Error("calibrated " + out.length + " of " + subs.length + " flats");
   return out;
}

// --- Sanity check of a finished master -----------------------------------------
// Levels below are in 16-bit ADU. The limits are starting points, set from one camera
// (ASI533MC Pro) and few data sets: expect to tune them.

function samples(img) {
   var a = new Float32Array(img.width * img.height);
   img.getSamples(a);
   return a;
}

function medianOf(v) {
   v.sort(function (a, b) { return a - b; });
   return v[v.length >> 1];
}

// Count of pixels more than 1000 ADU above the median.
function hotCount(a, med) {
   var lim = med + 1000 / 65535, c = 0;
   for (var i = 0; i < a.length; ++i) if (a[i] > lim) ++c;
   return c;
}

// The newest earlier library master taken with the same settings, or null.
function previousMaster(s, outPath) {
   if (!CFG.library) return null;
   var dirs = subfolders(CFG.library).sort().reverse();
   dirs.push(CFG.library);
   var want = CFG.type == "bias" ? /master\s*bias/i : /master\s*dark/i;
   for (var i = 0; i < dirs.length; ++i) {
      var found = listSubs(dirs[i]).reverse().filter(function (p) {
         if (p == outPath) return false;
         var h = readHeader(p);
         return want.test(h.kw["IMAGETYP"] || "") && mismatch(h, s, true) === "";
      });
      if (found.length) return found[0];
   }
   return null;
}

// Bias, dark and dark flat: level, noise, evenness, banding, hot pixels.
function checkDarkLike(img, s, outPath, r) {
   var W = img.width, H = img.height, a = samples(img), med = img.median();
   var level = med * 65535, noise = 1.4826 * img.MAD() * 65535;
   var lim = CFG.type == "dark" ? { noise: 20, even: 10 } : { noise: 5, even: 5 };

   var block = [], bn = [], row = [], rn = [], col = [], cn = [];
   for (var y = 0; y < H; ++y)
      for (var x = 0; x < W; ++x) {
         var d = (a[y * W + x] - med) * 65535;
         if (Math.abs(d) >= 100) continue;   // hot and cold pixels are counted separately
         var b = 3 * Math.floor(3 * y / H) + Math.floor(3 * x / W);
         block[b] = (block[b] || 0) + d; bn[b] = (bn[b] || 0) + 1;
         row[y] = (row[y] || 0) + d;     rn[y] = (rn[y] || 0) + 1;
         col[x] = (col[x] || 0) + d;     cn[x] = (cn[x] || 0) + 1;
      }
   function spread(sum, n) {
      var m = [];
      for (var i = 0; i < sum.length; ++i) if (n[i]) m.push(sum[i] / n[i]);
      return Math.max.apply(null, m) - Math.min.apply(null, m);
   }
   var even = spread(block, bn), rows = spread(row, rn), cols = spread(col, cn);
   var hot = hotCount(a, med);
   r.metrics.push("level " + level.toFixed(1) + " ADU, noise " + noise.toFixed(2) +
                  ", unevenness " + even.toFixed(2) + ", banding rows " + rows.toFixed(2) +
                  " / columns " + cols.toFixed(2) + ", hot pixels " + hot);

   // The 533's bias level is 40 x OFFSET; other sensors differ, so they are not checked.
   if (sensorOf(s.instr) == "533MC" && s.offset !== undefined && Math.abs(level - 40 * s.offset) > 100)
      r.issues.push("level " + level.toFixed(0) + " ADU is far from the expected " +
                    (40 * s.offset) + " for offset " + s.offset + " (light leak, or wrong frames?)");
   if (noise > lim.noise) r.issues.push("noise " + noise.toFixed(1) + " ADU is above " + lim.noise);
   if (even > lim.even)
      r.issues.push("uneven by " + even.toFixed(1) + " ADU across the frame (gradient, glow or light leak)");
   if (Math.max(rows, cols) > lim.even)
      r.issues.push("banding: row or column averages differ by " + Math.max(rows, cols).toFixed(1) + " ADU");
   if (hot > 0.001 * a.length) r.issues.push(hot + " hot pixels, over 0.1% of the frame");

   var prev = previousMaster(s, outPath);
   if (!prev) { r.metrics.push("no earlier master with these settings to compare with"); return; }
   var w = ImageWindow.open(prev)[0];
   var pimg = w.mainView.image, pmed = pimg.median();
   var plevel = pmed * 65535, phot = hotCount(samples(pimg), pmed);
   w.forceClose();
   r.metrics.push("compared with " + File.extractNameAndExtension(prev) + ": level " +
                  plevel.toFixed(1) + " ADU, hot pixels " + phot);
   if (Math.abs(level - plevel) > 5)
      r.issues.push("level differs by " + (level - plevel).toFixed(1) + " ADU from the earlier master");
   if (Math.abs(hot - phot) > 50 && Math.max(hot, phot) > 2 * Math.min(hot, phot))
      r.issues.push("hot pixel count changed from " + phot + " to " + hot);
}

// Flats: brightness, clipping, and the shape of the illumination.
function checkFlat(img, s, r) {
   var W = img.width, H = img.height, a = samples(img);
   var pattern = /^[RGB]{4}$/.test(s.bayer) ? s.bayer : "";

   // Median of one Bayer position (every fourth pixel) inside a rectangle.
   function cell(i, x0, y0, w, h) {
      var v = [];
      for (var y = y0 + (i >> 1); y < y0 + h; y += 2)
         for (var x = x0 + (i & 1); x < x0 + w; x += 2) v.push(a[y * W + x]);
      return medianOf(v);
   }
   var levels = [0, 1, 2, 3].map(function (i) { return cell(i, 0, 0, W, H); });
   var top = Math.max.apply(null, levels);
   var clipped = 0;
   for (var i = 0; i < a.length; ++i) if (a[i] > 0.9) ++clipped;

   // Corners against the centre, on one channel (green if there is a Bayer pattern).
   var g = pattern ? pattern.indexOf("G") : 0;
   var bw = 2 * Math.floor(W / 20), bh = 2 * Math.floor(H / 20);
   var xr = 2 * Math.floor((W - bw) / 2), yr = 2 * Math.floor((H - bh) / 2);
   var centre = cell(g, 2 * Math.floor((W - bw) / 4), 2 * Math.floor((H - bh) / 4), bw, bh);
   var corners = [[0, 0], [xr, 0], [0, yr], [xr, yr]].map(function (c) {
      return cell(g, c[0], c[1], bw, bh) / centre;
   });
   var lo = Math.min.apply(null, corners), hi = Math.max.apply(null, corners);

   function pct(v) { return (100 * v).toFixed(1) + "%"; }
   r.metrics.push("levels " + levels.map(function (v, i) {
      return (pattern ? pattern.charAt(i) : "c" + i) + " " + pct(v);
   }).join(" / ") + " of full scale");
   r.metrics.push("corners " + pct(lo) + " to " + pct(hi) + " of centre");

   if (top < 0.15) r.issues.push("underexposed: brightest channel is only " + pct(top) + " of full scale");
   if (top > 0.8) r.issues.push("too bright: brightest channel is " + pct(top) + " of full scale");
   if (clipped > 0.0001 * a.length) r.issues.push(clipped + " pixels are at or near saturation");
   if (lo < 0.5) r.issues.push("a corner gets only " + pct(lo) + " of the centre's light (heavy vignetting)");
   if (hi > 1.02) r.issues.push("a corner is brighter than the centre (stray light?)");
   if (hi - lo > 0.1) r.issues.push("corners differ by " + pct(hi - lo) + " (tilt or one-sided light)");
}

// The saved file, read back: it must open and match the image that was integrated.
function checkSaved(img, outPath, r) {
   // Read with a file reader, not a window: a second window on the same file in a live
   // PixInsight could ask questions.
   var ff = new FileFormatInstance(new FileFormat(File.extractExtension(outPath).toLowerCase(), true, false));
   var d = ff.open(outPath, "verbosity 0"), f = new Image;
   if (!d || d.length < 1 || !ff.readImage(f)) { ff.close(); r.issues.push("the saved master can't be read back"); return; }
   ff.close();
   var same = f.width == img.width && f.height == img.height && f.numberOfChannels == img.numberOfChannels &&
              Math.abs(f.median() - img.median()) < 1e-6 && Math.abs(f.maximum() - img.maximum()) < 1e-6;
   var size = f.width + "x" + f.height + "x" + f.numberOfChannels;
   f.free();
   if (!same) r.issues.push("the saved master, read back (" + size + "), doesn't match the integrated image");
   else r.metrics.push("the saved master reads back the same (" + size + ")");
}

// Most of the rejected pixels should be hot pixels and cosmic rays. More than this share
// rejected means one or more subs differ from the rest (a light leak, a changing flat panel).
var REJECT_LIMIT_PCT = 2;

function checkRejection(res, r) {
   var pct = res.rejectedLowPct + res.rejectedHighPct;
   if (pct > REJECT_LIMIT_PCT)
      r.issues.push(pct.toFixed(2) + "% of the pixels were rejected (low " + res.rejectedLowPct.toFixed(2) +
                    "%, high " + res.rejectedHighPct.toFixed(2) + "%), over " + REJECT_LIMIT_PCT +
                    "%: some subs may differ from the rest; look at the rejection maps");
}

function checkMaster(img, s, outPath) {
   var r = { metrics: [], issues: [] };
   try {
      if (CFG.type == "flat") checkFlat(img, s, r);
      else checkDarkLike(img, s, outPath, r);
   } catch (e) {
      r.issues.push("the check itself failed: " + ((e && e.message) || e));
   }
   return r;
}

function main() {
   var res = { ok: false, warnings: [] };
   var P = null;
   try {
      if (CFG.live) Console.show();
      log("folder: " + CFG.dir);
      var files = listSubs(CFG.dir).filter(function (p) {
         return !/^master/i.test(File.extractName(p));
      });
      if (files.length < 3) throw new Error("need at least 3 subs, found " + files.length);
      log("reading headers of " + files.length + " subs");

      // --- Read and validate headers --------------------------------------------
      var groups = {}, problems = [], ccdTemps = [], subs = [];
      files.forEach(function (p, i) {
         progress(25 + 3 * i / files.length, "reading headers");
         var h = readHeader(p), kw = h.kw, name = File.extractNameAndExtension(p);
         var type = kw["IMAGETYP"] || "";
         if (!T.subType.test(type) || /master/i.test(type)) {
            problems.push(name + ": IMAGETYP is '" + type + "', not a " + T.label + " sub");
            return;
         }
         var s = {
            instr: kw["INSTRUME"], gain: num(kw, ["GAIN"]), offset: num(kw, ["OFFSET"]),
            exp: num(kw, ["EXPTIME", "EXPOSURE"]),
            setTemp: num(kw, ["SET-TEMP", "SET_TEMP"]), ccdTemp: num(kw, ["CCD-TEMP", "CCD_TEMP"]),
            xbin: num(kw, ["XBINNING", "CCDXBIN"]), ybin: num(kw, ["YBINNING", "CCDYBIN"]),
            bayer: kw["BAYERPAT"] || "", w: h.width, h: h.height, ch: h.channels,
            filter: kw["FILTER"] || ""
         };
         var missing = [];
         if (!s.instr) missing.push("INSTRUME");
         if (s.gain === undefined) missing.push("GAIN");
         if (T.needsExposure && s.exp === undefined) missing.push("EXPTIME/EXPOSURE");
         if (s.setTemp === undefined && s.ccdTemp === undefined) missing.push("SET-TEMP/CCD-TEMP");
         if (CFG.type == "flat" && !s.filter) missing.push("FILTER");
         if (missing.length) { problems.push(name + ": missing " + missing.join(", ")); return; }
         s.temp = s.setTemp !== undefined ? s.setTemp : Math.round(s.ccdTemp);
         if (s.ccdTemp !== undefined) ccdTemps.push(s.ccdTemp);
         var sig = "camera=" + s.instr + " gain=" + s.gain + " offset=" + s.offset + " exp=" + s.exp +
                   "s temp=" + s.temp + "C bin=" + s.xbin + "x" + s.ybin + " size=" + s.w + "x" + s.h +
                   "x" + s.ch + " bayer=" + s.bayer;
         if (CFG.type == "flat") sig += " filter=" + s.filter;
         (groups[sig] = groups[sig] || []).push(name);
         subs.push({ path: p, s: s, raw: h.raw });
      });
      if (problems.length) throw new Error("subs rejected:\n  " + problems.join("\n  "));
      var sigs = Object.keys(groups);
      if (sigs.length > 1)
         throw new Error("subs do not all match:\n" + sigs.map(function (g) {
            return "  " + groups[g].length + " x " + g + "  (e.g. " + groups[g][0] + ")";
         }).join("\n"));

      var s0 = subs[0].s, n = subs.length;
      if (s0.setTemp === undefined)
         res.warnings.push("no SET-TEMP keyword: temperature taken from CCD-TEMP, rounded");
      if (ccdTemps.length) {
         var tmin = Math.min.apply(null, ccdTemps), tmax = Math.max.apply(null, ccdTemps);
         res.ccdTempRange = [tmin, tmax];
         if (Math.max(Math.abs(tmin - s0.temp), Math.abs(tmax - s0.temp)) > 2)
            res.warnings.push("measured CCD-TEMP strays more than 2C from " + s0.temp + "C (" +
                              tmin + " to " + tmax + ")");
      }

      // --- Name and output path -----------------------------------------------
      var flat = CFG.type == "flat", parts;
      if (flat)
         parts = [T.prefix, "FILTER", s0.filter.replace(/[^A-Za-z0-9-]/g, "-"),
                  CFG.date || dateOf(subs[0])];
      else {
         parts = [T.prefix, CFG.year, sensorOf(s0.instr), "gain" + Math.round(s0.gain)];
         if (T.needsExposure) parts.push(fmtExposure(s0.exp));
         parts.push(fmtTemp(s0.temp));
      }
      var name = parts.join("_") + ".xisf";
      var outPath = CFG.outDir + "/" + name;
      res.name = name; res.path = outPath; res.n = n; res.signature = sigs[0];
      if (File.exists(outPath)) throw new Error("master already exists, not overwriting: " + outPath);

      // --- Rejection algorithm by frame count ---------------------------------
      var rej;
      if (n <= 6) rej = { alg: II.PercentileClip,      label: "Percentile clip",       lo: 0.2, hi: 0.1 };
      else        rej = { alg: II.WinsorizedSigmaClip, label: "Winsorized sigma clip", lo: 4,   hi: 3 };
      res.rejection = rej.label + " (low " + rej.lo + ", high " + rej.hi + ")";
      log(n + " subs match: " + sigs[0]);
      log("master: " + outPath);
      log("rejection: " + res.rejection);

      var cal = null;
      if (flat) {
         cal = findFlatCalibration(s0, res.warnings);
         res.calibration = cal.kind + ": " + cal.path;
         log("calibration: " + res.calibration);
      }

      if (CFG.dryRun) { res.ok = true; res.dryRun = true; return res; }

      // --- Integrate -----------------------------------------------------------
      P = new ImageIntegration;
      if (flat) progress(28, "calibrating " + n + " flats");
      var inputs = flat ? calibrateFlats(subs, cal.path) : subs.map(function (x) { return x.path; });
      P.images = inputs.map(function (p) { return [true, p, "", ""]; });
      P.combination = II.Average;
      P.weightMode = II.DontCare;
      P.normalization = flat ? II.Multiplicative : II.NoNormalization;
      P.rejection = rej.alg;
      P.rejectionNormalization = flat ? II.EqualizeFluxes : II.NoRejectionNormalization;
      if (rej.alg == II.PercentileClip)  { P.pcClipLow = rej.lo;    P.pcClipHigh = rej.hi; }
      else                               { P.sigmaLow = rej.lo;     P.sigmaHigh = rej.hi; }
      P.clipLow = true;           P.clipHigh = true;
      P.rangeClipLow = false;     P.rangeClipHigh = false;
      P.mapRangeRejection = false; P.reportRangeRejection = false;
      P.largeScaleClipLow = false; P.largeScaleClipHigh = false;
      P.generateIntegratedImage = true;
      P.generate64BitResult = false;
      P.generateDrizzleData = false;
      P.generateRejectionMaps = true;
      P.generateSlopeMaps = false;
      P.subtractPedestals = false;
      P.truncateOnOutOfRange = false;
      P.evaluateNoise = true;
      P.evaluateSNR = false;
      P.closePreviousImages = false;
      P.autoMemorySize = true;
      P.useCache = !flat;   // calibrated flats are temporary
      P.noGUIMessages = true;
      P.showImages = CFG.live;
      log("integrating...");
      progress(flat ? 38 : 28, "integrating " + n + " subs");
      if (!P.executeGlobal()) throw new Error("ImageIntegration failed (see the PixInsight console)");

      var w = ImageWindow.windowById(P.integrationImageId);
      if (w.isNull) throw new Error("integrated image not found");

      // --- Header: keep ImageIntegration's keywords, add the acquisition ones --
      var own = ["IMAGETYP", "NCOMBINE", "CCD-TEMP"];
      var carry = ["INSTRUME", "GAIN", "OFFSET", "EGAIN", "EXPTIME", "EXPOSURE", "SET-TEMP",
                   "FILTER", "FOCALLEN", "TELESCOP", "XBINNING", "YBINNING", "XPIXSZ", "YPIXSZ", "BAYERPAT", "CREATOR", "DATE-OBS"];
      var r0 = subs[0].raw;
      var present = carry.filter(function (k) { return k in r0; });
      var kws = w.keywords.filter(function (k) {
         var nm = k.name.trim().toUpperCase();
         return own.indexOf(nm) < 0 && present.indexOf(nm) < 0;
      });
      kws.push(new FITSKeyword("IMAGETYP", T.masterType, T.masterComment));
      kws.push(new FITSKeyword("NCOMBINE", n.toString(), "Number of integrated subs"));
      if (ccdTemps.length) {
         var mean = ccdTemps.reduce(function (a, b) { return a + b; }, 0) / ccdTemps.length;
         kws.push(new FITSKeyword("CCD-TEMP", format("%.2f", mean), "Mean sensor temperature of subs (C)"));
      }
      present.forEach(function (k) {
         var o = r0[k];
         kws.push(new FITSKeyword(o.name.trim(), o.value, o.comment));
      });
      if (cal)
         kws.push(new FITSKeyword("HISTORY", "",
                  "Flats calibrated with " + File.extractNameAndExtension(cal.path)));
      w.keywords = kws;

      progress(80, "saving the master");
      if (!w.saveAs(outPath, false, false, false, false))
         throw new Error("could not save " + outPath);
      log("saved " + outPath);

      // --- Report ------------------------------------------------------------
      var img = w.mainView.image;
      var totalPx = P.totalPixels > 0 ? P.totalPixels : n * img.width * img.height;
      res.median = img.median();
      res.mad = img.MAD();
      res.min = img.minimum();
      res.max = img.maximum();
      res.noise = P.finalNoiseEstimateRK;
      res.rejectedLowPct = 100 * P.totalRejectedLowRK / totalPx;
      res.rejectedHighPct = 100 * P.totalRejectedHighRK / totalPx;
      res.ok = true;
      if (CFG.check) {
         log("checking the master...");
         progress(82, "checking the master");
         res.analysis = checkMaster(img, s0, outPath);
         checkRejection(res, res.analysis);
         try { checkSaved(img, outPath, res.analysis); }
         catch (e) { res.analysis.issues.push("reading back the saved master failed: " + ((e && e.message) || e)); }
         res.analysis.issues.forEach(function (x) { log("CHECK: " + x); });
      }

      if (CFG.live) {
         // Leave the master and rejection maps open for inspection, with a display stretch.
         w.mainView.id = name.replace(/\.xisf$/, "").replace(/[^A-Za-z0-9_]/g, "_");
         var med = res.median, c0 = Math.max(0, med - 2.8 * 1.4826 * res.mad);
         var stf = new ScreenTransferFunction;
         stf.STF = [[Math.mtf(0.25, med - c0), c0, 1, 0, 1], [0.5, 0, 1, 0, 1],
                    [0.5, 0, 1, 0, 1], [0.5, 0, 1, 0, 1]];
         stf.executeOn(w.mainView);
         w.show(); w.zoomToFit();
      }
   } catch (e) {
      res.ok = false;
      res.error = (e && e.message) ? e.message : String(e);
      log("ERROR: " + res.error);
   } finally {
      if (P && !CFG.live)
         [P.integrationImageId, P.lowRejectionMapImageId, P.highRejectionMapImageId,
          P.slopeMapImageId].forEach(function (id) {
            if (id) { var x = ImageWindow.windowById(id); if (!x.isNull) x.forceClose(); }
         });
   }
   return res;
}

writeResult(main());
