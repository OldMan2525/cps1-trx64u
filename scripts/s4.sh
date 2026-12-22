#!/usr/bin/env bash
# S4-S8 glue: iverilog benches (sim/glue/tb_*.v) and verilator lint (-Wall) of the glue files (rtl/cps_*.v written for S4-S8).
#   bash scripts/s4.sh bench [name ...]   compile + run the benches (default all), one PASS / FAIL line each, exit 1 on any FAIL. names: clk raster pixw audio pad regs
#   bash scripts/s4.sh lint               verilator --lint-only -Wall on each glue file as its own top
#   bash scripts/s4.sh all                lint + bench
# Needs iverilog (apt-get install -y iverilog; on the VM ~/tools/oss-cad-suite/bin/iverilog is preferred) and verilator for lint.
# The upstream files the benches need (jtframe_gated_cen, jtcps1_romcfg, jtcps1_header, jtcps1_mmr's shift chain) come from JT (default ~/jtcores, else /home/claude/up/jtcores) or, once S1 has run,
# from $TRX/cores/cps1/rtl (TRX default ~/TRX64U-MultiCore): the first that exists. Benches never read a ROM or any game file.
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
G=$HERE/sim/glue
R=$HERE/rtl
JT=${JT:-$HOME/jtcores}
[ -d "$JT/modules/jtframe" ] || { [ -d /home/claude/up/jtcores/modules/jtframe ] && JT=/home/claude/up/jtcores; }
[ -d "$JT/modules/jtframe" ] || { echo "FATAL: no jtcores checkout (JT=$JT): scripts/s0.sh fetch"; exit 1; }
IV=iverilog; VVP=vvp
[ -x "$HOME/tools/oss-cad-suite/bin/iverilog" ] && { IV=$HOME/tools/oss-cad-suite/bin/iverilog; VVP=$HOME/tools/oss-cad-suite/bin/vvp; }
command -v "$IV" >/dev/null || { echo "FATAL: iverilog not installed (apt-get install -y iverilog)"; exit 1; }
OUT=${OUT:-${TMPDIR:-/tmp}/cps_glue_sim}
mkdir -p "$OUT"
JF=$JT/modules/jtframe/hdl
CF=$JT/cores/cps1/hdl
GATED="$JF/clocking/jtframe_gated_cen.v $JF/clocking/jtframe_freqinfo.v $JF/jtframe_bcd_cnt.v"

# name: top module, extra sources
src_for() {
  case "$1" in
    clk)    echo "tb_clk $G/tb_clk.v $G/unisim_stub.v $R/cps_clk.v $R/cps_cen.v $GATED -DJTFRAME_MCLK=48000000";;
    raster) echo "tb_raster $G/tb_raster.v $R/cps_raster.v";;
    pixw)   echo "tb_pixw $G/tb_pixw.v $R/cps_pixw.v";;
    audio)  echo "tb_audio $G/tb_audio.v $R/cps_audio.v";;
    pad)    echo "tb_cps_pad $G/tb_cps_pad.v $R/cps_pad.v";;
    regs)   echo "tb_cps_regs $G/tb_cps_regs.v $R/cps_regs.v $R/cps_probe.v $R/cps_hdr.v $R/cps_cfgsync.v $CF/jtcps1_romcfg.v $CF/jtcps1_header.v $HERE/synth/jtcps1_header.v";;
    *) echo "FATAL: unknown bench $1" >&2; return 1;;
  esac
}
ALL="clk raster pixw audio pad regs"

run_bench() {
  local n=$1 spec top files t0 rc=0 log
  spec=$(src_for "$n") || exit 1
  top=${spec%% *}; files=${spec#* }
  # the header bench takes jtcps1_header from synth/ (the hand-written one, not the upstream template: there is none)
  files=${files//$CF\/jtcps1_header.v/}
  log=$OUT/$n.log
  t0=$(date +%s)
  if ! $IV -g2012 -o "$OUT/$n.vvp" -s "$top" $files > "$OUT/$n.compile.log" 2>&1; then
    echo "bench $n: FAIL (compile)"; tail -5 "$OUT/$n.compile.log"; return 1
  fi
  $VVP "$OUT/$n.vvp" > "$log" 2>&1 || rc=$?
  if grep -q "^TB_.* PASS" "$log" && ! grep -q "^FAIL" "$log" && [ "$rc" = 0 ]; then
    echo "bench $n: PASS ($(( $(date +%s) - t0 )) s) $(grep '^TB_' "$log" | tail -1)"
  else
    echo "bench $n: FAIL (rc=$rc, log $log)"; grep -E "^FAIL|^TB_" "$log" | head -8; return 1
  fi
}

stage_bench() {
  local names=${*:-$ALL} n bad=0
  for n in $names; do run_bench "$n" || bad=1; done
  [ "$bad" = 0 ] && echo "s4: all benches PASS" || { echo "s4: FAIL"; exit 1; }
}

stage_lint() {
  command -v verilator >/dev/null || { echo "FATAL: verilator not installed"; exit 1; }
  local f top bad=0 n=0
  for f in "$R"/cps_*.v; do
    top=$(basename "$f" .v)
    case "$top" in cps_mem|cps_cache|cps_core) continue;; esac       # the DDR2 bridge is the other agent's (its own lint); cps_core needs the whole machine: scripts/s9.sh check
    n=$((n+1))
    verilator --lint-only -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-PINCONNECTEMPTY -Wno-PINMISSING -Wno-EOFNEWLINE -Wno-SYNCASYNCNET --timescale 1ns/1ps \
         -DJTFRAME_MCLK=48000000 --top-module "$top" "$f" -v "$G/unisim_lint.v" -y "$JF/clocking" -y "$JF" -y "$CF" -y "$R" > "$OUT/lint_$top.log" 2>&1 || true
    # a failure = any error, or a warning in one of OUR files (the upstream jtframe files are not ours to fix)
    if grep -qE "^%Error|^%Warning[^:]*: $R/" "$OUT/lint_$top.log"; then
      echo "lint $top: FAIL"; grep -E -A3 "^%Error|^%Warning[^:]*: $R/" "$OUT/lint_$top.log" | head -14; bad=1
    fi
  done
  [ "$bad" = 0 ] && echo "s4: lint clean ($n files)" || { echo "s4: lint FAIL"; exit 1; }
}

case "${1:-}" in
  bench) shift; stage_bench "$@";;
  lint)  stage_lint;;
  all)   stage_lint; stage_bench;;
  *) sed -n '2,8p' "$0"; exit 2;;
esac
