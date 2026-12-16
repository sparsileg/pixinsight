// wbpp-load.js — load a set of files into WBPP and run it. Part of pi-wbpp.sh, which puts
// "#engine v8", "var CFG = {...};" and the #include of WBPP's BPP-Main.js above this file.
//
// WBPP's automation parameters can't set cosmetic correction or drizzle per group, so this
// replaces the few BPP functions that read the command line and lets WBPP do the rest.
//
// CFG.mode: "run" executes WBPP, "gui" opens its window with the files loaded, "check" only
// reports the groups.

function writeJSON(path, obj) {
   var f = new File;
   f.createForWriting(path);
   f.outTextLn(JSON.stringify(obj));
   f.close();
}

function writeProgress(pct, label) {
   if (!CFG.progressPath) return;
   try {
      var f = new File;
      f.createForWriting(CFG.progressPath);
      f.outTextLn(Math.round(pct) + " " + label);
      f.close();
   } catch (e) {}
}

// Every new light group: Automatic cosmetic correction off, template set ("apply to all").
var defaultCC = FrameGroup.prototype.setDefaultCosmeticCorrectionData;
FrameGroup.prototype.setDefaultCosmeticCorrectionData = function () {
   defaultCC.call(this);
   if (this.imageType == ImageType.Light) {
      this.ccData.enabled = false;
      this.ccData.CCTemplate = CFG.template;
   }
};

// Every light group that can drizzle: drizzle enabled with the configured settings. WBPP
// sets a group's drizzle data in several places, so it is set again after each of them; in
// the window (--gui) only until the files are loaded, so that it can still be changed there.
var forceDrizzle = true;
function applyDrizzle(g) {
   if (!forceDrizzle || g.imageType != ImageType.Light || !g.isDrizzleAvailable()) return;
   g.drizzleData.enabled = true;
   g.drizzleData.scale = CFG.drizzle.scale;
   g.drizzleData.dropShrink = CFG.drizzle.dropShrink;
   g.drizzleData.function = DrizzleIntegration.Kernel_Square;
}
["setDrizzleDataDefaults", "setDrizzleData", "isDrizzleEnabled"].forEach(function (name) {
   var original = FrameGroup.prototype[name];
   FrameGroup.prototype[name] = function () {
      if (name == "isDrizzleEnabled") applyDrizzle(this);
      var r = original.apply(this, arguments);
      if (name != "isDrizzleEnabled") applyDrizzle(this);
      return r;
   };
});

// Progress: the operation of WBPP's queue it's on, by name. The percentage counts operations;
// pi-wbpp.sh's bar follows its time estimate instead where it has one. The label leaves the
// count out: operations differ hugely in length, so "5/32" stalls while the bar moves.
var executeTask = OperationQueue.prototype.executeTask;
OperationQueue.prototype.executeTask = function (index) {
   var op = this.operations[index] && this.operations[index].operation;
   var n = this.operations.length;
   writeProgress(100 * index / n, op && op.name ? op.name.trim() : "working");
   executeTask.call(this, index);
};

function groupsSummary(engine) {
   return engine.groupsManager.groupsForMode(BPP.GroupingMode.PRE).map(function (g) {
      var kw = g.keywords || {};
      return {
         type: ["bias", "dark", "flat", "light"][BPP.imageTypeIndex(g.imageType)],
         filter: g.filter, exposure: g.exposureTime, frames: g.fileItems.length,
         master: g.hasMaster === true,
         keywords: Object.keys(kw).map(function (k) { return k + "=" + kw[k]; }).join(" "),
         cc: g.imageType == ImageType.Light ? (g.ccData.CCTemplate || "automatic") : "",
         cfa: g.isCFA === true
      };
   });
}

var loaded = null;

runsInAutomationMode = function () { return true; };
getTestFile = function () { return false; };
parseCommandLineParameters = function (engine) {
   engine.parametersManager.setDefaultParameters();
   // setDefaultParameters() turned automation mode off. Off, BPPmain's next step,
   // importParameters(), loads the settings WBPP stored when it was last used in a window,
   // its frame groups included, and those files would be added to ours (in a PixInsight
   // with a window, which reads those settings). On, it starts from the defaults.
   engine.automationMode = true;
   return { doPerform: CFG.mode == "run", dottedParams: {} };
};
parseFileParameters = function (engine) {
   // WBPP's dialog loop can come back here: the files are loaded once.
   if (loaded) return;
   try {
      var icon = ProcessInstance.fromIcon(CFG.template);
      if (icon == null || !(icon instanceof CosmeticCorrection))
         throw new Error("no CosmeticCorrection process icon named '" + CFG.template + "' in " + CFG.icons);

      // setDefaultParameters() turned automation mode off: without it WBPP ends a run by
      // showing its report windows, which nobody can close in a hidden PixInsight.
      engine.automationMode = CFG.mode != "gui";
      engine.groupingKeywordsEnabled = true;
      CFG.keywords.forEach(function (k) { engine.keywords.add(k, BPP.KeywordMode.PRE); });

      engine.groupsManager.clear();   // only our files, whatever was loaded before
      loaded = { ok: true, added: 0, failed: [], groups: [] };
      CFG.files.forEach(function (path) {
         var r = engine.addFile(path);
         if (r.success) ++loaded.added;
         else loaded.failed.push(path + ": " + r.message);
      });
      if (CFG.outputDir) engine.outputDirectory = CFG.outputDir;
      var post = engine.groupsManager.groupsForMode(BPP.GroupingMode.POST).filter(function (g) {
         return g.imageType == ImageType.Light;
      });
      loaded.drizzle = post.map(function (g) {
         var d = g.drizzleData;
         return g.filter + " " + g.exposureTime + "s: " + (g.isDrizzleEnabled()
            ? "scale " + d.scale + ", drop shrink " + d.dropShrink + ", function " + (d.function == DrizzleIntegration.Kernel_Square ? "Square" : d.function) : "off");
      });
      loaded.groups = groupsSummary(engine);
      // for pi-wbpp.sh's time estimate
      var first = post.length ? post[0] : null;
      loaded.estimate = {
         width: first && first.size ? first.size.width : 0,
         height: first && first.size ? first.size.height : 0,
         localNormalization: engine.localNormalization === true,
         post: post.map(function (g) { return { frames: g.fileItems.length, drizzle: g.isDrizzleEnabled() }; })
      };

      if (CFG.mode == "gui") forceDrizzle = false;
      engine.parametersManager.saveSettings = function () {};   // keep the stored WBPP settings
      writeJSON(CFG.loadedPath, loaded);
      writeProgress(0, "loaded " + loaded.added + " files");
   } catch (e) {
      writeJSON(CFG.loadedPath, { ok: false, error: String(e.message || e) });
      throw e;
   }
};

if (CFG.mode == "check") StackDialog.prototype.execute = function () { return false; };

var result = { ok: false };
try {
   BPPmain(false, BPP.Version.WBPP_ID, BPP.Version.WBPP_TITLE,
           BPP.Version.WBPP_SETTINGS_KEY_BASE, BPP.Version.WBPP_VERSION);
   if (CFG.mode == "run") {
      var ops = engine.operationQueue.operations.map(function (o) { return o.operation; });
      result.failedSteps = ops.filter(function (op) {
         return op.status == OperationBlockStatus.FAILED;
      }).map(function (op) { return op.name ? op.name.trim() : "?"; });
      result.steps = ops.length;
      result.log = engine.logsFileName || "";
      result.ok = Runtime.jsScriptResult !== false && ops.length > 0;
      if (!result.ok) result.error = ops.length ? "WBPP stopped with an error" : "WBPP did not start";
   } else
      result.ok = true;
} catch (e) {
   result.error = String(e.message || e);
}
writeJSON(CFG.resultPath, result);
