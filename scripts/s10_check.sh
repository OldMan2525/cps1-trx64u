#!/usr/bin/env bash
# S10: checks of the CPS-1 app without a RISC-V compiler (this workspace, or the VM): compiles desc.toml against sdk.toml / gateware.toml with the TRX tree's own tools, makes the driver table
# the way the real link does, compiles app/lib/*.cc with the host compiler against the base's headers (-fsyntax-only) and runs the native loader bench (app/tests/test_cps1load.cc).
#   TRX=<MultiCore tree> bash scripts/s10_check.sh [syntax|bench|all]      (TRX defaults to ~/TRX64U-MultiCore)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TRX="${TRX:-$HOME/TRX64U-MultiCore}"
APP="${APP:-$HERE/app}"
OUT="${OUT:-$(mktemp -d "${TMPDIR:-/tmp}/s10chk.XXXXXX")}"
STAGE="${1:-all}"
fatal() { echo "FATAL: $*"; exit 1; }
[ -f "$TRX/tools/descrec.py" ] && [ -f "$TRX/coreapp/src/desc.h" ] || fatal "$TRX is not a MultiCore tree"
[ -f "$APP/desc.toml" ] && [ -f "$APP/lib/cps1.cc" ] || fatal "no app files in $APP"
LIB="$APP/lib"
# the include path of tests/coreapp/run.sh (the real link has the SDK package's headers, the same files)
INC=(-DVIDEOMODE_NO_BOARD=1 -I"$TRX/coreapp/src" -I"$TRX/uicore" -I"$TRX/coreapp/cores" -I"$TRX/app/loaders" -I"$TRX/app/video" -I"$TRX/app/view" -I"$TRX/app/lib/cbm1541" -I"$TRX/app/edit"
     -I"$TRX/host/app/lib" -I"$TRX/host-app/software/io/c64" -I"$TRX/host-app/software/io/usb" -I"$TRX/tests/coreapp" -I"$OUT/lib" -I"$OUT/drvt/drv")
# lib/ must hold the generated register header like the installed layout: use a staging copy
mkdir -p "$OUT/lib" "$OUT/drv"
cp "$APP"/lib/* "$OUT/lib/"; cp "$APP/cps1_regs.h" "$OUT/lib/"
cp "$APP/desc.toml" "$APP/sdk.toml" "$APP/gateware.toml" "$OUT/"

stage_syntax() {
  python3 -I "$TRX/tools/descrec.py" compile "$OUT/desc.toml" "$OUT/desc.bin" --maps "$TRX/app/sdkpkg/maps" --sizes "$OUT/sdk.toml" > "$OUT/descrec.log" 2>&1 || { tail -20 "$OUT/descrec.log"; fatal "desc.toml does not compile"; }
  echo "S10 check: desc.toml compiles ($(stat -c %s "$OUT/desc.bin") bytes)"
  python3 - "$TRX" "$OUT" <<'PY' || fatal "driver table"
import os, sys
root, out = sys.argv[1:]
sys.path.insert(0, os.path.join(root, "tools"))
import app_build, descrec
sdk = descrec.toml_loads(open(os.path.join(out, "sdk.toml")).read())["app"]
base = os.path.join(root, "coreapp", "gateware", sdk.get("base_toml_a", "shared.toml"))
app_build.merge_a({"toml-a": os.path.join(out, "gateware.toml"), "toml-b": os.path.join(out, "sdk.toml"), "base-toml-a": base},
                  list(sdk["base_blocks"]), [os.path.join(root, "app", "sdkpkg", "maps")], os.path.join(out, "drvt"))
PY
  local inc=("${INC[@]}" -std=c++17 -Wall -Wextra -Wno-unused-parameter -Wno-missing-field-initializers)
  for f in cps1.cc cps1load.cc cps1dump.cc; do
    g++ "${inc[@]}" -fsyntax-only "$OUT/lib/$f" 2> "$OUT/$f.log" || { head -30 "$OUT/$f.log"; fatal "$f does not compile"; }
    [ ! -s "$OUT/$f.log" ] || head -10 "$OUT/$f.log"
    echo "S10 check: $f compiles (-fsyntax-only, host g++, base headers of $TRX)"
  done
}

stage_bench() {
  [ -d "$OUT/drvt/drv" ] || stage_syntax
  local t="$APP/tests/test_cps1load.cc"
  [ -f "$t" ] || fatal "no $t"
  g++ "${INC[@]}" -std=c++17 -O1 -g -Wall -Wno-unused-parameter -o "$OUT/test_cps1load" "$t" "$OUT/lib/cps1load.cc" 2> "$OUT/bench_build.log" || { head -30 "$OUT/bench_build.log"; fatal "the bench does not build"; }
  "$OUT/test_cps1load"
  g++ "${INC[@]}" -std=c++17 -O1 -g -Wall -Wno-unused-parameter -o "$OUT/test_cps1dump" "$APP/tests/test_cps1dump.cc" "$OUT/lib/cps1dump.cc" "$OUT/lib/cps1load.cc" 2> "$OUT/dump_build.log" || { head -30 "$OUT/dump_build.log"; fatal "the dump bench does not build"; }
  "$OUT/test_cps1dump" "$OUT/cps1dump.bin" "$OUT/synth.rom" "$OUT/sim_vram.bin"
}

# the compiled-in descriptor (lib/cps1.cc) against the record compiled from desc.toml: settings (values, default, when, operation or register bits), tasks, file type, slot, pad, video, freeze
stage_desc() {
  [ -f "$OUT/desc.bin" ] || stage_syntax
  g++ "${INC[@]}" -std=c++17 -w -o "$OUT/dump_cps1desc" "$APP/tests/dump_cps1desc.cc" "$OUT/lib/cps1.cc" "$OUT/lib/cps1load.cc" "$OUT/lib/cps1dump.cc" -Wl,--unresolved-symbols=ignore-all || fatal "dump_cps1desc does not build"
  "$OUT/dump_cps1desc" > "$OUT/desc_cpp.txt"
  python3 -I - "$TRX" "$OUT" <<'PY' || fatal "the descriptor of cps1.cc and desc.toml differ"
import json, os, subprocess, sys
root, out = sys.argv[1:]
d = json.loads(subprocess.check_output([sys.executable, "-I", os.path.join(root, "tools", "descrec.py"), "dump", os.path.join(out, "desc.bin")]))
want = []
c = d["core"]
want.append("core %s|%s|%s|%s|%s|%s|%d|%s|%d|%s|%s|%s" % (c["id"], c["name"], c["title"], c["short_title"], c["folder"], c["store"], c["min_contract"], c["service_op"], c["service_period_ms"], c["needs_program"], c["program_ext"], ",".join(d["machine_info"]) if isinstance(d["machine_info"], list) else d["machine_info"]))
v = d["video"]
want.append("video %d|%d|%d|%d|%d|%d|%d|%d|%d|%d|%d|%d" % (v["w"], v["h"], v["scale"], v["x0"], v["y0"], v["fb_base"], v["fb_stride"], v["nbuf"], v["reg_latest"], v["reg_seq"], v["reg_fb_base"], v["reg_fb_stride"]))
f = d["freeze"]
want.append("freeze %d|%d|%d" % (f["reg_status"], f["mask"], f["timeout_ms"]))
for s in d["cset"]:
    line = "setting %s|%d|%d|%s|%s|%s" % (s["key"], len(s["values"]), s["default"], s["when"], s["apply"] or "-", s["group"] or "-")
    rb = s.get("reg_bind")
    if rb:
        line += "|reg %d %d %d" % (rb["reg"], rb["shift"], rb["mask"]) + "".join(" b%d" % b for b in (rb.get("bytes") or []))
    want.append(line + "".join("|" + x for x in s["values"]))
for t in d["task"]:
    want.append("task %s|%s|%d|%s" % (t["label"], t["op"], 1 if t["closes_menu"] else 0, t["group"] or "-"))
for ft in d["ftype"]:
    a = ft["actions"][0] if "actions" in ft else ft["action"][0]
    want.append("filetype %s|%s|%s" % (ft["ext"], a["label"], a["op"]))
for m in d["media"]:
    want.append("media %s|%s|%s|%s|%s" % (m["name"], m["state"], m["exts"], m["mount"], m["mounted_tasks"] or "-"))
p = d["pad"]
want.append("pad %d|%d|%d" % (p["regs"][0], p["regs"][1], len(p["buttons"])))
ROLE = {"face_right": 0x40, "face_bottom": 0x41, "face_left": 0x42, "face_top": 0x43, "l": 0x44, "r": 0x45, "select": 0x46, "start": 0x47, "right": 35, "left": 34, "down": 33, "up": 32, "none": 255}
for n, e in zip(p["buttons"], p["default"]):
    want.append("padbtn %s|%d" % (n, ROLE[e]))
for k in c["caps"]:
    want.append("cap %s" % k)
have = open(os.path.join(out, "desc_cpp.txt")).read().splitlines()
bad = 0
for i in range(max(len(want), len(have))):
    w = want[i] if i < len(want) else "(none)"
    h = have[i] if i < len(have) else "(none)"
    if w != h:
        bad += 1
        print("record : " + w); print("cps1.cc: " + h)
if bad:
    sys.exit(1)
print("S10 check: desc.toml and cps1.cc describe the same core (%d lines)" % len(want))
PY
}

case "$STAGE" in
  syntax) stage_syntax ;;
  bench) stage_bench ;;
  desc) stage_desc ;;
  all) stage_syntax; stage_desc; stage_bench ;;
  *) fatal "stages: syntax desc bench all" ;;
esac
echo "S10 check: $STAGE OK (work dir $OUT)"
