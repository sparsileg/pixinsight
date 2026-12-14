#!/usr/bin/env python3
"""select-lights.py — pick the light frames of one filter and work out the camera settings.

Usage: select-lights.py DIR EXT FILTER EQUIPMENT_FILE MIDNIGHT SCALE GAIN BITS

EXT is fit, xisf or empty (both). MIDNIGHT, SCALE, GAIN and BITS override what is worked out from the
frames and the equipment file; pass "" to work it out.

Light frames are the images below DIR with IMAGETYP "Light" (or, without IMAGETYP, inside a
"lights" folder) and the given FILTER, outside "results" and "masters" folders and dot folders.
Prints JSON: {"files", "params", "equipment", "skipped", "exposures", "masters": {"bias",
"dark", "flat", "problems"}} (the session masters, see find_masters), or
{"error": "..."}. Exits 0; 4 if there are no such frames; 1 on other errors.
"""

import json
import os
import re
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


def load_equipment(path):
    """Lines of: telescope | camera | bits | focal_mm [| gain_e_per_adu]"""
    table = []
    if not path or not os.path.isfile(path):
        return table
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            cols = [c.strip() for c in line.split("|")]
            if len(cols) < 4:
                raise ValueError(f"{path}:{n}: want telescope | camera | bits | focal_mm [| gain]")
            table.append({"telescope": cols[0], "camera": cols[1], "bits": number(cols[2]),
                          "focal": number(cols[3]), "gain": number(cols[4]) if len(cols) > 4 else None})
    return table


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
    if len(found["bias"]) > 1:
        problems.append(f"more than one master bias in {folder}")
    one = lambda xs: xs[0]["path"] if len(xs) == 1 else None
    return {"bias": one(found["bias"]), "dark": one(darks), "flat": one(flats), "problems": problems}


def main():
    top, ext, want_filter, equipment_file, o_midnight, o_scale, o_gain, o_bits = sys.argv[1:9]
    equipment = load_equipment(equipment_file)
    wanted = EXTS[ext] if ext else EXTS["fit"] + EXTS["xisf"]
    files, settings, skipped, exposures = [], {}, {"other filter": 0, "not a light": 0}, set()
    for root, dirs, names in os.walk(top):
        dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d.lower() not in ("results", "masters"))
        for name in sorted(names):
            lower = name.lower()
            if not lower.endswith(wanted) or lower.startswith("master"):
                continue
            path = os.path.join(root, name)
            h = xisf_header(path) if lower.endswith(EXTS["xisf"]) else fits_header(path)
            imagetyp = h.get("IMAGETYP", "")
            if not ("light" in imagetyp.lower() or (not imagetyp and os.path.basename(root).lower() == "lights")):
                skipped["not a light"] += 1
                continue
            if h.get("FILTER", "").lower() != want_filter.lower():
                skipped["other filter"] += 1
                continue
            telescope, camera = h.get("TELESCOP", ""), h.get("INSTRUME", "")
            row = next((e for e in equipment if e["telescope"].lower() == telescope.lower()
                        and e["camera"].lower() == camera.lower()), None)
            pixel = number(h.get("XPIXSZ"))
            focal = (row and row["focal"]) or number(h.get("FOCALLEN"))
            scale = number(o_scale) or (206.264806 * pixel / focal if pixel and focal else None)
            gain = number(o_gain) or (row and row["gain"]) or number(h.get("EGAIN"))
            bits = number(o_bits) or (row and row["bits"])
            midnight = number(o_midnight)
            lon = number(h.get("SITELONG"))
            if midnight is None and lon is not None:
                midnight = round(-lon / 15) % 24
            key = (telescope, camera, round(scale, 4) if scale else None,
                   round(gain, 4) if gain else None, bits, midnight)
            s = settings.setdefault(key, {"files": 0, "first": path, "in_table": row is not None})
            s["files"] += 1
            files.append(path)
            exptime = number(h.get("EXPTIME") or h.get("EXPOSURE"))
            if exptime is not None:
                exposures.add(exptime)

    if not files:
        raise NoFrames(f"no {ext + ' ' if ext else ''}light frames with FILTER '{want_filter}' below {top}"
                         + "".join(f"; {n} {k}" for k, n in skipped.items() if n))
    if len(settings) > 1:
        lines = [f"  {t or '?'} + {c or '?'}: scale {sc}, gain {g}, bits {b}, midnight {m} "
                 f"({s['files']} files, e.g. {s['first']})" for (t, c, sc, g, b, m), s in settings.items()]
        raise ValueError("the frames need different settings; run one session at a time "
                         "or set them with options:\n" + "\n".join(lines))
    (telescope, camera, scale, gain, bits, midnight), s = next(iter(settings.items()))
    missing = [n for n, v in (("subframe scale (--scale, or XPIXSZ and FOCALLEN)", scale),
                              ("camera gain (--gain, or EGAIN)", gain),
                              ("camera resolution in bits (--bits, or the equipment file)", bits),
                              ("site local midnight (--midnight, PI_SITE_MIDNIGHT, or SITELONG)", midnight))
               if v is None]
    if missing:
        where = "" if s["in_table"] else (f"; add a line for '{telescope}' | '{camera}' to {equipment_file}")
        raise ValueError("unknown " + ", ".join(missing) + where)
    if bits not in (8, 10, 12, 14, 16):
        raise ValueError(f"camera resolution must be 8, 10, 12, 14 or 16 bits, not {bits:g}")
    print(json.dumps({"files": files, "skipped": skipped,
                      "equipment": f"{telescope} + {camera}",
                      "exposures": sorted(exposures),
                      "masters": find_masters(top, want_filter, sorted(exposures)),
                      "params": {"scale": scale, "gain": gain, "bits": int(bits), "midnight": int(midnight)}}))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, ET.ParseError) as e:
        print(json.dumps({"error": str(e)}))
        sys.exit(4 if isinstance(e, NoFrames) else 1)
