// make-master.js — body of the PixInsight (PJSR) script run by bin/pi-make-master.sh.
// Not runnable on its own: the wrapper prepends a line defining CFG:
//   var CFG = { type: "bias"|"dark"|"darkflat"|"flat", dir, outDir, year, dryRun, live, resultPath };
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
      files.forEach(function (p) {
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
