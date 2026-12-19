"""gui-tests.py — tests for pyx's parts that need no browser: reading the scripts' help
and #gui hints (lib/gui/scripts.py), and the server's API and jobs (lib/gui/server.py), on a
server started in a scratch folder. Prints PASS/FAIL lines as run-tests.sh does.

Usage: python3 -I tests/gui-tests.py WORK_DIR
"""

import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "lib", "gui"))
import scripts as sl  # noqa: E402

failed = 0


def check(name, cond, detail=""):
    global failed
    if cond:
        print(f"PASS  gui: {name}")
    else:
        failed += 1
        print(f"FAIL  gui: {name}" + (f" ({detail})" if detail else ""))


# --- parsing --------------------------------------------------------------------------------
def parsing(work):
    scripts, errors = sl.discover(os.path.join(ROOT, "bin"))
    by = {s["name"]: s for s in scripts}
    check("every script's help and hints read", not errors, "; ".join(errors))
    check("pyx itself is hidden", "pyx" not in by and "pi-live-copy.sh" in by)
    lc = by["pi-live-copy.sh"]
    check("order hint: pi-new-session.sh first", scripts[0]["name"] == "pi-new-session.sh",
          [s["name"] for s in scripts])
    ns = {o["long"]: o for o in by["pi-new-session.sh"]["options"]}
    check("fill hint", ns["--date"].get("fill") == "night")
    check("title and section hints", by["pi-new-session.sh"]["title"] == "New session"
          and by["pi-compare-rejection.sh"]["section"] == "Other tools"
          and by["pi-restore-archive.sh"]["section"] == "" and by["pi-wbpp.sh"]["section"] is None)
    ar = by["pi-archive.sh"]
    ao = {o["long"]: o for o in ar["options"]}
    check("fresh hint", ao["--allow-incomplete"].get("fresh") and not ao["--verify"].get("fresh"))
    sl.shown_defaults(ar, {"PI_BACKUP_DIR": "/bu"})
    check("default=$PI_X shows the setting", ao["--backup-dir"]["shown"] == "/bu", ao["--backup-dir"])
    check("omit hint", ao["--dest"].get("omit") and not ao["--backup-dir"].get("omit"))
    check("fill=default hint", ao["--backup-dir"].get("fill") == "default")
    lc2 = sl.parse_script(os.path.join(ROOT, "bin", "pi-live-copy.sh"))
    sl.shown_defaults(lc2, {})
    lo = {o["long"]: o for o in lc2["options"]}
    check("default=a|b falls back", lo["--stack"]["shown"] == "none", lo["--stack"])
    check("a help default naming a setting isn't shown", lo["--interval"]["shown"] == "30"
          and all(not o["shown"].startswith("PI_") for o in lo.values()))
    opts = {o["long"]: o for o in lc["options"]}
    check("options with short forms", opts["--interval"]["short"] == "-i"
          and opts["--interval"]["value"] == "SEC" and opts["--interval"]["default"] == "30")
    check("one-of hint", lc["one_of"] == [{"options": ["--autorun", "--plan"], "required": True, "neither": "",
                                           "label": "ASIAIR folder"}])
    mt = {o["long"]: o for o in by["pi-make-master.sh"]["options"]}["--type"]
    check("named choices", mt["choices"][0] == "flat" and mt["choice_labels"]["flat"] == "Session flats", mt)
    check("label, top and required hints", mt["label"] == "Master" and mt["top"] and mt["required"], mt)
    ap = {o["long"]: o for o in by["pi-reject-subframes.sh"]["options"]}["--approval"]
    src = open(os.path.join(ROOT, "bin", "pi-reject-subframes.sh")).read()
    # Each comparison in the script's approval expressions is named in the dropdown's tooltip.
    terms = [t.strip() for e in re.findall(r"^APPROVAL_\w+=['\"](.*)['\"]$", src, re.M)
             for t in e.split("&&") if not t.strip().startswith("$")]
    check("choice hint: the approval entry names the script's expressions",
          len(terms) == 3 and all(f"({t})" in ap["choice_notes"]["standard"] for t in terms),
          (terms, ap.get("choice_notes")))
    check("cwd hint: the folder argument is the run-in folder",
          [a.get("cwd") for a in by["pi-reject-subframes.sh"]["args"]] == [True]
          and [a.get("cwd") for a in by["pi-live-copy.sh"]["args"]] == [True])
    check("nocwd hint: no run-in folder where it doesn't matter",
          all(by[n]["nocwd"] for n in ("pi-archive.sh", "pi-new-session.sh", "pi-restore-archive.sh"))
          and not by["pi-wbpp.sh"]["nocwd"] and not by["pi-run.sh"]["nocwd"])
    check("an argument's label", [a.get("label") for a in by["pi-restore-archive.sh"]["args"]] == [None, "Restore to"])
    check("one-of neither=", by["pi-run.sh"]["one_of"][0]["neither"].startswith("auto: "))
    check("tasks hint", any(t["args"] == ["--no-stack", "--once"] for t in lc["tasks"]))
    check("invert hint", [o.get("invert") for o in lc["options"] if o["long"] == "--no-stack"] == [True])
    check("--help not an option", "--help" not in opts)
    run = {o["long"] for o in by["pi-run.sh"]["options"]}
    check("options from the Usage line", {"--live", "--headless", "--timeout"} <= run)
    ra = by["pi-restore-archive.sh"]
    check("arguments from the Usage line", [a["name"] for a in ra["args"]] == ["PROJECT", "DEST"]
          and not ra["args"][0]["optional"])
    check("exit codes over two lines", by["pi-archive.sh"]["exit_codes"].get("5", "").startswith("the backup"))
    wb = {o["long"]: o for o in by["pi-wbpp.sh"]["options"]}
    check("a value of many words", wb["--learn"]["many"])

    sc = by["pi-new-session.sh"]
    p = sl.split_command(sc, ["-T", "-20", "--exposure=300", "P", "duo", "--bogus"])
    check("split: negative values, --x=v, unknown",
          p["options"] == [("--temp", "-20"), ("--exposure", "300")]
          and p["positional"] == ["P", "duo"] and p["unknown"] == ["--bogus"], p)
    p = sl.split_command(by["pi-wbpp.sh"], ["-n", "--learn", "a.log", "b.log"])
    check("split: many values take the rest", p["options"] == [("--dry-run", None), ("--learn", ["a.log", "b.log"])], p)

    base = "#!/bin/bash\n# pi-x.sh — a test.\n#\n# Usage: pi-x.sh [options] NAME\n" \
           "#   -a, --alpha N   alpha (default: 3)\n#   --beta          beta\n\n"
    for hint, want in [("#gui option --gamma", "not an option"),
                       ("#gui option --beta folder", "takes no value"),
                       ("#gui frobnicate", "unknown hint"),
                       ('#gui task "T" --nope', "not options"),
                       ("#gui arg OTHER folder", "not an argument"),
                       ("#gui option --beta default=x", "takes no value"),
                       ('#gui title "A" "B"', "give the title"),
                       ("#gui option --alpha fill=moon", "unknown fill"),
                       ("#gui order soon", "whole number"),
                       ("#gui option --beta required", "takes no value"),
                       ("#gui choice --alpha zz \"x\"", "isn't one of"),
                       ("#gui arg NAME folder cwd", "cwd is for"),
                       ("#gui nocwd now", "takes nothing")]:
        bad = os.path.join(work, "badbin")
        os.makedirs(bad, exist_ok=True)
        for f in os.listdir(bad):
            os.remove(os.path.join(bad, f))
        with open(os.path.join(bad, "pi-x.sh"), "w") as f:
            f.write(base + hint + "\n")
        _, errs = sl.discover(bad)
        check(f"bad hint refused: {hint}", errs and want in errs[0], errs)
    r = subprocess.run([sys.executable, "-I", os.path.join(ROOT, "lib", "gui", "scripts.py"), bad],
                       capture_output=True, text=True)
    check("scripts.py exits 1 on a bad hint", r.returncode == 1 and "error:" in r.stderr)


# --- the server -----------------------------------------------------------------------------
def server(work):
    env = dict(os.environ, XDG_RUNTIME_DIR=os.path.join(work, "run"),
               XDG_CACHE_HOME=os.path.join(work, "cache"), XDG_CONFIG_HOME=os.path.join(work, "cfg"),
               PIS_CONFIG=os.path.join(work, "cfg", "pyx", "config"))
    os.makedirs(env["XDG_RUNTIME_DIR"], mode=0o700, exist_ok=True)
    gui = os.path.join(ROOT, "bin", "pyx")
    r = subprocess.run([gui, "--no-browser"], env=env, capture_output=True, text=True, timeout=30)
    check("starts in the background", r.returncode == 0 and "/?k=" in r.stdout, r.stdout + r.stderr)
    state_path = os.path.join(env["XDG_RUNTIME_DIR"], "pyx.json")
    try:
        with open(state_path) as f:
            state = json.load(f)
    except OSError:
        check("state file", False)
        return
    check("state file private", os.stat(state_path).st_mode & 0o077 == 0)
    base = f"http://127.0.0.1:{state['port']}"

    def call(path, body=None, key=state["key"], host=None):
        h = {"Content-Type": "application/json"}
        if key:
            h["X-PI-Key"] = key
        if host:
            h["Host"] = host
        req = urllib.request.Request(base + path, headers=h,
                                     data=None if body is None else json.dumps(body).encode())
        try:
            with urllib.request.urlopen(req, timeout=10) as resp:
                return resp.status, json.load(resp)
        except urllib.error.HTTPError as e:
            try:
                return e.code, json.load(e)
            except ValueError:
                return e.code, {}

    try:
        check("API needs the key", call("/api/ping", key=None)[0] == 403)
        check("API needs a local Host", call("/api/ping", host="example.com")[0] == 403)
        check("ping", call("/api/ping")[0] == 200)
        code, d = call("/api/scripts")
        check("scripts listed", code == 200 and any(s["name"] == "pi-wbpp.sh" for s in d["scripts"]))
        code, d = call("/api/prefs", {"set": {"pi-gui.cwd.pi-wbpp.sh": "/x/M37", "pi-gui.descs": "1"}})
        call("/api/prefs", {"set": {"pi-gui.descs": None}})
        code, d = call("/api/prefs")
        check("remembered values kept by the server", code == 200 and d["prefs"] == {"pi-gui.cwd.pi-wbpp.sh": "/x/M37"}, d)
        check("remembered values in the config folder", os.path.isfile(
            os.path.join(env["XDG_CONFIG_HOME"], "pyx", "gui-prefs.json")))
        check("prefs need set", call("/api/prefs", {"x": 1})[0] == 400)
        code, d = call("/api/run", {"cmd": "ls /", "cwd": work})
        check("only bin/ scripts run", code == 400 and "not one of the scripts" in d.get("error", ""))

        sess = os.path.join(work, "P1", "X-duo-sess-20261201")
        os.makedirs(os.path.join(sess, "lights"))
        # a real script, a long-running one: pi-live-copy.sh on an empty fake share
        air = os.path.join(work, "air", "ASIAIR", "Plan", "Light", "X")
        os.makedirs(air)
        cmd = f"pi-live-copy.sh --plan --no-stack -i 1 -s {os.path.join(work, 'air')}"
        code, j = call("/api/run", {"cmd": cmd, "cwd": sess})
        check("job started", code == 200 and j["status"] == "running" and j["project"] == "P1", j)
        code, d = call("/api/run", {"cmd": "pi-wbpp.sh -n", "cwd": os.path.join(work, "P1")})
        check("one job per project", code == 409 and "P1" in d.get("error", ""), d)
        time.sleep(1.5)
        code, out = call(f"/api/jobs/{j['id']}/output?from=0")
        check("job output", code == 200 and any("Copying new frames" in x for x in out["lines"]), out)
        running = [x for x in call("/api/jobs")[1]["jobs"] if x["id"] == j["id"]]
        check("job card's one line of output", running and running[0]["tail"].strip()
              and running[0]["tail"] in [x.strip() for x in out["lines"]] + [out["partial"].strip()], running)
        code, d = call("/api/quit", {})
        check("quit asks while jobs run", code == 409 and d.get("jobs"))
        call(f"/api/jobs/{j['id']}/stop", {})
        for _ in range(50):
            jobs = call("/api/jobs")[1]["jobs"]
            if jobs[0]["status"] != "running":
                break
            time.sleep(0.2)
        check("Stop sends Ctrl-C", jobs[0]["status"] == "stopped" and jobs[0]["exit"] == 0, jobs[0])
        check("a script's result line", jobs[0]["results"] == [{"level": "ok", "text": "0 frame(s) copied"}],
              jobs[0]["results"])
        code, j = call("/api/run", {"cmd": "pi-live-copy.sh --plan --nope", "cwd": sess})
        for _ in range(50):
            jobs = call("/api/jobs")[1]["jobs"]
            if jobs[-1]["status"] != "running":
                break
            time.sleep(0.2)
        res = jobs[-1]["results"]
        check("a failed job shows its error", jobs[-1]["status"] == "failed" and len(res) == 1
              and res[0]["level"] == "bad" and "--nope" in res[0]["text"], jobs[-1])
        hist = os.path.join(env["XDG_CONFIG_HOME"], "pyx", "gui-history.json")
        check("history kept", os.path.exists(hist) and cmd in open(hist).read())
        code, d = call("/api/browse?path=" + work)
        check("browse", code == 200 and "P1" in d["dirs"])
    finally:
        r = subprocess.run([gui, "--quit", "--yes"], env=env, capture_output=True, text=True, timeout=60)
        check("quit", r.returncode == 0 and not os.path.exists(state_path), r.stdout + r.stderr)


def progress(work):
    lib = os.path.join(ROOT, "lib", "pi-common.sh")
    r = subprocess.run(["bash", "-c", f'source "{lib}"; pis_draw_progress 5 "a b" ""; '
                        'pis_draw_progress 5 "a b" ""; pis_draw_progress 7 "c" ""; '
                        'pis_want_tool_progress && echo tool'],
                       env=dict(os.environ, PI_PROGRESS="lines"), capture_output=True, text=True)
    check("PI_PROGRESS=lines", r.stderr.splitlines() == ["@progress 5 a b", "@progress 7 c"]
          and "tool" not in r.stdout, r.stderr)


if __name__ == "__main__":
    work = sys.argv[1]
    os.makedirs(work, exist_ok=True)
    parsing(work)
    progress(work)
    server(work)
    sys.exit(1 if failed else 0)
