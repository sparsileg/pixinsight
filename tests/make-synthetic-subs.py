#!/usr/bin/env python3
"""Write small synthetic 16-bit FITS subs with ASIAIR-style headers, for the test suite.

Usage: make-synthetic-subs.py OUTDIR COUNT [--type Dark|Bias|Flat] [--exposure S]
                              [--odd-gain N]   (give the first sub a different GAIN)
                              [--level ADU] [--filter NAME]
Pixels: Gaussian around --level ADU (default 2800) (sigma 12) plus 0.2% outliers at 60000 ADU.
"""
import argparse, os, random, struct

W = H = 64

def card(key, value, comment=""):
    if isinstance(value, bool):
        v = "%20s" % ("T" if value else "F")
    elif isinstance(value, str):
        v = "%-20s" % ("'%-8s'" % value)
    else:
        v = "%20s" % value
    return ("%-8s= %s / %s" % (key, v, comment))[:80].ljust(80)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("outdir"); ap.add_argument("count", type=int)
    ap.add_argument("--type", default="Dark"); ap.add_argument("--exposure", type=float, default=0.5)
    ap.add_argument("--odd-gain", type=int)
    ap.add_argument("--level", type=float, default=2800); ap.add_argument("--filter")
    a = ap.parse_args()
    os.makedirs(a.outdir, exist_ok=True)
    rnd = random.Random(42)
    for i in range(1, a.count + 1):
        gain = a.odd_gain if (a.odd_gain is not None and i == 1) else 100
        cards = [card("SIMPLE", True), card("BITPIX", 16), card("NAXIS", 2), card("NAXIS1", W),
                 card("NAXIS2", H), card("BZERO", 32768), card("BSCALE", 1),
                 card("CREATOR", "ZWO ASIAIR Plus"), card("OFFSET", 70), card("SET-TEMP", -10),
                 card("EGAIN", 1.0056), card("XBINNING", 1), card("YBINNING", 1),
                 card("IMAGETYP", a.type), card("EXPOSURE", a.exposure), card("EXPTIME", a.exposure),
                 card("CCD-TEMP", round(-10 + rnd.choice([0, -0.1, 0.1, 0.3, 0.5]), 1)),
                 card("DATE-OBS", "2026-12-09T03:03:%02d" % (i % 60)),
                 card("INSTRUME", "ZWO ASI533MC Pro"), card("BAYERPAT", "RGGB"), card("GAIN", gain),
                 "END".ljust(80)]
        if a.filter:
            cards.insert(-1, card("FILTER", a.filter))
        hdr = "".join(cards).encode()
        hdr += b" " * (-len(hdr) % 2880)
        px = []
        for _ in range(W * H):
            v = 60000 if rnd.random() < 0.002 else int(rnd.gauss(a.level, 12))
            px.append(v - 32768)
        data = struct.pack(">%dh" % len(px), *px)
        data += b"\0" * (-len(data) % 2880)
        name = "%s_%gs_Bin1_gain%d_test_%04d.fit" % (a.type, a.exposure, gain, i)
        with open(os.path.join(a.outdir, name), "wb") as f:
            f.write(hdr + data)

if __name__ == "__main__":
    main()
