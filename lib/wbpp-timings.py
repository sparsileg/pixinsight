#!/usr/bin/env python3
"""wbpp-timings.py — the WBPP timing model of pi-wbpp.sh: estimate a run, learn from its log.

Usage:
  wbpp-timings.py estimate MODEL LOADED_JSON [--start EPOCH] [--verbose]
      Print the estimated run time to stderr and its seconds to stdout. LOADED_JSON is the
      file wbpp-load.js writes once the files are loaded. With --start, the finish time too.
  wbpp-timings.py learn MODEL LOG [--wall SECONDS] [--result RESULT_JSON]
      Blend the step times of a finished WBPP run (its log) into MODEL. --wall is the whole
      run, PixInsight's start-up included; without it the per-run overhead isn't learned.
      With --result (written by wbpp-load.js), a run WBPP stopped is not learned, and
      the per-master time not when a step failed.
  wbpp-timings.py parse LOG
      Print the step times measured in a WBPP log, as JSON.

MODEL is a JSON file; when it doesn't exist yet the seed values of timings.example.json (in
the repository) are used, and learn creates it. Each step is a rate: seconds per light
frame of 9 megapixels (scaled by the frames' pixel count), plus seconds per master light
(autocrop, astrometric solution, writing) and per run (PixInsight start-up, loading, the
gaps between steps). A step is learned with an exponentially weighted moving average
(ALPHA), so recent runs count most; a step's first sample replaces the seed value.
"""

import datetime
import json
import os
import re
import sys
import time

ALPHA = 0.3                 # weight of a new run
ALPHA_FAST = 0.6            # after a PixInsight or WBPP version change...
FAST_RUNS = 3               # ...for this many runs
OUTLIER = 3.0               # a step this many times off the model is not learned
HISTORY = 20                # runs kept in the model file
MIN_SECONDS = 5             # the log has whole seconds: shorter steps are not learned
REFERENCE_MP = 9.0

SEED = os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", "timings.example.json")

# Per-frame steps, in WBPP's order, with their display names.
FRAME_STEPS = [
    ("calibration", "Calibration"),
    ("cosmetic", "Cosmetic correction"),
    ("debayer", "Debayer"),
    ("measurement", "Measurement"),
    ("registration", "Registration"),
    ("ln_reference", "LN reference"),
    ("local_normalization", "Local normalization"),
    ("integration", "Integration"),
    ("drizzle", "Drizzle integration"),
]
OTHER_STEPS = [("per_master", "Per master light"), ("per_run", "Per run")]
NAMES = dict(FRAME_STEPS + OTHER_STEPS)

STAMP = re.compile(r"^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\] ?(.*)$")
MARKER = re.compile(r"^\* (Begin|End) (.*?)\.?\s*$")
GROUP = re.compile(r"^Group of (\d+) \w+ frames \((\d+) active\)")
SIZE = re.compile(r"^SIZE\s*:\s*(\d+)x(\d+)")
TOTAL = re.compile(r"^\* Weighted Batch Preprocessing: ([\d:.]+)(?: s)?\s*$")
CACHED = re.compile(r"is cached|are cached|cache is valid|cached result|Using cached measurements"
                    r"|has cached data")


def phase_of(name):
    n = name.lower()
    for key, step in (("drizzle integration", "drizzle"),
                      ("local normalization reference", "ln_reference"),
                      ("local normalization", "local_normalization"),
                      ("integration of light", "integration"),
                      ("calibration of light", "calibration"),
                      ("cosmetic correction", "cosmetic"),
                      ("demosaic", "debayer"),
                      ("image descriptors", "measurement"),
                      ("bad frames", "measurement"),
                      ("registration", "registration"),
                      ("best reference", "registration"),
                      ("autocrop", "finish")):
        if key in n:
            return step
    return "overhead"


def parse_log(path):
    """The seconds and frames of each step of a WBPP log."""
    lines = []
    with open(path, encoding="utf-8", errors="replace") as f:
        for raw in f:
            m = STAMP.match(raw.rstrip("\n"))
            if m:
                t = datetime.datetime.strptime(m.group(1), "%Y-%m-%d %H:%M:%S").timestamp()
                lines.append((t, m.group(2)))
    if not lines:
        raise ValueError("not a WBPP log: " + path)
    out = {"pixinsight": None, "wbpp": None, "width": None, "height": None, "total": None}
    markers = []        # [time, "Begin"|"End", phase, line index, frames]
    for i, (t, text) in enumerate(lines):
        if out["pixinsight"] is None and (m := re.match(r"PixInsight Core (\S+)", text)):
            out["pixinsight"] = m.group(1)
        if out["wbpp"] is None and (m := re.match(r"Weighted Batch Preprocessing (\d[\d.]*)\s*$", text)):
            out["wbpp"] = m.group(1)
        if out["width"] is None and (m := SIZE.match(text)):
            out["width"], out["height"] = int(m.group(1)), int(m.group(2))
        if m := TOTAL.match(text):
            secs = 0.0
            for part in m.group(1).split(":"):
                secs = secs * 60 + float(part)
            out["total"], end = secs, t
        elif m := MARKER.match(text):
            markers.append([t, m.group(1), phase_of(m.group(2)), i, None])
        elif (m := GROUP.match(text)) and markers and markers[-1][1] == "Begin" and markers[-1][4] is None:
            markers[-1][4] = int(m.group(2))
    if out["total"] is None:
        raise ValueError("the run did not finish (no total time in the log)")
    if not markers:
        raise ValueError("no steps in the log")

    # Pair each Begin with the next End of the same step. An End with no Begin is a step
    # that started at the previous marker.
    n = len(markers)
    pair = {}
    open_ = {}
    for j, (_, kind, ph, _, _) in enumerate(markers):
        if kind == "Begin":
            open_.setdefault(ph, []).append(j)
        elif open_.get(ph):
            b = open_[ph].pop()
            pair[b], pair[j] = j, b
    # Label the segment that starts at each marker: after a Begin, its step; after an End,
    # the step whose End comes next (a step with no Begin), else overhead; after the last
    # marker, the finish (autocrop, astrometric solution, writing the masters).
    labels = []
    for j, (_, kind, ph, _, _) in enumerate(markers):
        if j + 1 == n:
            labels.append("finish")
        elif kind == "Begin":
            labels.append(ph)
        else:
            labels.append(markers[j + 1][2] if markers[j + 1][1] == "End" else "overhead")
    # WBPP integrates the local normalization reference inside its selection, which has an
    # End but no Begin: a pair just before that End, and the gap before the pair, belong
    # to the selection.
    nested = set()
    for b, e in [(b, e) for b, e in pair.items() if markers[b][1] == "Begin"]:
        if e + 1 < n and markers[e + 1][1] == "End" and e + 1 not in pair and markers[e + 1][2] == "ln_reference":
            nested.add(b)
            first = b - 1 if b > 0 and markers[b - 1][1] == "End" else b
            for k in range(first, e + 1):
                labels[k] = markers[e + 1][2]

    steps, frames, cached = {}, {}, set()

    def add(ph, secs, first, last):
        steps[ph] = steps.get(ph, 0.0) + secs
        if any(CACHED.search(lines[k][1]) and "no cached" not in lines[k][1] for k in range(first, last)):
            cached.add(ph)

    add("overhead", markers[0][0] - lines[0][0], 0, markers[0][3])
    for j, (t, kind, ph, li, fr) in enumerate(markers):
        t2, li2 = (markers[j + 1][0], markers[j + 1][3]) if j + 1 < n else (end, len(lines))
        add(labels[j], t2 - t, li, li2)
        if kind == "Begin" and fr is not None and j not in nested:
            frames[ph] = frames.get(ph, 0) + fr
    out["lights"] = frames.get("calibration") or max(frames.values(), default=0)
    out["masters"] = sum(1 for j, m in enumerate(markers)
                         if m[1] == "Begin" and m[2] == "integration" and j not in nested)
    out["steps"] = {ph: {"seconds": round(s, 1), "frames": frames.get(ph, out["lights"])}
                    for ph, s in steps.items()}
    out["cached"] = sorted(cached)
    return out


def load_model(path):
    for p in (path, SEED):
        if p and os.path.exists(p):
            with open(p) as f:
                return json.load(f)
    raise ValueError("no timing model: " + path)


def save_model(path, model):
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(model, f, indent=1)
        f.write("\n")
    os.replace(tmp, path)


def predict(model, counts):
    """{step: seconds} from counts {step: frames}, 'masters', 'megapixels'."""
    scale = counts["megapixels"] / model.get("reference_megapixels", REFERENCE_MP)
    s = model["steps"]
    out = {k: s[k]["value"] * counts.get(k, 0) * scale for k, _ in FRAME_STEPS if counts.get(k)}
    out["per_master"] = s["per_master"]["value"] * counts.get("masters", 0)
    out["per_run"] = s["per_run"]["value"]
    return out


def fmt(secs):
    secs = int(round(secs))
    if secs < 120:
        return f"{secs} s"
    m = (secs + 30) // 60
    return f"{m // 60} h {m % 60:02d} min" if m >= 60 else f"{m} min"


def estimate(model_path, loaded_path, start=None, verbose=False):
    model = load_model(model_path)
    r = json.load(open(loaded_path))
    lights = [g for g in r["groups"] if g["type"] == "light" and not g["master"]]
    if not lights:
        return None
    est = r.get("estimate", {})
    n = sum(g["frames"] for g in lights)
    width, height = est.get("width") or 0, est.get("height") or 0
    mp = width * height / 1e6 if width and height else model.get("reference_megapixels", REFERENCE_MP)
    post = est.get("post", [])
    ln = est.get("localNormalization", True)
    counts = {"calibration": n, "measurement": n, "registration": n, "integration": n,
              "cosmetic": sum(g["frames"] for g in lights if g.get("cc")),
              "debayer": sum(g["frames"] for g in lights if g.get("cfa", True)),
              "ln_reference": n if ln else 0, "local_normalization": n if ln else 0,
              "drizzle": sum(p["frames"] for p in post if p.get("drizzle")),
              "masters": len(post) or 1, "megapixels": mp}
    parts = predict(model, counts)
    total = sum(parts.values())
    learned = sum(1 for v in model["steps"].values() if v.get("samples"))
    line = f"Estimated time: {fmt(total)}"
    if start is not None:
        line += ", done about " + time.strftime("%H:%M", time.localtime(start + total))
    if not learned:
        line += " (from the seed values; it learns from each run)"
    print(line, file=sys.stderr)
    if verbose:
        for k, v in parts.items():
            print(f"  {NAMES[k]:22} {v:6.0f} s", file=sys.stderr)
        print(f"  ({n} light frames of {mp:.1f} MP, {counts['masters']} master light(s))", file=sys.stderr)
    return total


def learn(model_path, log_path, wall=None, result_path=None):
    failed = []
    if result_path:
        r = json.load(open(result_path))
        if not r.get("ok"):
            print("timings: not learned, the run did not succeed", file=sys.stderr)
            return
        failed = r.get("failedSteps", [])
    run = parse_log(log_path)
    model = load_model(model_path)
    mp = (run["width"] * run["height"] / 1e6) if run["width"] else model.get("reference_megapixels", REFERENCE_MP)
    scale = mp / model.get("reference_megapixels", REFERENCE_MP)
    measured = {}
    for k, _ in FRAME_STEPS:
        st = run["steps"].get(k)
        if st and st["frames"] and st["seconds"] >= MIN_SECONDS and k not in run["cached"]:
            measured[k] = st["seconds"] / (st["frames"] * scale)
    finish = run["steps"].get("finish", {}).get("seconds")
    # a failed step (often the astrometric solution) leaves the finish short
    if finish is not None and run["masters"] and "finish" not in run["cached"] and not failed:
        measured["per_master"] = finish / run["masters"]
    if wall is not None:
        measured["per_run"] = max(0.0, run["steps"].get("overhead", {}).get("seconds", 0) + wall - run["total"])

    notes = []
    old = (model.get("pixinsight"), model.get("wbpp"))
    new = (run["pixinsight"], run["wbpp"])
    if all(old) and old != new:
        notes.append(f"PixInsight {old[0]}, WBPP {old[1]} -> PixInsight {new[0]}, WBPP {new[1]}: "
                     f"learning faster for the next {FAST_RUNS} runs")
        model["fast_runs_left"] = FAST_RUNS
    fast = model.get("fast_runs_left", 0) > 0

    # A whole run far off the model (a machine that slept, a busy disk) is not learned.
    learned_steps = {k: v for k, v in model["steps"].items() if v.get("samples")}
    if learned_steps and not fast:
        counts = {k: run["steps"][k]["frames"] for k in measured if k in dict(FRAME_STEPS)}
        counts.update(masters=run["masters"], megapixels=mp)
        want = sum(v for k, v in predict(model, counts).items() if k in measured and k in learned_steps)
        got = sum(run["steps"][k]["seconds"] if k in dict(FRAME_STEPS) else
                  (finish if k == "per_master" else measured[k])
                  for k in measured if k in learned_steps)
        if want > 0 and not (1 / OUTLIER <= got / want <= OUTLIER):
            print(f"timings: not learned, the run took {fmt(got)} against {fmt(want)} expected "
                  f"(--no-learn skips a run like this)", file=sys.stderr)
            return

    alpha = ALPHA_FAST if fast else ALPHA
    for k, value in measured.items():
        s = model["steps"].setdefault(k, {"value": value, "samples": 0})
        if s.get("samples") and not fast and s["value"] > 0 and not (1 / OUTLIER <= value / s["value"] <= OUTLIER):
            notes.append(f"{NAMES[k]} not learned ({value:.3g} against {s['value']:.3g})")
            continue
        s["value"] = round(value if not s.get("samples") else (1 - alpha) * s["value"] + alpha * value, 4)
        s["samples"] = s.get("samples", 0) + 1
    if run["cached"]:
        notes.append("steps WBPP took from its execution cache not learned: "
                     + ", ".join(NAMES.get(c, c) for c in run["cached"]))
    if fast:
        model["fast_runs_left"] -= 1
    model["pixinsight"], model["wbpp"] = new
    model.setdefault("history", []).append({
        "log": os.path.basename(log_path), "pixinsight": new[0], "wbpp": new[1],
        "lights": run["lights"], "megapixels": round(mp, 2), "masters": run["masters"],
        "wbpp_seconds": run["total"], "wall_seconds": wall,
        "steps": {k: v["seconds"] for k, v in run["steps"].items()}})
    model["history"] = model["history"][-HISTORY:]
    save_model(model_path, model)
    total = run["total"] + (wall - run["total"] if wall is not None else 0)
    print(f"timings: learned from this run ({fmt(total)}, {run['lights']} light frames)", file=sys.stderr)
    for n in notes:
        print("timings: " + n, file=sys.stderr)


def main(argv):
    if len(argv) < 2 or argv[0] in ("-h", "--help"):
        print(__doc__.strip(), file=sys.stderr)
        return 1
    cmd, args = argv[0], argv[1:]
    opts = {}
    pos = []
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("--start", "--wall", "--result"):
            opts[a[2:]] = args[i + 1]
            i += 2
        elif a == "--verbose":
            opts["verbose"] = True
            i += 1
        else:
            pos.append(a)
            i += 1
    try:
        if cmd == "parse" and len(pos) == 1:
            print(json.dumps(parse_log(pos[0]), indent=1))
        elif cmd == "estimate" and len(pos) == 2:
            total = estimate(pos[0], pos[1], float(opts["start"]) if "start" in opts else None,
                             opts.get("verbose", False))
            if total is not None:
                print(int(round(total)))
        elif cmd == "learn" and len(pos) == 2:
            learn(pos[0], pos[1], float(opts["wall"]) if "wall" in opts else None, opts.get("result"))
        else:
            print(__doc__.strip(), file=sys.stderr)
            return 1
    except (OSError, ValueError, KeyError) as e:
        print(f"timings: {e}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
