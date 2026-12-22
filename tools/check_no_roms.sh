#!/usr/bin/env bash
# No game data in the repository (run before every release). A tracked file is refused when
#   - its name says ROM set, MiSTer .rom / MRA, firmware dump, game frame or build output,
#   - it is binary (holds a NUL byte) or larger than 1 MB.
#   tools/check_no_roms.sh                       the tracked files
#   tools/check_no_roms.sh --against <rom dir>   also: no 16 byte piece of the files in <rom dir> (your own assembled .rom files; unzipped ROM chips miss interleaved data) is in a
#                                                tracked file, raw or as a hex string in either byte order
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec python3 -I - "$ROOT" "$@" <<'PY'
import os, re, subprocess, sys
root, args = sys.argv[1], sys.argv[2:]
files = [f for f in subprocess.run(["git", "-C", root, "ls-files", "-z"], capture_output=True, check=True).stdout.decode().split("\0") if f]
names = re.compile(r"\.(rom|zip|7z|mra|bin|hex\.gz|gz|rbf|png|jpg|ppm|pbm|bit|dcp|cor|cfw|mem|wav|mp4)$", re.I)
bad, blobs = [], {}
for f in files:
    p = os.path.join(root, f)
    d = open(p, "rb").read()
    if names.search(f):
        bad.append((f, "file type"))
    elif b"\0" in d or len(d) > 1 << 20:
        bad.append((f, "binary or larger than 1 MB"))
    blobs[f] = d
if args[:1] == ["--against"]:
    pieces = {}
    for dp, _, ns in os.walk(args[1]):
        for n in ns:
            d = open(os.path.join(dp, n), "rb").read()
            for i in range(0, len(d) - 15, 16):
                w = d[i:i + 16]
                if len(set(w)) >= 6:                      # fill and simple patterns say nothing
                    pieces[w] = n
                    pieces[w[::-1]] = n
    if not pieces:
        sys.exit("check_no_roms: nothing to compare in %s (put your .rom files there)" % args[1])
    for f, d in blobs.items():
        runs = [d] + [bytes.fromhex(h.decode()) for h in re.findall(rb"(?:[0-9a-fA-F]{2}){16,}", d.replace(b"_", b""))]
        hit = next((pieces[r[i:i + 16]] for r in runs for i in range(len(r) - 15) if r[i:i + 16] in pieces), None)
        if hit:
            bad.append((f, "holds bytes of " + hit))
for f, why in bad:
    print("ROM CONTENT? %s: %s" % (f, why))
print("check_no_roms: " + ("%d finding(s)" % len(bad) if bad else "ok (%d files)" % len(files)))
sys.exit(1 if bad else 0)
PY
