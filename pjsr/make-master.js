// make-master.js — body of the PixInsight (PJSR) script run by bin/make-master.sh.
// Not runnable on its own: the wrapper prepends a line defining CFG:
//   var CFG = { type: "bias"|"dark"|"darkflat", dir, outDir, year, dryRun, live, resultPath };
// It validates the subs, integrates them with ImageIntegration, saves the master, and writes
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
               needsExposure: true }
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
function fmtTemp(t) { var r = Math.round(t); return (r === 0 ? 0 : r) + "C"; }
function sensorOf(instr) {
   var m = /ASI\s*(\d+[A-Z]*)/i.exec(instr);
   return m ? m[1].toUpperCase() : instr.replace(/[^A-Za-z0-9]/g, "");
}

function main() {
   var res = { ok: false, warnings: [] };
   var P = null;
   try {
      if (CFG.live) Console.show();
      log("folder: " + CFG.dir);
      var files = listSubs(CFG.dir);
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
            bayer: kw["BAYERPAT"] || "", w: h.width, h: h.height, ch: h.channels
         };
         var missing = [];
         if (!s.instr) missing.push("INSTRUME");
         if (s.gain === undefined) missing.push("GAIN");
         if (T.needsExposure && s.exp === undefined) missing.push("EXPTIME/EXPOSURE");
         if (s.setTemp === undefined && s.ccdTemp === undefined) missing.push("SET-TEMP/CCD-TEMP");
         if (missing.length) { problems.push(name + ": missing " + missing.join(", ")); return; }
         s.temp = s.setTemp !== undefined ? s.setTemp : Math.round(s.ccdTemp);
         if (s.ccdTemp !== undefined) ccdTemps.push(s.ccdTemp);
         var sig = "camera=" + s.instr + " gain=" + s.gain + " offset=" + s.offset + " exp=" + s.exp +
                   "s temp=" + s.temp + "C bin=" + s.xbin + "x" + s.ybin + " size=" + s.w + "x" + s.h +
                   "x" + s.ch + " bayer=" + s.bayer;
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
      var parts = [T.prefix, CFG.year, sensorOf(s0.instr), "gain" + Math.round(s0.gain)];
      if (T.needsExposure) parts.push(fmtExposure(s0.exp));
      parts.push(fmtTemp(s0.temp));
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

      if (CFG.dryRun) { res.ok = true; res.dryRun = true; return res; }

      // --- Integrate -----------------------------------------------------------
      P = new ImageIntegration;
      P.images = subs.map(function (x) { return [true, x.path, "", ""]; });
      P.combination = II.Average;
      P.weightMode = II.DontCare;
      P.normalization = II.NoNormalization;
      P.rejection = rej.alg;
      P.rejectionNormalization = II.NoRejectionNormalization;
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
      P.useCache = true;
      P.noGUIMessages = true;
      P.showImages = CFG.live;
      log("integrating...");
      if (!P.executeGlobal()) throw new Error("ImageIntegration failed (see the PixInsight console)");

      var w = ImageWindow.windowById(P.integrationImageId);
      if (w.isNull) throw new Error("integrated image not found");

      // --- Header: keep ImageIntegration's keywords, add the acquisition ones --
      var own = ["IMAGETYP", "NCOMBINE", "CCD-TEMP"];
      var carry = ["INSTRUME", "GAIN", "OFFSET", "EGAIN", "EXPTIME", "EXPOSURE", "SET-TEMP",
                   "XBINNING", "YBINNING", "XPIXSZ", "YPIXSZ", "BAYERPAT", "CREATOR", "DATE-OBS"];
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
