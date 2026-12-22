#!/usr/bin/env bash
# S3: DDR2 memory bridge (rtl/cps_mem.v + rtl/cps_cache.v): lint, bench matrix, resource estimate.
#   bash scripts/s3.sh lint      verilator --lint-only -Wall of the two files (clean = no output but "S3 lint: OK")
#   bash scripts/s3.sh bench     the run matrix of docs/S3-mem.md (verilator --binary --timing; ~20 s per configuration), table to s3_out/bench.txt
#                                (L: stored data crossing clocks arrives up to 2 clocks behind its pointer; M: the same with the old crossing must fail)
#   bash scripts/s3.sh quick     one configuration (default DDR2 latency, 2 frames) as a smoke test
#   bash scripts/s3.sh res       yosys synth_xilinx estimate of cps_mem (flattened per module, ~1 min)
#   bash scripts/s3.sh ooc       (on the VM) Vivado OOC synthesis in docker of cps_mem and of each glue module (synth/ooc_mem.tcl):
#                                "S3 ooc <top>: LUT n LUTRAM n FF n RAMB36 n RAMB18 n", depth-2 hierarchy "S3h", RAM inference "S3 ram:"
#   bash scripts/s3.sh all
# Needs: verilator >= 5.0 (OSS CAD Suite under ~/tools/oss-cad-suite is used if present), yosys for `res`, and the TRX tree for the DDR2 model
# cores/neogeo/sim/neo_ddr2.v (TRX=~/TRX64U-MultiCore). iverilog also compiles the bench (IVL=1 bash scripts/s3.sh quick) but is ~50x slower.
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
TRX=${TRX:-$HOME/TRX64U-MultiCore}
OUT=$HERE/s3_out
CAD=$HOME/tools/oss-cad-suite
[ -d "$CAD/bin" ] && export PATH="$CAD/bin:$PATH"
DDR=$TRX/cores/neogeo/sim/neo_ddr2.v
RTL="$HERE/rtl/cps_mem.v $HERE/rtl/cps_cache.v"
TB=$HERE/sim/mem/tb_cps_mem.v
mkdir -p "$OUT"

lint() {
  command -v verilator >/dev/null || { echo "FATAL: verilator not installed"; exit 1; }
  verilator --lint-only -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM $RTL
  echo "S3 lint: OK"
}

# build <name> [verilator -G options]
build() {
  local n=$1; shift
  [ -f "$DDR" ] || { echo "FATAL: $DDR missing (set TRX=<MultiCore tree>)"; exit 1; }
  rm -rf "$OUT/v_$n"
  verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH --top-module tb_cps_mem -Mdir "$OUT/v_$n" -o simv \
    --x-assign fast --x-initial 0 "$@" $TB $RTL $DDR >"$OUT/build_$n.log" 2>&1 || { tail -20 "$OUT/build_$n.log"; echo "FATAL: build $n"; exit 1; }
}

# row <name> <label> [simv plusargs]
row() {
  local n=$1 label=$2; shift 2
  local out; out=$("$OUT/v_$n/simv" "$@" | grep RESULT)
  echo "== $label"; echo "$out" | grep -E "RESULT (scr|obj|dma|cpu|cache [0-3]|check|PASS|FAIL)" | sed 's/^RESULT //'
}

quick() {
  build base
  row base "base, DDR2 22+30 ui clocks" +FRAMES=2
}

bench() {
  rm -rf "$OUT"/v_*      # a failed build must not leave an older simulator to run
  { build base & build f1 -GFILL=1 & build f4 -GFILL=4 & build s8 -GSB_SCR=8 & build s6 -GSB_SCR=6 & build m2 -GMULT=2 & build np4 -GNP_V=4 & build old -GCDC=0 & build col +define+CPS_RAM_COLLIDE & wait; }
  # label tag: [PASS] = must show 0 scr / obj late reads and 0 data / VRAM errors; [FAIL] = negative control, must show late reads (and still 0 errors); [INFO] = reported only
  {
    row base "A [PASS] ideal memory (FAST)"                       +FAST +FRAMES=4
    row base "B [NEAR] DDR2 model 22..52 ui clocks (default)"     +FRAMES=4
    row np4  "B2 [NEAR] default with 4 pending lines in vram / main (NP_V=4)" +FRAMES=4
    row f1   "C [PASS] FILL=1 (no prefetch)"                      +FRAMES=4
    row f4   "C2 [FAIL] FILL=4 (64 byte groups)"                  +FRAMES=4
    row s8   "D [FAIL] scr cache 8 KB instead of 16 KB (FILL=2)"  +FRAMES=4
    row s6   "D2 [FAIL] scr cache 4 KB (negative control)"        +FRAMES=4
    row m2   "E [PASS] 96 MHz bridge + engines"                   +FRAMES=4
    row base "F [INFO] tile pool x4 (less reuse)"                 +FRAMES=4 +POOL=4
    row f1   "G [INFO] FILL=1, pool x4"                           +FRAMES=4 +POOL=4
    row f4   "G2 [FAIL] FILL=4, pool x4"                          +FRAMES=4 +POOL=4
    row m2   "H [PASS] 96 MHz, pool x4"                           +FRAMES=4 +POOL=4
    row base "I [FAIL] slow DDR2 60..100 ui clocks (bench must fail)" +FRAMES=4 +LATMIN=60 +LATRND=40
    row m2   "J [NEAR] 96 MHz, slow DDR2"                         +FRAMES=4 +LATMIN=60 +LATRND=40
    row base "K [FAIL] 640 sprites (heavy sprite lines)"          +FRAMES=4 +OBJN=640
    row base "L [CLEAN] stored data 0..2 clocks behind its pointer" +FRAMES=4 +CDCJ=1
    row old  "M [BROKEN] the same on the old crossing (CDC_EXTRA=0)" +FRAMES=4 +CDCJ=1
    row col  "N [CLEAN] a data RAM read of the set being written returns garbage (S16)" +FRAMES=4
  } | tee "$OUT/bench.txt"
  verdict
}

# verdict: checks every row against its [PASS] / [FAIL] tag
verdict() {
  python3 - "$OUT/bench.txt" <<'PY'
import re, sys
bad = 0
for sec in open(sys.argv[1]).read().split('== ')[1:]:
    lab = sec.split('\n')[0]
    tag = re.search(r'\[(PASS|NEAR|FAIL|INFO|CLEAN|BROKEN)\]', lab).group(1)
    late = sum(int(x) for x in re.findall(r'^(?:scr|obj)\s+reads/frame \d+\s+late/frame (\d+)', sec, re.M))
    errs = [int(x) for x in re.findall(r'data errors (\d+)\s+DDR2 VRAM image mismatches (\d+)', sec)[0]] if 'data errors' in sec else [1, 1]
    # NEAR: no error and at most 8 late scroll reads a frame of 45,600: the third synchroniser stage (CDC_EXTRA, S14) costs 3-4 here (no prefetcher in this bench)
    # CLEAN: no data / VRAM error (late reads reported only); BROKEN: a negative control that must show errors
    ok = (errs != [0, 0]) if tag == 'BROKEN' else (errs == [0, 0]) and (late == 0 if tag == 'PASS' else late <= 8 if tag == 'NEAR' else late > 0 if tag == 'FAIL' else True)
    bad += not ok
    print("S3 bench %-5s %-6s late %5d errors %d/%d  %s" % ('ok' if ok else 'WRONG', tag, late, errs[0], errs[1], lab[:50]))
print("S3 bench verdict: %s" % ("ALL AS EXPECTED" if not bad else "%d ROW(S) WRONG" % bad))
sys.exit(1 if bad else 0)
PY
}

res() {
  command -v yosys >/dev/null || { echo "FATAL: yosys not installed"; exit 1; }
  (cd "$HERE/rtl" && yosys -q -p "read_verilog -sv cps_mem.v cps_cache.v; hierarchy -top cps_mem; synth_xilinx -family xc7 -top cps_mem; tee -o $OUT/ys_hier.txt stat") >/dev/null 2>&1
  python3 - "$OUT/ys_hier.txt" <<'PY'
import re, sys
t = open(sys.argv[1]).read()
for sec in t.split('=== ')[1:]:
    name = sec.split(' ===')[0]
    g = lambda pat: sum(int(m.group(1)) for m in re.finditer(pat, sec))
    lut = g(r'LUT[1-6]\s+(\d+)')
    lr = sum(int(m.group(2)) * {'RAM32M': 4, 'RAM64M': 4, 'RAM256X1S': 4, 'RAM128X1S': 2}.get(m.group(1), 1) for m in re.finditer(r'(RAM32M|RAM64M|RAM256X1S|RAM128X1S)\s+(\d+)', sec))
    print("S3 res: %-40s LUT %5d  LUTRAM-LUT %4d  FF %5d  RAMB18 %3d  RAMB36 %3d" % (name.split('\\')[-1][:40] if name[0] != 'c' else name, lut, lr, g(r'FD[RS]E?\s+(\d+)'), g(r'RAMB18E1\s+(\d+)'), g(r'RAMB36E1\s+(\d+)')))
PY
}

ooc() {
  command -v docker >/dev/null || { echo "FATAL: docker not found"; exit 1; }
  local img=${DOCKER_IMG:-vivado-env:2024.1}
  docker image inspect "$img" >/dev/null 2>&1 || { echo "FATAL: docker image $img not found"; exit 1; }
  docker ps --format '{{.Image}}' | grep -q vivado && { echo "FATAL: a Vivado run is already going (one at a time)"; exit 1; }
  local jt=${JT:-$HOME/jtcores}
  mkdir -p "$OUT/ooc"
  echo "S3 ooc: Vivado OOC of cps_mem + glue (log $OUT/ooc/synth.log)"
  # ~ is /h in the container
  docker run --init --rm -u "$(id -u):$(id -g)" -e HOME=/tmp \
    -e HERE_RTL="/h/${HERE#$HOME/}/rtl" -e JT="/h/${jt#$HOME/}" -e OUT="/h/${OUT#$HOME/}/ooc" ${TOPS:+-e TOPS="$TOPS"} \
    -v ~:/h -w /h "$img" \
    vivado -mode batch -nojournal -nolog -source "/h/${HERE#$HOME/}/synth/ooc_mem.tcl" > "$OUT/ooc/synth.log" 2>&1 || {
      grep -E "ERROR|CRITICAL" "$OUT/ooc/synth.log" | head -20; echo "FATAL: vivado failed, see $OUT/ooc/synth.log"; exit 1; }
  grep -E "^S3" "$OUT/ooc/synth.log"
}

case "${1:-all}" in
  lint) lint;; quick) quick;; bench) bench;; res) res;; ooc) ooc;;
  all) lint; bench; res;;
  *) echo "usage: $0 lint|quick|bench|res|ooc|all"; exit 1;;
esac
