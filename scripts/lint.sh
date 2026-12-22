#!/usr/bin/env bash
# Verilator lint/elaboration of the jtcps1 machine with exactly the OOC file list (synth/files.f),
# synth/defines and synth/mem_ports.inc, top jtcps1_game. Needs ~/jtcores (scripts/s0.sh fetch) or JT=<dir>.
#   JT=/home/claude/up/jtcores scripts/lint.sh
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
JT=${JT:-$HOME/jtcores}
[ -d "$JT/cores/cps1" ] || { echo "FATAL: $JT/cores/cps1 missing (run scripts/s0.sh fetch)"; exit 1; }
command -v verilator >/dev/null || { echo "FATAL: verilator not installed (apt-get install -y verilator)"; exit 1; }
args=(); incs=(-I"$HERE/synth")
while read -r tag path; do
  case "$tag" in
    ''|\#*) ;;
    inc)   incs+=(-I"$JT/$path");;
    v|sv)  args+=("$JT/$path");;
    lint)  args+=("$JT/$path");;
    local) args+=("$HERE/synth/$path");;
    vhdl|data) ;;
  esac
done < "$HERE/synth/files.f"
defs=()
while read -r line; do
  line=${line%%//*}; line=${line//[[:space:]]/}
  [ -n "$line" ] && defs+=(-D"$line")
done < "$HERE/synth/defines"
# lint-only extras: VERILATOR selects the Verilog T80 and the verilator fx68k; SIMULATION is NOT defined
cd "$HERE/synth"        # $readmemh/b data files are looked up here
cp -f "$JT"/modules/fx68k/hdl/*.mem "$JT"/cores/cps1/hdl/pal_lut.hex . 2>/dev/null || true
set +e
verilator --lint-only -Wno-fatal -Wno-lint -Wno-style -Wno-UNOPTFLAT -Wno-MULTIDRIVEN \
  --top-module jtcps1_game --timescale 1ns/1ps \
  -DJTFRAME_VZ80 "${defs[@]}" "${incs[@]}" "${args[@]}" 2>&1 | tee "$HERE/synth/lint.log" | tail -${TAIL:-30}
rc=${PIPESTATUS[0]}
rm -f "$HERE"/synth/*.mem "$HERE"/synth/pal_lut.hex
echo "lint exit=$rc (log: synth/lint.log)"
grep -c '%Error' "$HERE/synth/lint.log" | sed 's/^/errors: /' || true
