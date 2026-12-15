#!/usr/bin/env python3
"""archive-manifest.py — the manifest of a pi-archive.sh archive copy: building, verifying and
recording where the copy went. Used by pi-archive.sh; only the standard library is used.

  status OUT SRC ITEMS        print what to do with each item: "ACTION<TAB>NAME" lines, ACTION
                              keep (archived and unchanged), new, remake (changed in the project)
                              or stale (in the archive copy, no longer in the project); then
                              "state<TAB>verified|unverified|none"
  build  OUT SRC ITEMS [--commit C] [--override O]... [--warning W]...
                              write OUT/archive.json, reusing what an earlier manifest says of
                              the items kept
  verify OUT SRC              check the archive copy against the project folder (see below);
                              exit 0 when all match, 4 when not
  check-copy OUT LOCATION     check that LOCATION (a copy of OUT, e.g. on the backup drive)
                              holds every item with its manifest SHA-256, read from the disk;
                              exit 0 when it does, 5 when not
  uploaded OUT --to T --location L
                              exit 0 if the current archive copy went to T at L already
  record-upload OUT --to T --location L
                              add that it did to the manifest
ITEMS: --compress NAME... --copy NAME... (the project's top-level items). Each command that
changes the manifest takes --catalog DIR and keeps DIR/PROJECT.json a copy of it.

The archive digest identifies an archive copy's contents: the SHA-256 of the lines
"SHA256  FILE" of its items, sorted by FILE in byte order, as sha256sum writes them:
  cd COPY && ls -A | grep -vx archive.json | LC_ALL=C sort | xargs -d '\\n' sha256sum | sha256sum

verify checks each item:
  7z item    the archive's SHA-256 is the one in the manifest, read from the disk (the
             file's cached pages are dropped first); "7z t" passes; and the archive holds
             exactly the source's files and folders, each file with the source's size and CRC32
  copy item  the file's SHA-256 is the one in the manifest, read from the disk, and it is
             byte for byte the source file
  and the project holds no item the manifest lacks.
"""

import argparse
import datetime
import hashlib
import json
import os
import subprocess
import sys
import zlib

FORMAT = 1
CHUNK = 8 << 20
MANIFEST = "archive.json"


def now():
    return datetime.datetime.now().astimezone().isoformat(timespec="seconds")


def say(*a):
    print(*a, file=sys.stderr)


def drop_cache(path):
    """Write the file's pages out and drop them, so the next read comes from the disk."""
    try:
        fd = os.open(path, os.O_RDONLY)
    except OSError:
        return
    try:
        os.fsync(fd)
        os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
    except OSError:
        pass
    finally:
        os.close(fd)


def sha256(path, from_disk=False):
    if from_disk:
        drop_cache(path)
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while block := f.read(CHUNK):
            h.update(block)
    return h.hexdigest()


def crc32(path):
    crc = 0
    with open(path, "rb") as f:
        while block := f.read(CHUNK):
            crc = zlib.crc32(block, crc)
    return f"{crc:08X}"


def list_7z(path):
    """The entries of a 7z archive: {path: {"dir": bool, "size": int, "crc": str}}."""
    out = subprocess.run(["7z", "l", "-slt", "--", path], capture_output=True, text=True,
                         check=True).stdout
    entries, cur, started = {}, {}, False

    def flush():
        if "Path" in cur:
            entries[cur["Path"]] = {"dir": cur.get("Attributes", "").startswith("D"),
                                    "size": int(cur.get("Size") or 0),
                                    "crc": cur.get("CRC", "").strip().upper()}
    for line in out.splitlines():
        if line.startswith("----------"):
            started = True
        elif not started:
            continue
        elif not line.strip():
            flush()
            cur = {}
        elif " =" in line:
            k, _, v = line.partition(" =")
            cur[k] = v[1:] if v.startswith(" ") else v
    flush()
    return entries


def source_entries(src, name):
    """The files and folders of item NAME in SRC, as paths relative to SRC: {path: is_dir}."""
    top = os.path.join(src, name)
    if not os.path.isdir(top):
        return {name: False}
    found = {name: True}
    for root, dirs, files in os.walk(top):
        rel = os.path.relpath(root, src)
        for d in dirs:
            found[os.path.join(rel, d)] = True
        for f in files:
            found[os.path.join(rel, f)] = False
    return found


def fingerprint(src, name):
    """A hash of each file's path, size and modification time in item NAME: cheap (no file
    is read) and different as soon as anything in the item is added, removed or changed."""
    h = hashlib.sha256()
    for p, is_dir in sorted(source_entries(src, name).items()):
        if is_dir:
            h.update(f"{p}/\n".encode(errors="surrogateescape"))
        else:
            st = os.stat(os.path.join(src, p))
            h.update(f"{p}\t{st.st_size}\t{st.st_mtime_ns}\n".encode(errors="surrogateescape"))
    return h.hexdigest()


def archive_digest(items):
    lines = sorted((i["file"].encode(errors="surrogateescape"), i["sha256"]) for i in items)
    return hashlib.sha256(b"".join(s.encode() + b"  " + f + b"\n" for f, s in lines)).hexdigest()


def load(out):
    path = os.path.join(out, MANIFEST)
    if not os.path.exists(path):
        return None
    with open(path) as f:
        return json.load(f)


def save(manifest, out, catalog):
    data = json.dumps(manifest, indent=2) + "\n"
    for path in (os.path.join(out, MANIFEST), os.path.join(catalog, manifest["project"] + ".json")):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        tmp = path + ".tmp"
        with open(tmp, "w") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, path)


def is_verified(m):
    v = (m or {}).get("verifications") or []
    return bool(v) and v[-1]["ok"] and v[-1].get("digest") == m.get("digest")


def planned(a):
    return [(n, "7z") for n in a.compress] + [(n, "copy") for n in a.copy]


def unchanged(old, name, kind, a, prints=None):
    """The earlier manifest's entry for the item, if the item and its archived file are as
    that manifest describes them."""
    i = old.get(name)
    if not i or i["kind"] != kind:
        return None
    path = os.path.join(a.out, i["file"])
    if not os.path.isfile(path) or os.path.getsize(path) != i["size"]:
        return None
    fp = prints[name] if prints else fingerprint(a.src, name)
    return i if i.get("source_fingerprint") == fp else None


def status(a):
    m = load(a.out)
    old = {i["name"]: i for i in (m or {}).get("items", [])}
    names = set()
    for name, kind in planned(a):
        names.add(name)
        if unchanged(old, name, kind, a):
            print(f"keep\t{name}")
        else:
            print(f"{'remake' if name in old else 'new'}\t{name}")
    for name in sorted(set(old) - names):
        print(f"stale\t{old[name]['file']}")
    print("state\t" + ("none" if m is None else "verified" if is_verified(m) else "unverified"))
    return 0


def build(a):
    m = load(a.out) or {}
    old = {i["name"]: i for i in m.get("items", [])}
    items = []
    for name, kind in planned(a):
        fp = fingerprint(a.src, name)
        keep = unchanged(old, name, kind, a, {name: fp})
        if keep:
            items.append(keep)
            continue
        path = os.path.join(a.out, name + ".7z" if kind == "7z" else name)
        item = {"name": name, "kind": kind, "file": os.path.basename(path),
                "size": os.path.getsize(path), "sha256": sha256(path), "source_fingerprint": fp}
        if kind == "7z":
            entries = list_7z(path)
            files = [{"path": p, "size": e["size"], "crc32": e["crc"]}
                     for p, e in sorted(entries.items()) if not e["dir"]]
            item.update({
                "source": "folder" if os.path.isdir(os.path.join(a.src, name)) else "file",
                "source_size": sum(f["size"] for f in files),
                "folders": sorted(p for p, e in entries.items() if e["dir"]),
                "files": files})
        items.append(item)
    manifest = {
        "format": FORMAT,
        "project": os.path.basename(a.src.rstrip("/")),
        "created": m.get("created", now()),
        "updated": now(),
        "tool": {"name": "pi-archive.sh", "commit": a.commit or None},
        "source": a.src,
        "archive_copy": a.out,
        "digest": archive_digest(items),
        "overrides": a.override,
        "warnings": a.warning,
        "totals": {"source_bytes": sum(i.get("source_size", i["size"]) for i in items),
                   "archived_bytes": sum(i["size"] for i in items),
                   "items": len(items)},
        "items": items,
        "verifications": m.get("verifications", []),
        "uploads": m.get("uploads", []),
    }
    save(manifest, a.out, a.catalog)
    say(f"Manifest: {os.path.join(a.out, MANIFEST)} (digest {manifest['digest'][:16]}...)")
    say(f"Catalog:  {os.path.join(a.catalog, manifest['project'] + '.json')}")
    return 0


def verify_7z(item, a, problems):
    archive = os.path.join(a.out, item["file"])
    if not os.path.isfile(archive):
        problems.append("archive file missing")
        return
    if sha256(archive, from_disk=True) != item["sha256"]:
        problems.append("archive's SHA-256 differs from the manifest (damaged on disk?)")
        return
    if subprocess.run(["7z", "t", "-bso0", "-bsp0", "-bse0", "--", archive]).returncode:
        problems.append("7z t failed")
        return
    entries = list_7z(archive)
    src = source_entries(a.src, item["name"])
    for p in sorted(set(src) - set(entries)):
        problems.append(f"in the project, not in the archive: {p}")
    for p in sorted(set(entries) - set(src)):
        problems.append(f"in the archive, not in the project: {p}")
    for p in sorted(set(src) & set(entries)):
        e, is_dir = entries[p], src[p]
        if is_dir != e["dir"]:
            problems.append(f"file in one, folder in the other: {p}")
        elif not is_dir:
            path = os.path.join(a.src, p)
            size = os.path.getsize(path)
            if size != e["size"]:
                problems.append(f"size differs ({size} in the project, {e['size']} archived): {p}")
            elif size and crc32(path) != e["crc"]:
                problems.append(f"contents differ (CRC32): {p}")


def same_bytes(x, y):
    with open(x, "rb") as f, open(y, "rb") as g:
        while True:
            a, b = f.read(CHUNK), g.read(CHUNK)
            if a != b:
                return False
            if not a:
                return True


def verify_copy(item, a, problems):
    path, src = os.path.join(a.out, item["file"]), os.path.join(a.src, item["name"])
    if not os.path.isfile(path):
        problems.append("copied file missing")
    elif sha256(path, from_disk=True) != item["sha256"]:
        problems.append("SHA-256 differs from the manifest (damaged on disk?)")
    elif not os.path.isfile(src):
        problems.append("no longer in the project")
    elif not same_bytes(path, src):
        problems.append("differs from the project's file (changed since archiving?)")


def report(name, problems):
    if not problems:
        say(f"  verified  {name}")
        return
    say(f"  DIFFERS   {name}")
    for p in problems[:20]:
        say(f"      {p}")
    if len(problems) > 20:
        say(f"      ... and {len(problems) - 20} more")


def verify(a):
    m = load(a.out)
    if m is None:
        say(f"error: no manifest in {a.out}")
        return 1
    os.sync()
    failed = 0
    for item in m["items"]:
        problems = []
        (verify_7z if item["kind"] == "7z" else verify_copy)(item, a, problems)
        report(item["file"], problems)
        failed += bool(problems)
    known = {i["name"] for i in m["items"]}
    extra = sorted(n for n in os.listdir(a.src) if n not in known)
    for n in extra:
        say(f"  MISSING   {n} (in the project, not in the archive copy)")
    ok = not failed and not extra
    m["verifications"].append({"at": now(), "ok": ok, "digest": m["digest"],
                               "items": len(m["items"]), "differ": failed, "missing": extra})
    save(m, a.out, a.catalog)
    say()
    if ok:
        say(f"Verified: all {len(m['items'])} items match the project.")
        return 0
    say(f"NOT verified: {failed} item(s) differ, {len(extra)} missing. Run pi-archive.sh again "
        f"to remake the items changed in the project; an item damaged in the archive copy, delete "
        f"its file from {a.out} first.")
    return 4


def check_copy(a):
    m = load(a.out)
    os.sync()
    failed = 0
    for item in m["items"]:
        path = os.path.join(a.location, item["file"])
        problems = []
        if not os.path.isfile(path):
            problems.append("missing")
        elif os.path.getsize(path) != item["size"]:
            problems.append("size differs from the manifest")
        elif sha256(path, from_disk=True) != item["sha256"]:
            problems.append("SHA-256 differs from the manifest")
        report(item["file"], problems)
        failed += bool(problems)
    known = {i["file"] for i in m["items"]} | {MANIFEST, MANIFEST + ".updating"}
    for n in sorted(set(os.listdir(a.location)) - known):
        say(f"  note      {n} is there but not in the archive copy (left as it is)")
    return 5 if failed else 0


def uploaded(a):
    m = load(a.out)
    return 0 if any(u["to"] == a.to and u["location"] == a.location and
                    u["digest"] == m["digest"] for u in m.get("uploads", [])) else 1


def record_upload(a):
    m = load(a.out)
    m["uploads"].append({"to": a.to, "location": a.location, "at": now(), "digest": m["digest"]})
    save(m, a.out, a.catalog)
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("mode", choices=["status", "build", "verify", "check-copy", "uploaded",
                                     "record-upload"])
    ap.add_argument("out")
    ap.add_argument("src", nargs="?", help="the project folder, or LOCATION for check-copy")
    ap.add_argument("--catalog")
    ap.add_argument("--commit", default="")
    ap.add_argument("--override", action="append", default=[])
    ap.add_argument("--warning", action="append", default=[])
    ap.add_argument("--compress", action="append", default=[])
    ap.add_argument("--copy", action="append", default=[])
    ap.add_argument("--to")
    ap.add_argument("--location")
    a = ap.parse_args()
    a.out = os.path.abspath(a.out)
    if a.mode == "check-copy":
        a.location = a.src
    elif a.src:
        a.src = os.path.abspath(a.src)
    return {"status": status, "build": build, "verify": verify, "check-copy": check_copy,
            "uploaded": uploaded, "record-upload": record_upload}[a.mode](a)


if __name__ == "__main__":
    sys.exit(main())
