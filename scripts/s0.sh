#!/usr/bin/env bash
# S0 (feasibility): fetch jotego/jtcores at the pinned commit and run an out-of-context synthesis of the jtcps1 machine.
# Runs on the VM (host `multicore`, user `rix`); this repo is cloned there as ~/cps1-plan.
#   bash ~/cps1-plan/scripts/s0.sh fetch    shallow jtcores b25314a into ~/jtcores (+ submodules fx68k jt51 jt6295, + jteeprom), SSH URLs
#   bash ~/cps1-plan/scripts/s0.sh lint     verilator elaboration of the same file list (needs verilator; optional)
#   bash ~/cps1-plan/scripts/s0.sh synth    OOC synth in docker (vivado-env:2024.1) -> prints "S0 synth: LUT n FF n RAMB36 n RAMB18 n DSP n"
#   bash ~/cps1-plan/scripts/s0.sh all      fetch + synth
# Idempotent: every stage skips what is done. Paste back only: the "S0 synth:" line and the "S0 hier" block.
# Never puts a ROM, .rom, .zip or MRA-with-ROM-data into any repo; this script writes only under ~/jtcores and ~/cps1-plan/s0_out.
set -euo pipefail

PLAN=${PLAN:-$(cd "$(dirname "$0")/.." && pwd)}
JT=${JT:-$HOME/jtcores}
OUT=$PLAN/s0_out
UP_URL=${UP_URL:-git@github.com:jotego/jtcores.git}
UP_SHA=b25314ad8e978e13e678ecca1e1ed0467249e105      # 2026-12-18
EEPROM_URL=${EEPROM_URL:-git@github.com:jotego/jteeprom.git}
EEPROM_SHA=72a28e36e3b4ea737e861eef662287f769fd1dc9
MODS="fx68k jt51 jt6295"                             # submodules the CPS1 machine needs (jteeprom is NOT a submodule)
DOCKER_IMG=vivado-env:2024.1

die() { echo "FATAL: $*"; exit 1; }

# the submodule URLs in .gitmodules are https://github.com/... (and a few git@): the VM uses SSH for everything
gitssh() {   # SSH for the submodules too, unless the upstream URL is https (UP_URL=https://... for a machine without a GitHub key)
  case "$UP_URL" in https://*) git "$@";; *) git -c url."git@github.com:".insteadOf="https://github.com/" -c url."git@github.com:".insteadOf="https://www.github.com/" "$@";; esac; }

stage_fetch() {
  if [ ! -d "$JT/.git" ]; then
    echo "fetch: cloning $UP_URL at ${UP_SHA:0:7} (sparse: cores/cps1 modules/jtframe)"
    mkdir -p "$JT"
    git -C "$JT" init -q
    git -C "$JT" remote add origin "$UP_URL"
    git -C "$JT" sparse-checkout init --cone
    git -C "$JT" sparse-checkout set cores/cps1 modules/jtframe
    gitssh -C "$JT" fetch -q --depth 1 --filter=blob:none origin "$UP_SHA" || die "git fetch of ${UP_SHA:0:7} failed (ssh key to github?)"
    git -C "$JT" checkout -q FETCH_HEAD
  fi
  [ "$(git -C "$JT" rev-parse HEAD)" = "$UP_SHA" ] || die "$JT is at $(git -C "$JT" rev-parse --short HEAD), not ${UP_SHA:0:7}"
  for m in $MODS; do
    if [ -f "$JT/modules/$m/hdl/$( [ $m = fx68k ] && echo fx68k.sv || echo $m.v)" ]; then echo "fetch: modules/$m present"; continue; fi
    echo "fetch: submodule $m"
    gitssh -C "$JT" submodule update --init --depth 1 "modules/$m" || die "submodule $m failed"
  done
  if [ -f "$JT/modules/jteeprom/hdl/jt9346.v" ]; then echo "fetch: modules/jteeprom present"
  else
    echo "fetch: jteeprom"
    gitssh clone -q --depth 1 "$EEPROM_URL" "$JT/modules/jteeprom" || die "jteeprom clone failed"
    if [ "$(git -C "$JT/modules/jteeprom" rev-parse HEAD)" != "$EEPROM_SHA" ]; then       # upstream moved on: take the pinned commit
      gitssh -C "$JT/modules/jteeprom" fetch -q --depth 1 origin "$EEPROM_SHA" && git -C "$JT/modules/jteeprom" checkout -q FETCH_HEAD || die "jteeprom ${EEPROM_SHA:0:7} fetch failed"
    fi
    got=$(git -C "$JT/modules/jteeprom" rev-parse HEAD)
    [ "$got" = "$EEPROM_SHA" ] || echo "WARN: jteeprom is at ${got:0:7}, S0 was written against ${EEPROM_SHA:0:7} (upstream moved; check synth/files.f still matches)"
  fi
  for f in cores/cps1/hdl/jtcps1_game.v modules/fx68k/hdl/microrom.mem modules/jt51/hdl/jt51.v modules/jt6295/hdl/jt6295.v modules/jtframe/hdl/cpu/t80/T80.vhd; do
    [ -f "$JT/$f" ] || die "missing $f"
  done
  echo "fetch: OK ($(git -C "$JT" rev-parse --short HEAD))"
}

stage_lint() {
  command -v verilator >/dev/null || die "verilator not installed (sudo apt-get install -y verilator)"
  JT=$JT bash "$PLAN/scripts/lint.sh"
}

stage_synth() {
  [ -d "$JT/cores/cps1" ] || die "no $JT: run fetch first"
  command -v docker >/dev/null || die "docker not found"
  docker image inspect "$DOCKER_IMG" >/dev/null 2>&1 || die "docker image $DOCKER_IMG not found"
  mkdir -p "$OUT"
  echo "synth: OOC jtcps1_game xc7a50tfgg484-1 (log $OUT/synth.log)"
  # the container sees ~ as /h; JT and OUT as paths inside it
  docker run --init --rm -u "$(id -u):$(id -g)" -e HOME=/tmp \
    -e JT=/h/jtcores -e OUT=/h/cps1-plan/s0_out/ooc ${NOFREQ:+-e NOFREQ=1} ${RTL:+-e RTL=1} \
    -v ~:/h -w /h "$DOCKER_IMG" \
    vivado -mode batch -nojournal -nolog -source /h/cps1-plan/synth/ooc.tcl > "$OUT/synth.log" 2>&1 || {
      grep -E "ERROR|CRITICAL" "$OUT/synth.log" | head -20; die "vivado failed, see $OUT/synth.log"; }
  grep -E "^S0" "$OUT/synth.log" | head -40
  grep -c "CRITICAL WARNING" "$OUT/synth.log" | sed 's/^/synth: critical warnings: /'
}

[ $# -ge 1 ] || { sed -n 2,9p "$0"; exit 1; }
for st in "$@"; do
  case "$st" in
    fetch) stage_fetch;;
    lint)  stage_lint;;
    synth) stage_synth;;
    all)   stage_fetch; stage_synth;;
    *) die "unknown stage $st";;
  esac
done
