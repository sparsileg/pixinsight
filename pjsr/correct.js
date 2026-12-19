// correct.js — body of the PixInsight (PJSR) script run by bin/pi-correct.sh, in a PixInsight
// that has the project loaded. Not runnable on its own: the wrapper prepends a line defining CFG:
//   var CFG = { view, bxt, spfc, narrowband, bandwidth, resultPath, progressPath };
// It runs BlurXTerminator (correct only) and SpectrophotometricFluxCalibration on the view, in
// that order, and writes a JSON result to CFG.resultPath. The wrapper saves the project only
// when the result says ok, so a step that fails leaves the project as it was.

function writeResult(o) {
   var f = new File;
   f.createForWriting(CFG.resultPath);
   f.outTextLn(JSON.stringify(o));
   f.close();
}

function progress(percent, label) {
   if (!CFG.progressPath) return;
   var f = new File;
   f.createForWriting(CFG.progressPath);
   f.outTextLn(Math.round(percent) + " " + label);
   f.close();
}

function xmlText(s) {
   return s.replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"')
           .replace(/&apos;/g, "'").replace(/&amp;/g, "&");
}

// A PixInsight started with -n runs in a slot of its own, whose settings don't have the Gaia
// database files chosen in the Gaia process of the usual PixInsight (slot 1). Give this one the
// same files, read from slot 1's settings. Returns the data releases configured.
function configureGaia() {
   if (CoreApplication.instance == 1) return [];
   var path = CoreApplication.configDirPath + "/core-001-pxi.settings";
   if (!File.exists(path)) return [];
   var text = File.readTextFile(path);
   var re = /<v k="(E?)DR(\d)(SP|PT|BVR)?DatabaseFilePath\d+" t="s">([^<]*)</g;
   var byRelease = {}, order = [], m;
   while ((m = re.exec(text)) !== null) {
      var key = m[1] + m[2] + (m[3] ? "_" + m[3] : "");
      if (!byRelease[key]) { byRelease[key] = []; order.push(key); }
      byRelease[key].push([xmlText(m[4])]);
   }
   var done = [];
   order.forEach(function (key) {
      var G = new Gaia;
      var release = G["DataRelease_" + key];
      if (release === undefined) return;
      G.command = "configure";
      G.dataRelease = release;
      G.databaseFilePaths = byRelease[key];
      if (G.executeGlobal()) done.push(key.replace("_", "/"));
   });
   return done;
}

function main() {
   var res = { ok: false, view: CFG.view, steps: [], views: [] };
   var w = null, start = 0;
   console.beginLog();
   try {
      var all = ImageWindow.windows;
      for (var i = 0; i < all.length; ++i) res.views.push(all[i].mainView.id);
      var v = View.viewById(CFG.view);
      if (v.isNull || !v.isMainView)
         throw new Error("the project has no image " + CFG.view);
      w = v.window;
      start = v.historyIndex;

      if (CFG.bxt) {
         progress(10, "BlurXTerminator (correct only)");
         var t0 = Date.now();
         var B = new BlurXTerminator;
         B.correct_only = true;
         res.failedIn = "BlurXTerminator";
         if (!B.executeOn(v)) throw new Error("BlurXTerminator failed");
         res.steps.push({ name: "BlurXTerminator, correct only", seconds: (Date.now() - t0) / 1000 });
      }

      if (CFG.spfc) {
         progress(60, "SpectrophotometricFluxCalibration");
         if (!w.hasAstrometricSolution)
            throw new Error(CFG.view + " has no astrometric solution: run ImageSolver on it first");
         res.gaia = configureGaia();
         var t1 = Date.now();
         var S = new SpectrophotometricFluxCalibration;
         S.narrowbandMode = !!CFG.narrowband;
         if (CFG.narrowband && CFG.bandwidth) {
            var bw = parseFloat(CFG.bandwidth);
            S.grayFilterBandwidth = S.redFilterBandwidth = S.greenFilterBandwidth = S.blueFilterBandwidth = bw;
         }
         res.failedIn = "SpectrophotometricFluxCalibration";
         if (!S.executeOn(v)) throw new Error("SpectrophotometricFluxCalibration failed");
         res.steps.push({ name: "SpectrophotometricFluxCalibration", seconds: (Date.now() - t1) / 1000,
                          filters: CFG.narrowband
                             ? ["Ha " + S.redFilterWavelength + " nm", "OIII " + S.greenFilterWavelength + " nm",
                                S.redFilterBandwidth + " nm wide"]
                             : [S.redFilterName, S.greenFilterName, S.blueFilterName],
                          catalog: S.catalogId });
      }
      progress(95, "saving the project");
      res.ok = true;
      delete res.failedIn;
   } catch (e) {
      res.error = (e && e.message) ? e.message : String(e);
      // Undo what was done, as well: the wrapper doesn't save the project, but this keeps a
      // half-done view out of anything else that might.
      if (w && !w.isNull) {
         var n = w.mainView.historyIndex - start;
         if (n > 0) w.undo(n);
      }
   }
   var log = console.endLog().toString().replace(/<[^>]*>/g, "").split("\n");
   if (!res.ok && res.failedIn) res.log = log.slice(-40).join("\n");
   return res;
}

writeResult(main());
