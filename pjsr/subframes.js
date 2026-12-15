// subframes.js — body of the PixInsight (PJSR) script run by bin/pi-reject-subframes.sh.
// Not runnable on its own: the wrapper prepends "#engine v8" and a line defining
//   var CFG = { files, masters: {bias, dark, flat}, template, workDir, batch, scale, gain,
//               bits, midnight, approval, weighting, csvPath, resultPath, progressPath };
// and runs it from a command script that has opened the process icons first.
//
// The frames go through calibration as WBPP calibrates lights, a batch at a time, into
// CFG.workDir: ImageCalibration with the session's masters, CosmeticCorrection from the
// process icon CFG.template, Debayer (VNG). SubframeSelector measures each calibrated batch
// (routine: Measure subframes), and the batch's files are deleted. The original frames are
// only read.
//
// SubframeSelector evaluates the approval and weighting expressions only in its Expressions
// window, not when a script runs it, so this script evaluates them the way that window does:
//   - FWHM and its dispersion in arcseconds, Median and Noise in electrons;
//   - XSigma = (X - median of X) / (mean absolute deviation of X from that median),
//     XMin, XMax and XMedian over all the frames measured.
// It writes the measurements CSV to CFG.csvPath, with the original frames' paths, and a JSON
// result to CFG.resultPath for the wrapper, which writes the rejection list.

function writeJSON(path, obj) {
   var f = new File;
   f.createForWriting(path);
   f.outTextLn(JSON.stringify(obj));
   f.close();
}

function progress(pct, label) {
   if (!CFG.progressPath) return;
   var f = new File;
   f.createForWriting(CFG.progressPath);
   f.outTextLn(Math.round(pct) + " " + label);
   f.close();
}

// SubframeSelector's measurements table: column of each expression variable.
var COLUMNS = {
   FWHM: 5, Eccentricity: 6, PSFSignalWeight: 7, SNRWeight: 9, Median: 10, MedianMeanDev: 11,
   Noise: 12, NoiseRatio: 13, Stars: 14, StarResidual: 15, FWHMMeanDev: 16,
   EccentricityMeanDev: 17, StarResidualMeanDev: 18, Azimuth: 19, Altitude: 20, PSFFlux: 21,
   PSFFluxPower: 22, PSFTotalMeanFlux: 23, PSFTotalMeanPowerFlux: 24, PSFCount: 25, MStar: 26,
   NStar: 27, PSFSNR: 28, PSFScale: 29, PSFScaleSNR: 30
};
var ALIASES = { PSFSignal: "PSFSignalWeight", SNR: "SNRWeight" };

function median(a) {
   var s = a.slice().sort(function (x, y) { return x - y; });
   var n = s.length;
   return n == 0 ? 0 : (n % 2 ? s[(n - 1) / 2] : (s[n / 2 - 1] + s[n / 2]) / 2);
}

// Split an expression at its top-level "&&", to report which conditions a frame fails.
function conditions(expr) {
   var parts = [], depth = 0, start = 0;
   for (var i = 0; i < expr.length; ++i) {
      var c = expr[i];
      if (c == "(") ++depth;
      else if (c == ")") --depth;
      else if (depth == 0 && c == "&" && expr[i + 1] == "&") {
         parts.push(expr.slice(start, i).trim());
         start = i + 2;
         ++i;
      }
   }
   parts.push(expr.slice(start).trim());
   return parts.filter(function (p) { return p.length > 0; });
}

// The measurements as the Measurements window's "Export the table as a CSV file" writes them
// (a script cannot press that button): the settings, the expressions, then a row per frame.
var CSV_COLUMNS = [
   ["Weight", "weight"], ["PSF Signal Weight", "PSFSignalWeight"], ["PSF SNR", "PSFSNR"],
   ["PSF Scale", "PSFScale"], ["PSF Scale SNR", "PSFScaleSNR"], ["PSF Count", "PSFCount"],
   ["SNR", "SNRWeight"], ["FWHM", "FWHM"], ["Eccentricity", "Eccentricity"],
   ["Altitude", "Altitude"], ["Azimuth", "Azimuth"], ["Median", "Median"],
   ["Median Mean Deviation", "MedianMeanDev"], ["Noise", "Noise"], ["Noise Ratio", "NoiseRatio"],
   ["Stars", "Stars"], ["Star Residual", "StarResidual"], ["PSF Total Flux", "PSFFlux"],
   ["PSF Total Power Flux", "PSFFluxPower"], ["PSF Total Mean Flux", "PSFTotalMeanFlux"],
   ["PSF Total Mean Power Flux", "PSFTotalMeanPowerFlux"], ["FWHM Mean Deviation", "FWHMMeanDev"],
   ["Eccentricity Mean Deviation", "EccentricityMeanDev"],
   ["Star Residual Mean Deviation", "StarResidualMeanDev"]
];

function writeCSV(P, out, indexOf) {
   function q(t) { return '"' + String(t).replace(/"/g, '""') + '"'; }
   var max = Math.pow(2, CFG.bits) - 1;
   var lines = [
      "Subframe Scale," + P.subframeScale.toFixed(5),
      "Camera Gain," + P.cameraGain.toFixed(5),
      "Camera Resolution," + q(CFG.bits + "-bit [0," + max + "]"),
      "Site Local Midnight," + P.siteLocalMidnight,
      "Scale Unit," + q("Arcseconds (arcsec)"),
      "Data Unit," + q("Electrons (e-)"),
      "Trimming Factor," + P.trimmingFactor.toFixed(2),
      "Structure Layers," + P.structureLayers,
      "Noise Layers," + P.noiseLayers,
      "Hot Pixel Filter Radius," + P.hotPixelFilterRadius,
      "Sensitivity," + P.sensitivity.toFixed(5),
      "Peak Response," + P.peakResponse.toFixed(3),
      "Maximum Star Distortion," + P.maxDistortion.toFixed(3),
      "Upper Limit," + P.upperLimit.toFixed(3),
      "Pedestal," + P.pedestal,
      "Subframe Region," + [P.roiX0, P.roiY0, P.roiX1, P.roiY1].join(","),
      "PSF Type," + q("Moffat beta = 4"),
      "Circular PSF," + (P.psfFitCircular ? "true" : "false"),
      "Approval expression," + q(CFG.approval),
      "Weighting expression," + q(CFG.weighting),
      ["Index", "Approved", "Locked", "File"].concat(CSV_COLUMNS.map(function (c) { return c[0]; })).join(",")
   ];
   out.forEach(function (o) {
      lines.push([indexOf[o.path], o.approved ? "true" : "false", "false", q(o.path)].concat(
         CSV_COLUMNS.map(function (c) { return o[c[1]].toExponential(6); })).join(","));
   });
   var f = new File;
   f.createForWriting(CFG.csvPath);
   f.outText(lines.join("\n") + "\n");
   f.close();
}

function removeFiles(paths) {
   paths.forEach(function (p) { try { if (File.exists(p)) File.remove(p); } catch (e) {} });
}

// Calibrate a batch of frames into CFG.workDir. Returns { original: calibrated path } of
// the frames that came through all three steps; the intermediate files are deleted.
var calibrationErrors = [];

function calibrate(files) {
   var dir = CFG.workDir;
   function outputs(inputs, postfix) {
      var map = {};
      inputs.forEach(function (f) {
         var p = dir + "/" + File.extractName(f) + postfix + ".xisf";
         if (File.exists(p)) map[f] = p;
      });
      return map;
   }
   function values(map) { return Object.keys(map).map(function (k) { return map[k]; }); }
   function targets(paths) { return paths.map(function (p) { return [true, p]; }); }

   var IC = new ImageCalibration;
   IC.targetFrames = targets(files);
   IC.enableCFA = true;
   IC.masterBiasEnabled = !!CFG.masters.bias;
   IC.masterBiasPath = CFG.masters.bias || "";
   IC.masterDarkEnabled = true;
   IC.masterDarkPath = CFG.masters.dark;
   IC.masterFlatEnabled = true;
   IC.masterFlatPath = CFG.masters.flat;
   IC.calibrateBias = true;
   IC.calibrateDark = !!CFG.masters.bias;
   IC.calibrateFlat = false;
   IC.optimizeDarks = false;
   IC.separateCFAFlatScalingFactors = true;
   IC.flatScaleClippingFactor = 0.05;
   IC.outputPedestalMode = ImageCalibration.OutputPedestal_Auto;
   IC.evaluateNoise = IC.evaluateSignal = false;
   IC.outputDirectory = dir;
   IC.outputExtension = ".xisf";
   IC.outputPrefix = "";
   IC.outputPostfix = "_c";
   IC.outputSampleFormat = ImageCalibration.f32;
   IC.overwriteExistingFiles = true;
   IC.onError = ImageCalibration.Continue;
   console.beginLog();
   IC.executeGlobal();
   var log = console.endLog().toString();
   var c = outputs(files, "_c");
   if (Object.keys(c).length == 0) {
      // Keep ImageCalibration's first error, for the wrapper to report.
      var m = log.match(/\*\*\* Error: ([^\n]*)/);
      if (m && calibrationErrors.indexOf(m[1]) < 0) calibrationErrors.push(m[1]);
      return {};
   }

   var CC = ProcessInstance.fromIcon(CFG.template);
   if (CC == null || !(CC instanceof CosmeticCorrection))
      throw new Error("no CosmeticCorrection process icon named '" + CFG.template + "'");
   CC.targetFrames = targets(values(c));
   CC.outputDir = dir;
   CC.outputExtension = ".xisf";
   CC.prefix = "";
   CC.postfix = "_cc";
   CC.overwrite = true;
   CC.cfa = true;
   CC.executeGlobal();
   var cc = {};
   for (var f in c) {
      var p = dir + "/" + File.extractName(c[f]) + "_cc.xisf";
      if (File.exists(p)) cc[f] = p;
   }
   removeFiles(values(c));
   if (Object.keys(cc).length == 0) return {};

   var DB = new Debayer;
   DB.targetItems = targets(values(cc));
   DB.cfaPattern = Debayer.Auto;
   DB.debayerMethod = Debayer.VNG;
   DB.evaluateNoise = DB.evaluateSignal = false;
   DB.outputRGBImages = true;
   DB.outputSeparateChannels = false;
   DB.outputDirectory = dir;
   DB.outputExtension = ".xisf";
   DB.outputPostfix = "_d";
   DB.overwriteExistingFiles = true;
   DB.onError = Debayer.OnError_Continue;
   DB.executeGlobal();
   var d = {};
   for (var g in cc) {
      var q = dir + "/" + File.extractName(cc[g]) + "_d.xisf";
      if (File.exists(q)) d[g] = q;
   }
   removeFiles(values(cc));
   return d;
}

function main() {
   var resolution = SubframeSelector["Bits" + CFG.bits];
   if (resolution === undefined) throw new Error("no SubframeSelector resolution for " + CFG.bits + " bits");
   if (!File.directoryExists(CFG.workDir)) File.createDirectory(CFG.workDir, true);

   var P = null, measurements = [], notCalibrated = [], notMeasured = [];
   var n = CFG.files.length;
   for (var b = 0; b < n; b += CFG.batch) {
      var files = CFG.files.slice(b, b + CFG.batch);
      var last = Math.min(b + CFG.batch, n);
      progress(100 * b / n, "calibrating frames " + (b + 1) + "-" + last + " of " + n);
      var cal = calibrate(files);
      var original = {};
      for (var f in cal) original[cal[f]] = f;
      files.forEach(function (f) { if (!cal[f]) notCalibrated.push(f); });
      var paths = Object.keys(original);
      if (paths.length == 0) continue;

      progress(100 * (b + 0.7 * (last - b)) / n, "measuring frames " + (b + 1) + "-" + last + " of " + n);
      P = new SubframeSelector;
      P.routine = SubframeSelector.MeasureSubframes;
      P.nonInteractive = true;
      P.subframes = paths.map(function (p) { return [true, p, "", ""]; });
      P.subframeScale = CFG.scale;
      P.cameraGain = CFG.gain;
      P.cameraResolution = resolution;
      P.siteLocalMidnight = CFG.midnight;
      P.scaleUnit = SubframeSelector.ArcSeconds;
      P.dataUnit = SubframeSelector.Electron;
      P.approvalExpression = CFG.approval;
      P.weightingExpression = CFG.weighting;
      P.onError = SubframeSelector.Continue;
      P.executeGlobal();
      var seen = {};
      P.measurements.forEach(function (r) {
         if (!original[r[3]]) return;
         seen[r[3]] = true;
         var copy = r.slice();
         copy[3] = original[r[3]];
         measurements.push(copy);
      });
      paths.forEach(function (p) { if (!seen[p]) notMeasured.push(original[p]); });
      removeFiles(paths);
   }
   if (measurements.length == 0)
      throw new Error("none of the frames could be calibrated and measured"
                      + (calibrationErrors.length ? ": " + calibrationErrors.join("; ") : ""));
   progress(98, "evaluating the expressions");

   // Measurements in the expression units, in the order of CFG.files.
   var order = {};
   CFG.files.forEach(function (f, i) { order[f] = i; });
   measurements.sort(function (x, y) { return order[x[3]] - order[y[3]]; });
   var electrons = (Math.pow(2, CFG.bits) - 1) * CFG.gain;
   var indexOf = {};
   var rows = measurements.map(function (r, i) {
      indexOf[r[3]] = i + 1;
      var v = { path: r[3] };
      for (var name in COLUMNS) {
         var x = r[COLUMNS[name]];
         v[name] = (typeof x == "number" && isFinite(x)) ? x : 0;
      }
      v.FWHM *= CFG.scale;
      v.FWHMMeanDev *= CFG.scale;
      v.Median *= electrons;
      v.MedianMeanDev *= electrons;
      v.Noise *= electrons;
      return v;
   });

   // Set statistics.
   var names = Object.keys(COLUMNS);
   names.forEach(function (name) {
      var xs = rows.map(function (v) { return v[name]; });
      var med = median(xs);
      var dev = xs.reduce(function (s, x) { return s + Math.abs(x - med); }, 0) / xs.length;
      var min = Math.min.apply(null, xs), max = Math.max.apply(null, xs);
      rows.forEach(function (v) {
         v[name + "Sigma"] = dev > 0 ? (v[name] - med) / dev : 0;
         v[name + "Min"] = min;
         v[name + "Max"] = max;
         v[name + "Median"] = med;
      });
   });

   // The expressions, as functions of every variable.
   var vars = Object.keys(rows[0]).filter(function (k) { return k != "path"; });
   var aliasNames = [];
   for (var a in ALIASES)
      ["", "Sigma", "Min", "Max", "Median"].forEach(function (s) {
         aliasNames.push([a + s, ALIASES[a] + s]);
      });
   var argNames = vars.concat(aliasNames.map(function (p) { return p[0]; }), ["Index"]);
   function compile(expr) {
      return new Function(argNames.join(","), "return (" + expr + ");");
   }
   function args(v, i) {
      return vars.map(function (k) { return v[k]; })
         .concat(aliasNames.map(function (p) { return v[p[1]]; }), [i]);
   }
   var approve = conditions(CFG.approval).map(function (c) { return { text: c, fn: compile(c) }; });
   var weight = compile(CFG.weighting);

   var out = rows.map(function (v, i) {
      var a = args(v, i);
      var failing = approve.filter(function (c) { return !c.fn.apply(null, a); }).map(function (c) { return c.text; });
      var w = weight.apply(null, a);
      var o = { path: v.path, approved: failing.length == 0, failing: failing,
                weight: (typeof w == "number" && isFinite(w)) ? w : 0 };
      vars.forEach(function (k) { o[k] = v[k]; });
      return o;
   });
   writeCSV(P, out, indexOf);
   return { ok: true, rows: out, notCalibrated: notCalibrated, notMeasured: notMeasured,
            calibrationErrors: calibrationErrors };
}

try {
   writeJSON(CFG.resultPath, main());
} catch (e) {
   writeJSON(CFG.resultPath, { ok: false, error: String(e.message || e) });
}
