#!/usr/bin/env python3
"""S9: checks a generated layer-2 wrapper against its template and its core module.
    python3 -I tools/check_layer2.py <template layer2_neogeo.v> <layer2_cps1.v> <cps_core.v> [<host top.v>]
  1. the port list (direction, width, name, ORDER) is identical to the template's;
  2. every output port is driven exactly once (an `assign` to it, or the output pin of the instantiated core module; a bit-select counts per statement; an `always` assignment counts);
     no input port is driven; no output is driven by two statements;
  3. the instance of the core module connects every pin once, only pins the module has, and every input pin of the module is connected;
  4. (with a host top.v) every port the host's `layer2 l2 (...)` instance connects exists in the wrapper, and every wrapper port is connected by the host.
Exit 0 = pass; every finding is printed."""
import re, sys

def strip_comments(t):
    t = re.sub(r"/\*.*?\*/", "", t, flags=re.S)
    return re.sub(r"//[^\n]*", "", t)

PORT = re.compile(r"\b(input|output|inout)\s+(?:wire\s+|reg\s+)?(signed\s+)?(\[[^\]]*\]\s*)?(\w+)")

def ports(text, module):
    t = strip_comments(text)
    m = re.search(r"\bmodule\s+" + re.escape(module) + r"\b", t)
    if not m:
        sys.exit("check_layer2: module %s not found" % module)
    i = t.index("(", m.end())
    # skip a parameter list: module name #( ... ) ( ports )
    j = m.end()
    if re.match(r"\s*#\s*\(", t[j:]):
        depth = 0; k = t.index("(", j)
        while True:
            if t[k] == "(": depth += 1
            elif t[k] == ")":
                depth -= 1
                if depth == 0: break
            k += 1
        i = t.index("(", k + 1)
    depth = 0; k = i
    while True:
        if t[k] == "(": depth += 1
        elif t[k] == ")":
            depth -= 1
            if depth == 0: break
        k += 1
    head = t[i + 1:k]
    out = []
    for d, sg, w, n in PORT.findall(head):
        out.append((d, (sg or "").strip(), re.sub(r"\s+", "", w or ""), n))
    return out, t[k:]

def instance(body, module):
    m = re.search(r"\b" + re.escape(module) + r"\s+(\w+)\s*\(", body)
    if not m:
        return None, []
    k = m.end() - 1; depth = 0; s = k
    while True:
        if body[k] == "(": depth += 1
        elif body[k] == ")":
            depth -= 1
            if depth == 0: break
        k += 1
    inner = body[s + 1:k]
    pins = []; i = 0
    for pm in re.finditer(r"\.(\w+)\s*\(", inner):
        a = pm.end(); depth = 1; b = a
        while depth:
            if inner[b] == "(": depth += 1
            elif inner[b] == ")": depth -= 1
            b += 1
        pins.append((pm.group(1), inner[a:b - 1].strip()))
    return m.group(1), pins

def main():
    if len(sys.argv) not in (4, 5):
        sys.exit(__doc__)
    tpl, gen, core = [open(p).read() for p in sys.argv[1:4]]
    top = open(sys.argv[4]).read() if len(sys.argv) == 5 else None
    bad = []
    tm = re.search(r"\bmodule\s+(layer2\w*)", strip_comments(tpl)).group(1)
    gm = re.search(r"\bmodule\s+(layer2\w*)", strip_comments(gen)).group(1)
    tp, _ = ports(tpl, tm)
    gp, body = ports(gen, gm)
    # 1
    if [p for p in tp] != [p for p in gp]:
        ts, gs = {p[3]: p for p in tp}, {p[3]: p for p in gp}
        for n in sorted(set(ts) ^ set(gs)): bad.append("port %s only in %s" % (n, "template" if n in ts else "wrapper"))
        for n in sorted(set(ts) & set(gs)):
            if ts[n] != gs[n]: bad.append("port %s differs: %s / %s" % (n, ts[n], gs[n]))
        if not bad: bad.append("same ports, different order")
    print("check_layer2: %d ports in the wrapper, %d in the template, %s" % (len(gp), len(tp), "identical (direction, width, name, order)" if not bad else "DIFFERENT"))
    # the core module
    cm = re.search(r"\bmodule\s+(\w+)", strip_comments(core)).group(1)
    cp, _ = ports(core, cm)
    cdir = {p[3]: p[0] for p in cp}
    iname, pins = instance(body, cm)
    if iname is None:
        bad.append("no instance of %s" % cm)
        pins = []
    seen = {}
    for n, e in pins:
        seen[n] = seen.get(n, 0) + 1
        if n not in cdir: bad.append("instance %s: no such pin %s on %s" % (iname, n, cm))
    for n, c in seen.items():
        if c > 1: bad.append("instance pin %s connected %d times" % (n, c))
    for n, d in cdir.items():
        if n not in seen: bad.append("instance %s: pin %s (%s) of %s not connected" % (iname, n, d, cm))
    # 2
    body_nc = body
    drivers = {p[3]: [] for p in gp}
    for m in re.finditer(r"\bassign\s+(\w+)\s*(\[[^\]]*\])?\s*=", body_nc):
        if m.group(1) in drivers: drivers[m.group(1)].append("assign" + (m.group(2) or ""))
    for n, e in pins:
        if cdir.get(n) == "output":
            m = re.fullmatch(r"(\w+)\s*(\[[^\]]*\])?", e)
            if m and m.group(1) in drivers: drivers[m.group(1)].append("%s.%s" % (iname, n))
            elif m is None and e:
                bad.append("output pin %s.%s goes to the expression %r: a core output must go to a plain name" % (iname, n, e))
    for m in re.finditer(r"\b(\w+)\s*(\[[^\]]*\])?\s*<=", body_nc):
        if m.group(1) in drivers: drivers[m.group(1)].append("always")
    for d, sg, w, n in gp:
        c = drivers[n]
        if d == "output":
            if len(c) == 0: bad.append("output %s is NOT driven" % n)
            elif len(c) > 1: bad.append("output %s is driven %d times: %s" % (n, len(c), ", ".join(c)))
        elif c:
            bad.append("input %s is driven: %s" % (n, ", ".join(c)))
    nout = sum(1 for p in gp if p[0] == "output")
    print("check_layer2: %d outputs, %d driven exactly once, %d inputs not driven" % (nout, sum(1 for p in gp if p[0] == "output" and len(drivers[p[3]]) == 1), sum(1 for p in gp if p[0] == "input" and not drivers[p[3]])))
    print("check_layer2: instance %s of %s: %d pins, every pin of the module connected once" % (iname, cm, len(pins)))
    # 4
    if top is not None:
        tt = strip_comments(top)
        mm = re.search(r"\blayer2\s+(\w+)\s*\(", tt)
        if not mm: bad.append("host top.v: no layer2 instance")
        else:
            _, hp = instance(tt, "layer2")
            hn = {n for n, _ in hp}
            wn = {p[3] for p in gp}
            for n in sorted(hn - wn): bad.append("host connects %s, the wrapper has no such port" % n)
            for n in sorted(wn - hn): bad.append("host does not connect wrapper port %s" % n)
            print("check_layer2: host top.v connects %d ports, the wrapper has %d" % (len(hn), len(wn)))
    for b in bad: print("FAIL: " + b)
    print("check_layer2: %s" % ("FAIL (%d findings)" % len(bad) if bad else "PASS"))
    sys.exit(1 if bad else 0)

main()
