#!/usr/bin/env bash
# S1 (vendoring): copy the jtcps1 machine's sources, unchanged, from ~/jtcores into the TRX tree, write NOTICE + SHA256SUMS and the build's file list.
# Runs on the VM (host `multicore`, user `rix`); this repo is cloned there as ~/cps1-plan. Modelled on tools/vendor_neogeo.sh and cores/neogeo/rtl/{NOTICE,SHA256SUMS}
# of MultiCore v0.3.6 (Alex / Jondalar).
#   bash ~/cps1-plan/scripts/s1.sh dry      print what every stage would do (no write anywhere, not even a mkdir); also checks that each source exists
#   bash ~/cps1-plan/scripts/s1.sh vendor   copy the files of synth/files.f (+ the extras below) into $TRX/cores/cps1/rtl/<module>/..., the hand-written generated files into rtl/gen/
#   bash ~/cps1-plan/scripts/s1.sh notice   write rtl/NOTICE (upstream commit, submodule commits, licences, sha256 of every pristine file) and rtl/SHA256SUMS
#   bash ~/cps1-plan/scripts/s1.sh files    write rtl/files.tcl (the Vivado source lists, paths relative to host/ like cores/neogeo/sources.tcl) here and into the TRX tree
#   bash ~/cps1-plan/scripts/s1.sh glue     copy rtl/cps_*.v of this repo into $TRX/cores/cps1/trx/ (the glue; S9 does the final copy, this is for benches/builds in between)
#   bash ~/cps1-plan/scripts/s1.sh check    sha256sum -c of the vendored tree, bash -n of the scripts, files.tcl in step with the generator
#   bash ~/cps1-plan/scripts/s1.sh all      vendor + notice + files + glue + check
# Environment: JT (default ~/jtcores, jotego/jtcores b25314a + submodules), TRX (default ~/trx-cps1-0310), FORCE=1 (accept another jtcores commit: the NOTICE then says so).
# Idempotent: `vendor` removes the vendored directories it owns (never cores/cps1/trx, app, mono) and copies again.
# Never copies a ROM, .rom, MRA or any game data; the .mem/.hex data files are the 68000 microcode tables and the colour LUT of the GPL sources (fx68k microrom.mem / nanorom.mem,
# pal_lut.hex), which Alex vendors the same way in cores/neogeo/rtl/cpu/FX68K.
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
JT=${JT:-$HOME/jtcores}
TRX=${TRX:-$HOME/trx-cps1-0310}
CORE=$TRX/cores/cps1
DST=$CORE/rtl
UP_SHA=b25314ad8e978e13e678ecca1e1ed0467249e105
SUBS="fx68k jt51 jt6295 jteeprom"
SUB_SHA_fx68k=1217ab8 SUB_SHA_jt51=2ca6601 SUB_SHA_jt6295=f55e8e2 SUB_SHA_jteeprom=72a28e3
DRY=0

die() { echo "FATAL: $*"; exit 1; }
say() { echo "s1: $*"; }

# upstream files that are not in synth/files.f but that the machine or our glue needs
EXTRA_SRC="
cores/cps1/hdl/mappers.inc
cores/cps1/hdl/turbo.vh
modules/jtframe/hdl/inc/jtframe_game_ports.inc
modules/jtframe/hdl/inc/jtframe_common_ports.inc
modules/jtframe/hdl/clocking/jtframe_gated_cen.v
"
# licence texts (a source file's own header is kept as is)
LICENSES="
LICENSE
modules/jtframe/LICENSE
modules/fx68k/LICENSE
modules/fx68k/fx68k.txt
modules/jt51/LICENSE
modules/jt6295/LICENSE
modules/jteeprom/LICENSE
"
# directories this script owns under rtl/ (everything below is regenerated)
OWNED="cps1 jtframe fx68k jt51 jt6295 jteeprom gen"
# upstream files built from a patched copy in cores/cps1/fix/scr_tap/ (patches/cps1-trx.patch: the scroll tap of the graphics prefetcher, the 68000 bus tap, the S17 palette and tile preload switches); rtl/ keeps the pristine ones
FIXED="jtcps1_dma.v jtcps1_video.v jtcps1_game.v jtcps1_main.v jtcps1_pal.v jtcps1_scroll.v"
FIX=$CORE/fix/scr_tap

# upstream path -> path below rtl/: cores/cps1/hdl/x -> cps1/hdl/x, modules/jt51/hdl/x -> jt51/hdl/x, LICENSE -> LICENSE
dest_rel() { local p=$1; p=${p#cores/}; p=${p#modules/}; echo "$p"; }

# the list of upstream files of synth/files.f by tag: v sv xsv vhdl data (inc/lint/local are not copied: lint = verilator-only copies, local = generated files, see gen/)
list_files() {
  while read -r tag path _; do
    case "$tag" in
      v|sv|xsv|vhdl|data) echo "$tag $path";;
    esac
  done < "$HERE/synth/files.f"
}
all_sources() {   # every upstream file that is copied, one path per line, sorted unique
  { list_files | while read -r _ p; do echo "$p"; done; for p in $EXTRA_SRC $LICENSES; do echo "$p"; done; } | sort -u
}
gen_files() { echo mem_ports.inc jtcps1_header.v defines; }

copy1() {   # copy1 <upstream path>
  local p=$1 d; d=$DST/$(dest_rel "$p")
  if [ ! -f "$JT/$p" ]; then
    case "$p" in LICENSE) say "WARN: $JT/$p missing (sparse checkout?): the GPL text of jtcores is not vendored";; *) die "missing upstream file: $JT/$p";; esac
    return 0
  fi
  if [ "$DRY" = 1 ]; then echo "  copy $p -> rtl/$(dest_rel "$p")"; return 0; fi
  mkdir -p "$(dirname "$d")"
  cp "$JT/$p" "$d"
  cmp -s "$JT/$p" "$d" || die "copy differs: $p"
}

check_pin() {
  [ -d "$JT/.git" ] || die "$JT is not a git checkout (run scripts/s0.sh fetch)"
  local have; have=$(git -C "$JT" rev-parse HEAD)
  if [ "$have" != "$UP_SHA" ]; then
    [ "${FORCE:-0}" = 1 ] || die "$JT is at ${have:0:7}, the port was written against ${UP_SHA:0:7} (FORCE=1 to vendor it anyway)"
    say "WARN: vendoring jtcores ${have:0:7} instead of ${UP_SHA:0:7}"
  fi
  local m want got var
  for m in $SUBS; do
    var=SUB_SHA_$m; want=${!var}
    got=$(git -C "$JT/modules/$m" rev-parse --short=7 HEAD 2>/dev/null || echo none)
    [ "$got" = "$want" ] || say "WARN: modules/$m is at $got, S0 read $want"
  done
}

stage_vendor() {
  if [ ! -d "$TRX/cores" ]; then [ "$DRY" = 1 ] && say "WARN: $TRX is not a MultiCore tree (no cores/): a real run stops here" || die "$TRX is not a MultiCore tree (no cores/)"; fi
  check_pin
  if [ "$DRY" = 1 ]; then
    echo "  remove (if present): $(for o in $OWNED; do printf 'rtl/%s ' "$o"; done)"
  else
    mkdir -p "$DST"
    for o in $OWNED; do rm -rf "${DST:?}/$o"; done
    rm -f "$DST/LICENSE" "$DST/NOTICE" "$DST/SHA256SUMS" "$DST/files.tcl"
  fi
  local n=0 p
  # cores/cps1/hdl/*.v and the .inc/.vh/.hex of that directory are listed by files.f (v / data) or EXTRA_SRC
  for p in $(all_sources); do copy1 "$p"; n=$((n+1)); done
  # the hand-written equivalents of what jtframe generates (synth/, checked by scripts/lint.sh)
  local g
  for g in $(gen_files); do
    [ -f "$HERE/synth/$g" ] || die "missing $HERE/synth/$g"
    if [ "$DRY" = 1 ]; then echo "  copy synth/$g -> rtl/gen/$g"; else mkdir -p "$DST/gen"; cp "$HERE/synth/$g" "$DST/gen/$g"; fi
    n=$((n+1))
  done
  stage_fix
  say "vendor: $n files $( [ $DRY = 1 ] && echo '(dry run, nothing written)' || echo "into $DST" )"
}

stage_fix() {   # part of vendor
  local f
  if [ "$DRY" = 1 ]; then echo "  copy rtl/cps1/hdl/{$(echo $FIXED | tr ' ' ',')} -> fix/scr_tap/, apply patches/cps1-trx.patch"; return 0; fi
  rm -rf "${FIX:?}"; mkdir -p "$FIX"
  for f in $FIXED; do cp "$DST/cps1/hdl/$f" "$FIX/$f"; done
  patch -s --no-backup-if-mismatch -d "$FIX" -p1 < "$HERE/patches/cps1-trx.patch" || die "patches/cps1-trx.patch does not apply to the vendored files"
  cp "$HERE/patches/cps1-trx.patch" "$FIX/scr_tap.diff"
  say "vendor: patched copies of $FIXED in $FIX (+ scr_tap.diff)"
}

sha_list() {   # "<hash>  ./<path>" of every vendored file below rtl/, NOTICE/SHA256SUMS/files.tcl excluded, sorted
  ( cd "$DST" && find . -type f ! -name NOTICE ! -name SHA256SUMS ! -name files.tcl | LC_ALL=C sort | xargs sha256sum )
}

stage_notice() {
  check_pin
  local up; up=$(git -C "$JT" rev-parse HEAD)
  local subs=""; local m
  for m in $SUBS; do subs="$subs  modules/$m: $(git -C "$JT/modules/$m" rev-parse HEAD 2>/dev/null || echo unknown)
"; done
  if [ "$DRY" = 1 ]; then echo "  write rtl/NOTICE (upstream ${up:0:7}) and rtl/SHA256SUMS"; return 0; fi
  [ -d "$DST/cps1" ] || die "run the vendor stage first"
  sha_list > "$DST/SHA256SUMS"
  {
    cat <<EOF
Capcom CP System (CPS-1) core for TRX64U-MultiCore: the jtcps1 machine of Jose Tejada (jotego), GPL-3.0-or-later, with FX68K, jt51, jt6295, jt9346 (jteeprom) and T80.
Rights holders who see a problem with any part listed here: please contact us, and we remove the part concerned.

What is here. These files are the parts of https://github.com/jotego/jtcores that the machine uses (the list is synth/files.f of OldMan2525/cps1-trx64u(-dev), resolved
from cores/cps1/cfg/files.yaml, common.yaml and the yamls they get), copied unchanged by scripts/s1.sh; SHA256SUMS lists them, the table below is the same list.
  upstream      jotego/jtcores commit $up
$subs
  cps1/hdl      the CPS-1 machine (jtcps1_*.v, mappers.inc, turbo.vh, pal_lut.hex): SPDX GPL-3.0-or-later, Jose Tejada Gomez, Andrea Bogazzi.
  jtframe/hdl   the helper modules the machine instantiates (Z80/68000 wrappers, 68k DTACK generator, gated clock enable, RAM wrappers, 4701 dial, ...): SPDX GPL-3.0-or-later,
                Jose Tejada Gomez. jtframe/hdl/cpu/t80: the T80 Z80 core of Daniel Wallner (2001-2002, MikeJ, Sorgelig 2018): BSD-style redistribution conditions in the
                headers, kept ("reproduce in synthesized form" included: this notice and the headers travel with the bitstream's sources).
  fx68k/hdl     the 68000 core of Jorge Cwik as maintained by jotego (jtfpga/fx68k): GNU GPL version 3 or later (fx68k.txt, LICENSE); microrom.mem and nanorom.mem are the
                68000 core's own microcode tables, copied as Alex's cores/neogeo/rtl/cpu/FX68K does.
  jt51/hdl      the YM2151 core of Jose Tejada: GPL v3 or later (LICENSE).
  jt6295/hdl    the OKI MSM6295 core of Jose Tejada: GPL v3 or later (LICENSE).
  jteeprom/hdl  the 93C46 EEPROM model (jt9346*.v) of Jose Tejada: GPL v3 or later (LICENSE).
  LICENSE       the licence text of the jtcores repository (GNU GPL version 3).
  gen/          NOT upstream: hand-written equivalents of the files jotego's Go tool jtframe generates (mem_ports.inc, jtcps1_header.v) and the preprocessor defines of this
                build (defines), from synth/ of OldMan2525/cps1-trx64u(-dev), GPL-3.0-or-later like the machine. They are listed in SHA256SUMS too (as of the vendoring).

What is not here: the rest of jtcores (other cores, the jtframe tool, the MiSTer / MiST / SiDi / Pocket targets and their SDRAM controllers, the verilator copies of
T80 and fx68k, simulation benches), CPS-2 / CPS-1.5 / QSound, every ROM, MRA, ROM image (.rom) and game file. No game data is here or ever goes into this repository, a bench, a package or a .cfw: the games
are the user's own and arrive from the user's SD card.

What is built from them is these files plus cores/cps1/trx (our glue: clocks, DDR2 memory bridge, frame writer, audio, pads, registers, header replay) and cores/cps1/layer2_cps1.v.
rtl/ itself is never edited: scripts/s1.sh check keeps it on SHA256SUMS; a change the sources need goes into cores/cps1/fix/<name> (a copy with the change marked "TRX" and a .diff).

What the licence means here. GPL v3 or later covers the gateware of this core and everything linked into its bitstream (T80's BSD notice stays with it). A .cfw of this core that is given
to a third party has to come with its corresponding source: this directory (the upstream copy), cores/cps1/trx and layer2_cps1.v (our glue), cores/cps1/mono (the build recipe) and
scripts/s1.sh. The host and the other cores are separate works and are not covered.

sha256 of every file below rtl/ (pristine upstream bytes; the gen/ lines are ours), one per line, "hash  ./path":
EOF
    cat "$DST/SHA256SUMS"
  } > "$DST/NOTICE"
  say "notice: rtl/NOTICE and rtl/SHA256SUMS written ($(wc -l < "$DST/SHA256SUMS") files)"
}

# ---------------------------------------------------------------------------------------------------- files.tcl
# paths relative to host/ (Vivado's working directory in the core recipes): ../cores/cps1/...
gen_files_tcl() {
  local tag path
  echo "# S1: the CPS-1 core's source lists for Vivado, read by mono/build_mono.tcl and mono/synth_ooc.tcl (the structure of cores/neogeo/sources.tcl). GENERATED by scripts/s1.sh files"
  echo "# from synth/files.f: do not edit. The paths are relative to host/ (Vivado's working directory). Sets: cps_v (Verilog), cps_sv (SystemVerilog), cps_vhdl (VHDL, library work),"
  echo "# cps_mem (data files read with \$readmemh / \$readmemb: copy them into the working directory), cps_inc (include directories), cps_defs (preprocessor defines),"
  echo "# cps_trx (our glue). The machine's top is jtcps1_game; the core top is cps_core (S9: layer2_cps1.v instantiates it)."
  echo "set cps ../cores/cps1"
  echo "set cr  \$cps/rtl"
  echo "set cps_inc [list \$cr/cps1/hdl \$cr/jtframe/hdl/inc \$cr/gen]"
  local v="" sv="" vh="" dm=""
  while read -r tag path; do
    local r; r=\$cr/$(dest_rel "$path")
    case " $FIXED " in *" ${path##*/} "*) r=\$cps/fix/scr_tap/${path##*/};; esac
    case "$tag" in
      v)       v="$v  $r"$'\n';;
      sv|xsv)  sv="$sv  $r"$'\n';;
      vhdl)    vh="$vh  $r"$'\n';;
      data)    dm="$dm  $r"$'\n';;
    esac
  done < <(list_files)
  # the clock-enable generator of jtframe is not in files.f (the game does not instantiate it; our cps_cen does), plus the generated-equivalent header
  v="$v  \$cr/jtframe/hdl/clocking/jtframe_gated_cen.v"$'\n'"  \$cr/gen/jtcps1_header.v"$'\n'
  echo "set cps_v [list \\"
  printf '%s' "$v" | sed 's/$/ \\/'
  echo "]"
  echo "set cps_sv [list \\"
  printf '%s' "$sv" | sed 's/$/ \\/'
  echo "]"
  echo "set cps_vhdl [list \\"
  printf '%s' "$vh" | sed 's/$/ \\/'
  echo "]"
  echo "set cps_mem [list \\"
  printf '%s' "$dm" | sed 's/$/ \\/'
  echo "]"
  echo "# our glue: every cores/cps1/trx/*.v (copied from rtl/cps_*.v of cps1-trx64u(-dev) by scripts/s1.sh glue or at S9)"
  echo "set cps_trx [lsort [glob \$cps/trx/*.v]]"
  echo "# the defines of the build (gen/defines: // comments stripped; NAME or NAME=VALUE; JTFRAME_MCLK in Hz)"
  echo "set cps_defs [list \\"
  local line
  while read -r line; do
    line=${line%%//*}; line=${line//[[:space:]]/}
    [ -n "$line" ] && echo "  $line \\"
  done < "$HERE/synth/defines"
  echo "]"
}

stage_files() {
  if [ "$DRY" = 1 ]; then echo "  write rtl/files.tcl ($(gen_files_tcl | wc -l) lines) here and into $DST/files.tcl"; return 0; fi
  mkdir -p "$HERE/rtl"
  gen_files_tcl > "$HERE/rtl/files.tcl"
  if [ -d "$DST" ]; then cp "$HERE/rtl/files.tcl" "$DST/files.tcl"; say "files: rtl/files.tcl written, copied to $DST/files.tcl"
  else say "files: rtl/files.tcl written (no $DST yet: run vendor)"; fi
}

stage_glue() {
  local f n=0
  for f in "$HERE"/rtl/cps_*.v; do
    [ -f "$f" ] || continue
    if [ "$DRY" = 1 ]; then echo "  copy rtl/$(basename "$f") -> cores/cps1/trx/"; else mkdir -p "$CORE/trx"; cp "$f" "$CORE/trx/"; fi
    n=$((n+1))
  done
  say "glue: $n files $( [ $DRY = 1 ] && echo '(dry run)' || echo "into $CORE/trx" )"
}

stage_check() {
  local bad=0
  if [ -d "$DST/cps1" ]; then
    ( cd "$DST" && grep -v ' \./gen/' SHA256SUMS | sha256sum -c --quiet - ) && say "check: vendored upstream files match SHA256SUMS" || { say "FATAL: vendored tree differs from SHA256SUMS"; bad=1; }
    [ -f "$DST/NOTICE" ] || { say "FATAL: no rtl/NOTICE"; bad=1; }
    local p
    for p in $(all_sources); do [ -f "$DST/$(dest_rel "$p")" ] || { [ "$p" = LICENSE ] || { say "FATAL: not vendored: $p"; bad=1; }; }; done
    cmp -s <(sed -n '/^# our glue/,$p' "$DST/files.tcl" 2>/dev/null) <(gen_files_tcl | sed -n '/^# our glue/,$p') || say "WARN: $DST/files.tcl differs from the generator (run the files stage)"
  else
    say "check: no vendored tree at $DST yet (vendor stage not run): only the scripts are checked"
  fi
  if [ -d "$DST/cps1" ]; then
    local f t; t=$(mktemp -d)
    for f in $FIXED; do cp "$DST/cps1/hdl/$f" "$t/$f"; done
    patch -s --no-backup-if-mismatch -d "$t" -p1 < "$HERE/patches/cps1-trx.patch" || die "patches/cps1-trx.patch does not apply"
    local fbad=0
    for f in $FIXED; do cmp -s "$t/$f" "$FIX/$f" || { say "FATAL: fix/scr_tap/$f is not the vendored file + patches/cps1-trx.patch (run the vendor stage)"; fbad=1; }; done
    rm -rf "$t"
    [ "$fbad" = 0 ] && say "check: fix/scr_tap = vendored files + patches/cps1-trx.patch" || bad=1
  fi
  bash -n "$HERE/scripts/s1.sh" && say "check: bash -n s1.sh ok"
  cmp -s "$HERE/rtl/files.tcl" <(gen_files_tcl) && say "check: rtl/files.tcl is in step with synth/files.f" || { say "FATAL: rtl/files.tcl is stale (run: scripts/s1.sh files)"; bad=1; }
  [ "$bad" = 0 ] || exit 1
  say "check: OK"
}

run() {
  case "${1:-}" in
    dry)    DRY=1; stage_vendor; stage_notice; stage_files; stage_glue;;
    vendor) stage_vendor;;
    notice) stage_notice;;
    files)  stage_files;;
    glue)   stage_glue;;
    check)  stage_check;;
    all)    stage_vendor; stage_notice; stage_files; stage_glue; stage_check;;
    *) sed -n '2,18p' "$0"; exit 2;;
  esac
}
run "${1:-}"
