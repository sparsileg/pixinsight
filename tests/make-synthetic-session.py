#!/usr/bin/env python3
"""Write a small synthetic imaging session for the test suite: CFA light frames with stars,
and the session's masters.

Usage: make-synthetic-session.py SESSION_DIR FILTER COUNT [--exposure S] [--bias]
                                 [--cloudy N] [--trailed N] [--bright N] [--xisf-headers N]
                                 [--bare]

Writes SESSION_DIR/lights/Light_*.fit (COUNT frames, 16-bit FITS, ASIAIR-style headers with
TELESCOP, XPIXSZ, FOCALLEN, SITELONG, FILTER) and SESSION_DIR/masters/ (FITS: convert them to
XISF with PixInsight, as ImageCalibration wants XISF masters) with a master dark of
the exposure, a master flat of the filter and, with --bias, a master bias. Frame N (counted
from 1) can be made bad:
  --cloudy N    only a quarter of the stars (cloud over part of the field)
  --trailed N   stars stretched along x (a mount bump or lost guiding)
  --bright N    sky four times brighter (moon, dawn)
--xisf-headers N also writes N header-only .xisf "lights" (for selection tests only: they
hold no image).
"""
import argparse, math, os, random, struct

W = H = 384
OFFSET, SKY = 2800, 1000


def card(key, value):
    if isinstance(value, bool):
        v = "%20s" % ("T" if value else "F")
    elif isinstance(value, str):
        v = "%-20s" % ("'%-8s'" % value)
    else:
        v = "%20s" % value
    return ("%-8s= %s" % (key, v))[:80].ljust(80)


def headers(imagetyp, exposure, filt=None):
    h = [("IMAGETYP", imagetyp), ("EXPOSURE", exposure), ("EXPTIME", exposure),
         ("INSTRUME", "ZWO ASI533MC Pro"), ("TELESCOP", "Test Refractor"), ("XPIXSZ", 3.76),
         ("FOCALLEN", 805), ("EGAIN", 1.0056), ("GAIN", 100), ("OFFSET", 70),
         ("SET-TEMP", -20), ("CCD-TEMP", -20.0), ("BAYERPAT", "RGGB"), ("SITELONG", -78.2),
         ("XBINNING", 1), ("YBINNING", 1)]
    if filt:
        h.append(("FILTER", filt))
    return h


def write_fits(path, keys, pixels):
    cards = [card("SIMPLE", True), card("BITPIX", 16), card("NAXIS", 2), card("NAXIS1", W),
             card("NAXIS2", H), card("BZERO", 32768), card("BSCALE", 1)]
    cards += [card(k, v) for k, v in keys] + ["END".ljust(80)]
    hdr = "".join(cards).encode()
    hdr += b" " * (-len(hdr) % 2880)
    data = struct.pack(">%dh" % len(pixels), *(max(0, min(65535, int(v))) - 32768 for v in pixels))
    data += b"\0" * (-len(data) % 2880)
    with open(path, "wb") as f:
        f.write(hdr + data)


def write_xisf_header(path, keys):
    kw = "".join('<FITSKeyword name="%s" value="%s" comment=""/>' %
                 (k, "'%s'" % v if isinstance(v, str) else v) for k, v in keys)
    xml = ('<?xml version="1.0" encoding="UTF-8"?><xisf version="1.0" '
           'xmlns="http://www.pixinsight.com/xisf"><Image geometry="%d:%d:1" '
           'sampleFormat="UInt16" location="attachment:0:0">%s</Image></xisf>' % (W, H, kw)).encode()
    with open(path, "wb") as f:
        f.write(b"XISF0100" + struct.pack("<I", len(xml)) + b"\0" * 4 + xml)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("session"); ap.add_argument("filter"); ap.add_argument("count", type=int)
    ap.add_argument("--exposure", type=float, default=300)
    ap.add_argument("--bias", action="store_true")
    for bad in ("cloudy", "trailed", "bright"):
        ap.add_argument("--" + bad, type=int, action="append", default=[])
    ap.add_argument("--xisf-headers", type=int, default=0)
    ap.add_argument("--bare", action="store_true",
                    help="lights without XPIXSZ, FOCALLEN, EGAIN and SITELONG")
    a = ap.parse_args()
    lights, masters = os.path.join(a.session, "lights"), os.path.join(a.session, "masters")
    os.makedirs(lights, exist_ok=True)
    os.makedirs(masters, exist_ok=True)
    rnd = random.Random(7)
    stars = [(rnd.uniform(12, W - 12), rnd.uniform(12, H - 12), rnd.uniform(3000, 30000))
             for _ in range(150)]
    exp = a.exposure

    for i in range(1, a.count + 1):
        sky = SKY * (4 if i in a.bright else 1)
        sx, sy = (5.0, 1.2) if i in a.trailed else (1.3, 1.3)
        dx, dy = rnd.uniform(-2, 2), rnd.uniform(-2, 2)
        img = [OFFSET + sky + rnd.gauss(0, math.sqrt(sky)) for _ in range(W * H)]
        for x0, y0, peak in (stars[:len(stars) // 4] if i in a.cloudy else stars):
            x0, y0 = x0 + dx, y0 + dy
            for y in range(int(y0 - 4 * sy), int(y0 + 4 * sy) + 2):
                for x in range(int(x0 - 4 * sx), int(x0 + 4 * sx) + 2):
                    if 0 <= x < W and 0 <= y < H:
                        img[y * W + x] += peak * math.exp(-((x - x0) ** 2 / (2 * sx * sx)
                                                            + (y - y0) ** 2 / (2 * sy * sy)))
        keys = headers("Light", exp, a.filter) + [("DATE-OBS", "2026-12-09T03:%02d:00" % (i % 60))]
        if a.bare:
            keys = [(k, v) for k, v in keys if k not in ("XPIXSZ", "FOCALLEN", "EGAIN", "SITELONG")]
        write_fits(os.path.join(lights, "Light_T_%gs_Bin1_gain100_test_%04d.fit" % (exp, i)), keys, img)

    for i in range(1, a.xisf_headers + 1):
        write_xisf_header(os.path.join(lights, "Light_T_%gs_test_x%04d.xisf" % (exp, i)),
                          headers("Light", exp, a.filter))

    write_fits(os.path.join(masters, "MasterDark_2027_533MC_gain100_%gs_-20C.fit" % exp),
               headers("Master Dark", exp), [OFFSET + rnd.gauss(0, 2) for _ in range(W * H)])
    write_fits(os.path.join(masters, "MasterFlat_FILTER_%s_20261209.fit" % a.filter),
               headers("Master Flat", 1.0, a.filter), [30000 + rnd.gauss(0, 30) for _ in range(W * H)])
    if a.bias:
        write_fits(os.path.join(masters, "MasterBias_2027_533MC_gain100_-20C.fit"),
                   headers("Master Bias", 0.0), [OFFSET + rnd.gauss(0, 2) for _ in range(W * H)])


if __name__ == "__main__":
    main()
