"""process-history.py — turn PixInsight process icon files (.xpsm) into a readable Markdown
history. Part of pi-process-history.sh, which runs it.

  python3 process-history.py need DEFAULTS FILE...
      prints the process classes FILE... use that DEFAULTS (the cache) has no defaults for, one a
      line; "core VERSION" first if a file was saved by a newer PixInsight than the cache's
  python3 process-history.py merge DEFAULTS RESULT
      adds the defaults in RESULT (written by pjsr/process-defaults.js) to the cache DEFAULTS
  python3 process-history.py render DEFAULTS TITLE FILE...
      prints the history of FILE... as Markdown

An .xpsm holds process containers (one per image, from its history) and loose process icons.
Each step is listed with its mask and only the settings that differ from the process's defaults,
which come from PixInsight itself (the cache). A process with no known defaults has all its
settings listed.
"""

import datetime
import json
import os
import re
import sys
import xml.etree.ElementTree as ET

# Classes whose settings aren't compared with defaults: containers, and scripts (a Script
# instance's settings are the script's own).
NO_DEFAULTS = {"ProcessContainer", "Script"}
CORE_RE = re.compile(r"PixInsight Core (\d+(?:\.\d+)+)")
SAVED_RE = re.compile(r"Generated on (\S+)")
# Curve tables: their names in CurvesTransformation, and in any process the endpoints left out.
CURVE_NAMES = {"K": "RGB/K", "A": "alpha", "L": "L", "a": "a", "b": "b", "c": "chroma",
               "H": "hue", "S": "saturation", "HS": "saturation by hue"}
HT_ROWS = ["R", "G", "B", "RGB/K", "alpha"]
SCRIPT_INLINE = 25   # a script with more settings than this has them folded away


def tag(el):
    return el.tag.rsplit("}", 1)[-1]


def parse_instance(el):
    inst = {"class": el.get("class"), "id": el.get("id") or "", "enabled": el.get("enabled") != "false",
            "time": None, "mask": None, "params": {}, "tables": {}, "children": []}
    for c in el:
        t = tag(c)
        if t == "time":
            inst["time"] = c.get("start")
        elif t == "mask":
            inst["mask"] = {"id": c.get("id"), "inverted": c.get("inverted") == "true",
                            "deleted": c.get("deleted") == "true"}
        elif t == "parameter":
            inst["params"][c.get("id")] = c.get("value") if c.get("value") is not None else (c.text or "")
        elif t == "table":
            inst["tables"][c.get("id")] = [
                [(td.get("id"), td.get("value") if td.get("value") is not None else (td.text or ""))
                 for td in tr if tag(td) == "td"]
                for tr in c if tag(tr) == "tr"]
        elif t == "instance":
            inst["children"].append(parse_instance(c))
    return inst


def read_xpsm(path):
    text = open(path, encoding="utf-8").read()
    root = ET.fromstring(text.encode("utf-8"))
    core = CORE_RE.search(text)
    saved = SAVED_RE.search(text)
    return {"path": path, "core": core.group(1) if core else "",
            "saved": saved.group(1) if saved else "",
            "instances": [parse_instance(c) for c in root if tag(c) == "instance"]}


def walk(instances):
    for i in instances:
        yield i
        yield from walk(i["children"])


def load_defaults(path):
    try:
        with open(path, encoding="utf-8") as f:
            d = json.load(f)
    except (OSError, ValueError):
        d = {}
    return {"core": d.get("core", ""), "classes": d.get("classes", {})}


# --- comparing with the defaults -----------------------------------------------------------

def num(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def same(a, b):
    if a == b:
        return True
    x, y = num(a), num(b)
    return x is not None and y is not None and abs(x - y) <= 1e-9 * max(1.0, abs(x), abs(y))


def same_table(a, b):
    return (b is not None and len(a) == len(b)
            and all(len(r) == len(s) and all(same(v, w) for (_, v), (_, w) in zip(r, s))
                    for r, s in zip(a, b)))


# --- formatting ------------------------------------------------------------------------------

def fmt(v):
    """A value as it reads best: on/off, long numbers shortened."""
    if v in ("true", "false"):
        return "on" if v == "true" else "off"
    x = num(v)
    if x is not None and len(v) > 8 and re.fullmatch(r"-?[\d.]+(e-?\d+)?", v):
        return f"{x:.6g}"
    if v == "":
        return "(empty)"
    return v


def label(pid):
    """camelCase / snake_case to words, keeping acronyms: useRGBWS -> use RGBWS."""
    words = re.sub(r"([a-z0-9])([A-Z])", r"\1 \2", pid.replace("_", " "))
    words = re.sub(r"([A-Z]+)([A-Z][a-z])", r"\1 \2", words)
    return " ".join(w if w.isupper() and len(w) > 1 else w.lower() for w in words.split())


def is_points(rows):
    return rows and all([k for k, _ in r] == ["x", "y"] for r in rows)


def points(rows):
    """A transfer curve's points, input → output, without its usual (0,0) and (1,1) ends."""
    pts = [(num(r[0][1]), num(r[1][1])) for r in rows]
    if len(pts) >= 2 and pts[0] == (0.0, 0.0) and pts[-1] == (1.0, 1.0):
        pts = pts[1:-1]
        if not pts:
            return "straight line"
    return ", ".join(f"{x:.3f} → {y:.3f}" for x, y in pts)


def hue_points(rows):
    """ColorSaturation's curve: the saturation change at each hue (0 to 1 around the circle)."""
    return ", ".join(f"hue {num(r[0][1]):.2f} {num(r[1][1]):+.2f}" for r in rows)


def table_text(tid, rows, interp):
    name = CURVE_NAMES.get(tid, label(tid))
    if is_points(rows):
        text = hue_points(rows) if tid == "HS" else points(rows)
        return f"{name}: {text}" + (f" ({interp})" if interp else "")
    if len(rows) <= 4 and all(len(r) <= 4 for r in rows):
        return f"{name}: " + "; ".join("(" + ", ".join(fmt(v) for _, v in r) + ")" for r in rows)
    return f"{name}: {len(rows)} rows"


# Settings always listed, even at their defaults: what a calibration was calibrated against.
ALWAYS = re.compile(r"(Filter|QECurve|whiteReference)Name$")
NUMBER_LIST = re.compile(r"-?[\d.]+(,-?[\d.]+){9,}")


def skip_param(pid, value, params):
    # Display colours (DynamicBackgroundExtraction's sample colours and the like).
    if pid.endswith("Color") and re.fullmatch(r"\d+", value or ""):
        return True
    # A filter or QE curve's data, when its name is there to say which it is.
    names = (pid + "Name", re.sub(r"(TrCurve|Spectrum)$", "", pid) + "Name")
    return bool(NUMBER_LIST.fullmatch(value or "")) and any(params.get(n) for n in names)


def changed(inst, dflt):
    """The settings that differ from the defaults (all of them with no defaults), as text."""
    out, used = [], set()
    dp = dflt["params"] if dflt else {}
    dt = dflt["tables"] if dflt else {}
    for tid, rows in inst["tables"].items():
        interp = inst["params"].get(tid + "t")
        used.add(tid + "t")
        if dflt and same_table(rows, dt.get(tid)) and same(interp, dp.get(tid + "t")):
            continue
        if is_points(rows) and points(rows) == "straight line" and not dflt:
            continue
        shown = interp if interp and not (dflt and same(interp, dp.get(tid + "t"))) else ""
        out.append(table_text(tid, rows, shown))
    for pid, v in inst["params"].items():
        if pid in used or skip_param(pid, v, inst["params"]):
            continue
        if NUMBER_LIST.fullmatch(v or ""):
            if dflt and pid in dp and same(v, dp[pid]):
                continue
            out.append(f"{label(pid)}: custom, {len(v.split(',')) // 2} points")
            continue
        if dflt and pid in dp and same(v, dp[pid]) and not (ALWAYS.search(pid) and v):
            continue
        if not dflt and v == "":
            continue
        out.append(f"{re.sub(r' name$', '', label(pid))}: {fmt(v)}")
    return out


def histogram(inst, dflt):
    out = []
    for name, row in zip(HT_ROWS, inst["tables"].get("H", [])):
        d = dict(row)
        parts = []
        for key, word, default in (("c0", "shadows", 0), ("m", "midtones", 0.5), ("c1", "highlights", 1),
                                   ("r0", "low range", 0), ("r1", "high range", 1)):
            if key in d and not same(d[key], str(default)):
                parts.append(f"{word}: {fmt(d[key])}")
        if parts:
            out.append(f"{name}: " + ", ".join(parts))
    rest = dict(inst, tables={k: v for k, v in inst["tables"].items() if k != "H"})
    return out + changed(rest, dflt)


def pixelmath(inst, dflt):
    p = inst["params"]
    if p.get("useSingleExpression", "true") == "true":
        out = [f"`{p.get('expression', '')}`"]
    else:
        out = [f"{c}: `{p.get(k, '')}`" for c, k in
               (("R", "expression"), ("G", "expression1"), ("B", "expression2"), ("A", "expression3"))
               if p.get(k)]
    if p.get("symbols"):
        out.append(f"symbols: `{p['symbols']}`")
    keys = {"expression", "expression1", "expression2", "expression3", "useSingleExpression", "symbols"}
    rest = dict(inst, params={k: v for k, v in p.items() if k not in keys})
    return out + changed(rest, dflt)


def script_settings(inst):
    rows = inst["tables"].get("parameters", [])
    return [(dict(r).get("id", ""), dict(r).get("value", "")) for r in rows]


def image_solver(settings):
    s = dict(settings)
    out = []
    if s.get("solver_catalog"):
        out.append(f"catalogue: {s['solver_catalog']}")
    if num(s.get("metadata_focal")):
        out.append(f"focal length: {num(s['metadata_focal']):.0f} mm")
    if num(s.get("metadata_xpixsz")):
        out.append(f"pixel size: {num(s['metadata_xpixsz']):g} µm")
    if num(s.get("metadata_ra")) is not None and num(s.get("metadata_dec")) is not None:
        out.append(f"centre: RA {num(s['metadata_ra']):.4f}°, Dec {num(s['metadata_dec']):.4f}°")
    return out


def step(inst, defaults):
    """(title, settings, folded) for one step."""
    cls = inst["class"]
    if cls == "Script":
        path = inst["params"].get("filePath", "")
        name = os.path.splitext(os.path.basename(path))[0] or "script"
        settings = script_settings(inst)
        if not settings:
            return f"{name} (script)", ["its settings weren't saved"], []
        if name == "ImageSolver":
            return f"{name} (script)", image_solver(settings), []
        lines = [f"{label(k)}: {fmt(v or '')}" for k, v in settings]
        return (f"{name} (script)", lines, []) if len(lines) <= SCRIPT_INLINE else (f"{name} (script)", [], lines)
    if cls == "ImageIdentifier":
        return cls, [f"image named `{inst['params'].get('id', '')}`"], []
    dflt = defaults.get(cls)
    if cls == "PixelMath":
        settings = pixelmath(inst, dflt)
    elif cls == "HistogramTransformation":
        settings = histogram(inst, dflt)
    else:
        settings = changed(inst, dflt)
    if not dflt and defaults:
        settings.append("(PixInsight has no defaults for it: every setting is listed)")
    return cls, settings or ["default settings"], []


def when(t):
    try:
        return datetime.datetime.fromisoformat(t.replace("Z", "+00:00")).strftime("%Y-%m-%d %H:%M UTC")
    except (AttributeError, ValueError):
        return ""


def render(defaults_path, title, files):
    cache = load_defaults(defaults_path)
    defaults = {c: parse_instance(ET.fromstring(x)) for c, x in cache["classes"].items() if x}
    docs = [read_xpsm(f) for f in files]
    groups = []   # (first time, file index, container index, name, steps)
    for fi, d in enumerate(docs):
        loose = []
        for ci, inst in enumerate(d["instances"], 1):
            if inst["class"] == "ProcessContainer":
                steps = [s for s in walk(inst["children"]) if s["class"] != "ProcessContainer"]
                name = re.sub(r"_instance$", "", inst["id"]) or f"container {ci}"
                groups.append((min([s["time"] for s in steps if s["time"]] or ["~"]), fi, ci, name, steps))
            else:
                loose.append(inst)
        if loose:
            groups.append((min([s["time"] for s in loose if s["time"]] or ["~"]), fi, 0,
                           "loose process icons", loose))
    groups.sort(key=lambda g: (g[0], g[1], g[2]))

    out = [f"# Processing history: {title}", ""]
    now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M")
    out.append(f"Made by pi-process-history.sh on {now} from the process icons saved in the project "
               "folder. Don't edit it: run the script again to remake it. Each section is one "
               "image's process history, in the order it was processed. "
               + ("Only settings that differ from the process's defaults are listed."
                  if defaults else "Every setting is listed."))
    out.append("")
    for d in docs:
        bits = [x for x in (d["saved"] and f"saved {when(d['saved']) or d['saved']}",
                            d["core"] and f"PixInsight {d['core']}") if x]
        out.append(f"- `{os.path.basename(d['path'])}`" + (f" ({', '.join(bits)})" if bits else ""))
    if not groups:
        out += ["", "No processes in these files."]
    for n, (first, fi, ci, name, steps) in enumerate(groups, 1):
        times = [s["time"] for s in steps if s["time"]]
        where = f"`{os.path.basename(docs[fi]['path'])}`" + (f", container {ci}" if ci else "")
        span = f"; processed {when(min(times))} to {when(max(times))}" if times else ""
        out += ["", f"## {n}. {name}", "", f"From {where}{span}.", ""]
        for i, s in enumerate(steps, 1):
            title_, settings, folded = step(s, defaults)
            extra = []
            if not s["enabled"]:
                extra.append("disabled")
            if s["mask"]:
                m = s["mask"]
                extra.append(f"mask `{m['id']}`" + (" inverted" if m["inverted"] else "")
                             + (" (since deleted)" if m["deleted"] else ""))
            head = f"{i}. **{title_}**" + (f" ({'; '.join(extra)})" if extra else "")
            if len(settings) > 6:
                out.append(head)
                out += [f"   - {x}" for x in settings]
            else:
                out.append(head + (": " + "; ".join(settings) if settings else ""))
            if folded:
                out += ["", f"   <details><summary>{len(folded)} settings</summary>", ""]
                out += [f"   - {x}" for x in folded]
                out += ["", "   </details>", ""]
    return "\n".join(out) + "\n"


def version(v):
    return tuple(int(x) for x in v.split("."))


def need(defaults_path, files):
    cache = load_defaults(defaults_path)
    docs = [read_xpsm(f) for f in files]
    cores = {d["core"] for d in docs if d["core"]}
    lines = []
    known = cache["classes"]
    # Files saved by a newer PixInsight than the one the defaults came from: read them again.
    newest = max(cores, key=version, default="")
    if cache["core"] and newest and version(newest) > version(cache["core"]):
        lines.append("core " + newest)
        known = {}
    classes = sorted({i["class"] for d in docs for i in walk(d["instances"])} - NO_DEFAULTS
                     - {"ImageIdentifier"})
    lines += [c for c in classes if c not in known]
    return lines


def merge(defaults_path, result_path):
    cache = load_defaults(defaults_path)
    with open(result_path, encoding="utf-8") as f:
        r = json.load(f)
    if r.get("core") and r["core"] != cache["core"]:
        cache = {"core": r["core"], "classes": {}}
    for c, x in r.get("classes", {}).items():
        cache["classes"][c] = x
    os.makedirs(os.path.dirname(os.path.abspath(defaults_path)), exist_ok=True)
    tmp = defaults_path + ".part"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(cache, f, indent=1, sort_keys=True)
    os.replace(tmp, defaults_path)
    return [c for c, x in r.get("classes", {}).items() if not x]


def main(argv):
    try:
        if len(argv) >= 3 and argv[0] == "need":
            print("\n".join(need(argv[1], argv[2:])))
        elif len(argv) == 3 and argv[0] == "merge":
            for c in merge(argv[1], argv[2]):
                print(f"warning: PixInsight has no process {c}; its settings are all listed", file=sys.stderr)
        elif len(argv) >= 4 and argv[0] == "render":
            sys.stdout.write(render(argv[1], argv[2], argv[3:]))
        else:
            print(__doc__.split("\n\n")[1], file=sys.stderr)
            return 1
    except (OSError, ET.ParseError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
