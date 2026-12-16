// process-defaults.js — each named process's default settings, as XPSM. Part of
// pi-process-history.sh, which puts "var CFG = {...};" above this file.
//
// CFG.classes: the process class names, comma-separated. CFG.result: the JSON file to write,
// {"core": "1.9.6", "classes": {NAME: "<instance ...>...</instance>" or "" if unknown}}.

var out = { core: CoreApplication.versionMajor + "." + CoreApplication.versionMinor + "." +
                  CoreApplication.versionRelease, classes: {} };
var names = CFG.classes.split(",");
for (var i = 0; i < names.length; i++) {
   var name = names[i];
   if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(name)) continue;
   try {
      var P = eval(name);
      out.classes[name] = (new P).toSource("XPSM 1.0");
   } catch (e) {
      out.classes[name] = "";
   }
}
var f = new File;
f.createForWriting(CFG.result);
f.outTextLn(JSON.stringify(out));
f.close();
