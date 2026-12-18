#!/usr/bin/env python3
"""select-lights.py — pick the light frames of one filter and work out the camera settings.

Usage: select-lights.py DIR EXT FILTER MIDNIGHT SCALE GAIN BITS
       select-lights.py --filter-of DIR EXT

--filter-of prints the FILTER of the first light frame below DIR (in sorted order) and exits 0;
exits 4 if there is no light frame, or the first has no FILTER.

EXT is fit, xisf or empty (both). MIDNIGHT, SCALE, GAIN and BITS override what is worked out from the
frames' headers; pass "" to work it out. What neither gives gets a nominal value (scale 1, gain 1,
16 bits, midnight 0 UTC), with a note: these only set the units of SubframeSelector's
measurements, not which frames the default approval expressions reject.

Light frames are the images below DIR with IMAGETYP "Light" (or, without IMAGETYP, inside a
"lights" folder) and the given FILTER, outside "results" and "masters" folders and dot folders.
Prints JSON: {"files", "params", "notes", "equipment", "skipped", "exposures", "masters": {"bias",
"dark", "flat", "problems"}} (the session masters, see find_masters), or
{"error": "..."}. Exits 0; 4 if there are no such frames; 1 on other errors.
"""

import json
import os
import re
import statistics
import sys
import xml.etree.ElementTree as ET

EXTS = {"fit": (".fit", ".fits", ".fts"), "xisf": (".xisf",)}


class NoFrames(ValueError):
    pass


def fits_header(path):
    keys = {}
    with open(path, "rb") as f:
        while True:
            block = f.read(2880)
            if len(block) < 2880:
                return keys
            for i in range(0, 2880, 80):
                card = block[i:i + 80].decode("latin-1")
                name = card[:8].strip()
                if name == "END":
                    return keys
                if card[8:10] != "= " or name in keys:
                    continue
                value = card[10:]
                if value.lstrip().startswith("'"):
                    m = re.match(r"\s*'((?:[^']|'')*)'", value)
                    keys[name] = m.group(1).replace("''", "'").strip() if m else ""
                else:
                    keys[name] = value.split("/", 1)[0].strip()


def xisf_header(path):
    with open(path, "rb") as f:
        if f.read(8) != b"XISF0100":
            return {}
        length = int.from_bytes(f.read(4), "little")
        f.read(4)
        root = ET.fromstring(f.read(length))
    keys = {}
    for el in root.iter():
        if el.tag.endswith("FITSKeyword"):
            name, value = el.get("name", "").strip(), el.get("value", "").strip()
            if name and name not in keys:
                keys[name] = value[1:-1].replace("''", "'").strip() if value.startswith("'") else value
    return keys


def number(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def find_masters(top, want_filter, exposures):
    """The session's master bias, dark and flat for these lights, from TOP/masters: the dark
    of the lights' exposure, the flat of their filter, any bias. Type, exposure and filter
    come from the header (IMAGETYP, EXPTIME, FILTER), else from the file name
    (MasterDark_..._300s_..., MasterFlat_FILTER_duo_...)."""
    folder = os.path.join(top, "masters")
    found = {"bias": [], "dark": [], "flat": []}
    if os.path.isdir(folder):
        for name in sorted(os.listdir(folder)):
            lower = name.lower()
            if not lower.endswith(EXTS["fit"] + EXTS["xisf"]):
                continue
            path = os.path.join(folder, name)
            h = xisf_header(path) if lower.endswith(EXTS["xisf"]) else fits_header(path)
            imagetyp = h.get("IMAGETYP", "").lower()
            kind = next((k for k in found if k in imagetyp or lower.startswith("master" + k)), None)
            if not kind:
                continue
            exposure = number(h.get("EXPTIME") or h.get("EXPOSURE"))
            if exposure is None:
                m = re.search(r"_(\d+(?:\.\d+)?)s(?:_|\.)", name)
                exposure = float(m.group(1)) if m else None
            filt = h.get("FILTER") or (re.search(r"FILTER[-_]([^_.]+)", name) or [None, ""])[1]
            found[kind].append({"path": path, "exposure": exposure, "filter": filt})
    problems = []
    exposure = exposures[0] if len(exposures) == 1 else None
    darks = [d for d in found["dark"] if exposure is not None and d["exposure"] == exposure]
    if not darks and len(found["dark"]) == 1 and found["dark"][0]["exposure"] is None:
        darks = found["dark"]
    flats = [f for f in found["flat"] if f["filter"].lower() == want_filter.lower()]
    if len(exposures) > 1:
        problems.append("the lights have more than one exposure (" + ", ".join(f"{e:g}s" for e in exposures)
                        + "); give each its own session")
    elif len(darks) != 1:
        problems.append(f"{'no' if not darks else 'more than one'} {exposure:g}s master dark in {folder}")
    if len(flats) != 1:
        problems.append(f"{'no' if not flats else 'more than one'} master flat for filter {want_filter} in {folder}")
    for kind, xs in (("bias", found["bias"]), ("dark", darks), ("flat", flats)):
        if len(xs) == 1 and not xs[0]["path"].lower().endswith(EXTS["xisf"]):
            problems.append(f"the master {kind} must be XISF for ImageCalibration: {xs[0]['path']}")
    if len(found["bias"]) > 1:
        problems.append(f"more than one master bias in {folder}")
    one = lambda xs: xs[0]["path"] if len(xs) == 1 else None
    return {"bias": one(found["bias"]), "dark": one(darks), "flat": one(flats), "problems": problems}


def images(top, wanted):
    """(path, header) of each image file below TOP with an extension in WANTED, in sorted order,
    leaving out masters and the results, masters and dot folders."""
    for root, dirs, names in os.walk(top):
        dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d.lower() not in ("results", "masters"))
        for name in sorted(names):
            lower = name.lower()
            if not lower.endswith(wanted) or lower.startswith("master"):
                continue
            path = os.path.join(root, name)
            yield path, xisf_header(path) if lower.endswith(EXTS["xisf"]) else fits_header(path)


def is_light(path, h):
    imagetyp = h.get("IMAGETYP", "")
    return "light" in imagetyp.lower() or (not imagetyp and os.path.basename(os.path.dirname(path)).lower() == "lights")


def filter_of(top, ext):
    """The FILTER of the first light frame below TOP, or None."""
    for path, h in images(top, EXTS[ext] if ext else EXTS["fit"] + EXTS["xisf"]):
        if is_light(path, h):
            return h.get("FILTER", "").strip() or None
    return None


def main():
    if sys.argv[1:2] == ["--filter-of"]:
        f = filter_of(sys.argv[2], sys.argv[3] if len(sys.argv) > 3 else "")
        if f:
            print(f)
        sys.exit(0 if f else 4)
    top, ext, want_filter, o_midnight, o_scale, o_gain, o_bits = sys.argv[1:8]
    wanted = EXTS[ext] if ext else EXTS["fit"] + EXTS["xisf"]
    files, rigs, skipped, exposures = [], {}, {"other filter": 0, "not a light": 0}, set()
    found = {"scale": [], "gain": [], "midnight": []}
    for path, h in images(top, wanted):
        if not is_light(path, h):
            skipped["not a light"] += 1
            continue
        if h.get("FILTER", "").lower() != want_filter.lower():
            skipped["other filter"] += 1
            continue
        telescope, camera = h.get("TELESCOP", ""), h.get("INSTRUME", "")
        pixel, focal = number(h.get("XPIXSZ")), number(h.get("FOCALLEN"))
        scale = number(o_scale) or (206.264806 * pixel / focal if pixel and focal else None)
        gain = number(o_gain) or number(h.get("EGAIN"))
        midnight = number(o_midnight)
        lon = number(h.get("SITELONG"))
        if midnight is None and lon is not None:
            midnight = round(-lon / 15) % 24
        for k, v in (("scale", scale), ("gain", gain), ("midnight", midnight)):
            if v is not None:
                found[k].append(v)
        r = rigs.setdefault((telescope, camera), {"files": 0, "first": path})
        r["files"] += 1
        files.append(path)
        exptime = number(h.get("EXPTIME") or h.get("EXPOSURE"))
        if exptime is not None:
            exposures.add(exptime)

    if not files:
        raise NoFrames(f"no {ext + ' ' if ext else ''}light frames with FILTER '{want_filter}' below {top}"
                         + "".join(f"; {n} {k}" for k, n in skipped.items() if n))
    if len(rigs) > 1:
        lines = [f"  {t or '?'} + {c or '?'}: {r['files']} frame{'s' if r['files'] > 1 else ''}, e.g. {r['first']}"
                 for (t, c), r in rigs.items()]
        raise ValueError("the frames come from more than one telescope or camera; "
                         "run one session at a time:\n" + "\n".join(lines))
    telescope, camera = next(iter(rigs))
    # The headers can differ a little from frame to frame (FOCALLEN after refocusing, say);
    # the median stands for the session. These only set the units of the measurements.
    scale, gain, midnight = (statistics.median(found[k]) if found[k] else None
                             for k in ("scale", "gain", "midnight"))
    bits = number(o_bits)
    notes = []
    if scale is None:
        scale = 1
        notes.append("no XPIXSZ and FOCALLEN in the headers: FWHM in pixels (--scale to set it)")
    if gain is None:
        gain = 1
        notes.append("no EGAIN in the headers: gain 1, Median and Noise in ADU (--gain to set it)")
    if bits is None:
        bits = 16
    if midnight is None:
        midnight = 0
        notes.append("no SITELONG in the headers: local midnight 0 UTC (--midnight to set it)")
    if bits not in (8, 10, 12, 14, 16):
        raise ValueError(f"camera resolution must be 8, 10, 12, 14 or 16 bits, not {bits:g}")
    print(json.dumps({"files": files, "skipped": skipped, "notes": notes,
                      "equipment": f"{telescope} + {camera}",
                      "exposures": sorted(exposures),
                      "masters": find_masters(top, want_filter, sorted(exposures)),
                      "params": {"scale": scale, "gain": gain, "bits": int(bits), "midnight": int(round(midnight))}}))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, ET.ParseError) as e:
        print(json.dumps({"error": str(e)}))
        sys.exit(4 if isinstance(e, NoFrames) else 1)
