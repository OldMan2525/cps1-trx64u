#!/usr/bin/env bash
# S9: install the CPS-1 core into the TRX tree (MultiCore v0.3.10): branch, vendored machine, our glue, layer 2, the flat host copy, descriptor, timing; checks; commit. Runs on the VM (host `multicore`, user `rix`);
# this repo is cloned there as ~/cps1-plan. Modelled on the atarist work repo's s18.sh / s10.sh. Nothing here needs Vivado.
#   bash ~/cps1-plan/scripts/s9.sh branch    in $TRX: branch cps1-0.3.10 from the tag v0.3.10 (fetched when missing); refuses a dirty tree
#   bash ~/cps1-plan/scripts/s9.sh vendor    scripts/s1.sh all: the jtcps1 sources + NOTICE + SHA256SUMS + rtl/files.tcl + the glue into cores/cps1/{rtl,trx}
#   bash ~/cps1-plan/scripts/s9.sh install   rtl/cps_*.v -> cores/cps1/trx, cps_timing.tcl + cps_mem_timing.tcl -> cores/cps1, tools/gen_layer2.py -> cores/cps1/layer2_cps1.v,
#                                            tools/gen_mono.py -> cores/cps1/mono (host copy of the SNES's, build_mono.tcl, build.sh, core.toml)
#   bash ~/cps1-plan/scripts/s9.sh check     ports of layer2_cps1 (identical to layer2_neogeo, every output driven once, host top.v connects all), check_layer2_pins.py, core_toml.py --check,
#                                            file lists exist, boot ROM blob, pins, no game data, Verilator lint of layer2_cps1 with the whole machine from the vendored tree
#   bash ~/cps1-plan/scripts/s9.sh commit    git add cores/cps1 + one commit on cps1-0.3.10 (build_core.sh builds only committed state)
#   bash ~/cps1-plan/scripts/s9.sh all       branch vendor install check commit, then names the next step
# Environment: TRX (default ~/trx-cps1), JT (default ~/jtcores, jotego/jtcores b25314a), TAG (v0.3.10), BR (cps1-0.3.10), ORDER (core order, default 92), UP (where the tag is fetched from if it is missing),
# KEEP=1 (check: keep the lint directory). Idempotent: every stage can be run again; `install` rewrites what it owns (trx/cps_*.v, layer2_cps1.v, the two timing files, mono/), never rtl/ (S1) or app/ (S10).
set -euo pipefail
PLAN=${PLAN:-$(cd "$(dirname "$0")/.." && pwd)}
TRX=${TRX:-$HOME/trx-cps1-0310}
JT=${JT:-$HOME/jtcores}
TAG=${TAG:-v0.3.10}
BR=${BR:-cps1-0.3.10}
ORDER=${ORDER:-92}
UP=${UP:-git@github.com:Jondalar/TRX64U-MultiCore.git}
D=$TRX/cores/cps1
TPLTAG=v0.3.7      # the last tag with cores/snes and cores/neogeo: the host copy, the overlay stub and the layer 2 template come from it
TPL=${TPL:-$PLAN/s0310_out/tpl}
BOOT_BLOB=886c4cff075681ba3df1a55db1cf78de51772815
fatal() { echo "FATAL: $*"; exit 1; }
say() { echo "s9: $*"; }

need_tree() { [ -d "$TRX/.git" ] && [ -f "$TRX/release/external_cores.txt" ] && [ -f "$TRX/host/bootrom_core_pkg.vhd" ] || fatal "$TRX is not a MultiCore v0.3.10 tree (no .git, release/external_cores.txt or host/bootrom_core_pkg.vhd)"; }
tag() { git -C "$TRX" rev-parse -q --verify "refs/tags/$1^{commit}" >/dev/null || git -C "$TRX" fetch -q "$UP" "refs/tags/$1:refs/tags/$1" || fatal "fetch of the tag $1 from $UP"; }
template() {   # the parts of v0.3.7 the generators read, out of the tree's own history; the object ids are those of the released v0.3.7 core
  tag "$TPLTAG"
  [ "$(git -C "$TRX" rev-parse "$TPLTAG:cores/snes/mono")" = e715e53f170fe401d309dd5090dff0bb1e87bc2a ] && [ "$(git -C "$TRX" rev-parse "$TPLTAG:cores/neogeo/layer2_neogeo.v")" = 8c31d98d4a55656fde4256bd2e37bd2636e5adb4 ] || fatal "$TPLTAG in $TRX is not the released v0.3.7"
  rm -rf "${TPL:?}"; mkdir -p "$TPL"
  git -C "$TRX" archive "$TPLTAG" cores/snes/mono cores/neogeo/layer2_neogeo.v cores/neogeo/mono/stubs | tar -x -C "$TPL" || fatal "templates of $TPLTAG"
}
need_branch() { need_tree; [ "$(git -C "$TRX" branch --show-current)" = "$BR" ] || fatal "$TRX is not on $BR (run: bash $PLAN/scripts/s9.sh branch)"; }
need_py() { command -v python3 >/dev/null || fatal "no python3"; }

stage_branch() {
  if [ ! -d "$TRX/.git" ]; then      # every core has its own checkout
    say "branch: cloning $UP into $TRX"
    git -c advice.detachedHead=false clone -q --branch "$TAG" "$UP" "$TRX" || fatal "clone of $UP into $TRX"
  fi
  need_tree; need_py
  cd "$TRX"
  local cur dirty; cur=$(git branch --show-current)
  if [ "$cur" = "$BR" ]; then dirty=$(git status --porcelain | grep -v -E ' cores/cps1/' || true); else dirty=$(git status --porcelain || true); fi
  [ -z "$dirty" ] || { echo "$dirty" | head -8; fatal "tree not clean: commit or stash first${cur:+ (on $cur)}"; }
  tag "$TAG"
  if git rev-parse -q --verify "refs/heads/$BR" >/dev/null; then
    [ "$cur" = "$BR" ] || git checkout -q "$BR"
    say "branch: $BR exists, on it: $(git log --oneline -1)"
  else
    git checkout -q -b "$BR" "$TAG"
    say "branch: $BR made from $TAG ($(git rev-parse --short "$TAG^{commit}"))"
  fi
  git merge-base --is-ancestor "$TAG" HEAD || fatal "$BR does not contain $TAG"
  grep -qx 'host/build_mono_cps1/' .git/info/exclude 2>/dev/null || echo 'host/build_mono_cps1/' >> .git/info/exclude
}

stage_vendor() {
  need_branch
  [ -d "$JT/.git" ] || fatal "$JT is not a jtcores checkout (bash $PLAN/scripts/s0.sh fetch)"
  JT=$JT TRX=$TRX bash "$PLAN/scripts/s1.sh" all
}

stage_install() {
  need_branch; need_py
  [ -f "$D/rtl/files.tcl" ] && [ -d "$D/rtl/cps1" ] || fatal "$D/rtl is not vendored (run the vendor stage)"
  template
  mkdir -p "$D/trx"
  rm -f "$D"/trx/cps_*.v
  cp "$PLAN"/rtl/cps_*.v "$D/trx/"
  say "install: $(ls "$D"/trx/cps_*.v | wc -l) glue files into cores/cps1/trx"
  cp "$PLAN/rtl/cps_timing.tcl" "$PLAN/rtl/cps_mem_timing.tcl" "$D/"
  say "install: cps_timing.tcl, cps_mem_timing.tcl into cores/cps1"
  local tmp; tmp=$(mktemp)
  python3 -I "$PLAN/tools/gen_layer2.py" "$TPL/cores/neogeo/layer2_neogeo.v" > "$tmp" || { rm -f "$tmp"; fatal "gen_layer2.py failed (the template changed?)"; }
  mv "$tmp" "$D/layer2_cps1.v"; chmod 644 "$D/layer2_cps1.v"
  say "install: cores/cps1/layer2_cps1.v generated from cores/neogeo/layer2_neogeo.v"
  python3 -I "$PLAN/tools/gen_mono.py" "$TRX" --tpl "$TPL" --order "$ORDER" || fatal "gen_mono.py failed (the template changed?)"
}

# the Verilator elaboration of layer2_cps1 with the whole machine: sources from the VENDORED tree, the verilator copies of fx68k / T80 from jtcores (the `lint` tags of synth/files.f)
lint_full() {
  [ -x "$HOME/tools/oss-cad-suite/bin/verilator" ] && ! command -v verilator >/dev/null && export PATH="$HOME/tools/oss-cad-suite/bin:$PATH"
  command -v verilator >/dev/null || fatal "verilator not installed (apt-get install -y verilator, or the OSS CAD Suite in ~/tools)"
  local R=$D/rtl w; w=$(mktemp -d)
  local args=() incs=(-I"$R/cps1/hdl" -I"$R/jtframe/hdl/inc" -I"$R/gen") tag path p
  while read -r tag path _; do
    case "$tag" in
      ''|\#*) ;;
      v|sv) p=${path#cores/}; p=${p#modules/}
        case "${p##*/}" in jtcps1_dma.v|jtcps1_video.v|jtcps1_game.v|jtcps1_main.v|jtcps1_pal.v|jtcps1_scroll.v) args+=("$D/fix/scr_tap/${p##*/}");; *) args+=("$R/$p");; esac;;
      lint) [ -f "$JT/$path" ] || fatal "lint copy $JT/$path missing"; args+=("$JT/$path");;
      local) args+=("$R/gen/$path");;
    esac
  done < "$PLAN/synth/files.f"
  args+=("$R/jtframe/hdl/clocking/jtframe_gated_cen.v")
  local defs=() line
  while read -r line; do line=${line%%//*}; line=${line//[[:space:]]/}; if [ -n "$line" ]; then defs+=(-D"$line"); fi; done < "$R/gen/defines"
  cp "$R"/fx68k/hdl/*.mem "$R/cps1/hdl/pal_lut.hex" "$w/"
  # PROCASSINIT exists only in newer Verilators (an older one stops at the unknown name)
  local pai=(); echo 'module t; endmodule' > "$w/t.v"; verilator --lint-only -Wno-PROCASSINIT "$w/t.v" >/dev/null 2>&1 && pai=(-Wno-PROCASSINIT)
  ( cd "$w" && verilator --lint-only -Wall -Wno-DECLFILENAME -Wno-EOFNEWLINE ${pai[@]+"${pai[@]}"} --timescale 1ns/1ps --top-module layer2_cps1 -DJTFRAME_VZ80 "${defs[@]}" "${incs[@]}" \
      "${args[@]}" "$D"/trx/*.v "$D/layer2_cps1.v" "$PLAN/sim/glue/unisim_lint.v" > lint.log 2>&1 ) || true
  local errs warn_our bad
  # a finding = an error, or a warning in OUR files (trx/, layer2_cps1.v) of any class except the unused template inputs / empty pins / unused parameters
  # Verilator 5.055 (VM) classes, reviewed 2026-12-21: SIMILARNAME (cps_pixw X0/x0, intended), SYNCASYNCNET (rst_game is a clk48 flop, upstream jtframe uses it as an async reset: same clock, recovery/removal timed by Vivado)
  bad=$(grep -E '^%Warning' "$w/lint.log" | grep -E "$D/trx/|$D/layer2_cps1.v" | grep -v -E '^%Warning-(UNUSEDSIGNAL|UNUSEDPARAM|PINCONNECTEMPTY|SIMILARNAME|SYNCASYNCNET)' || true)
  # the "Exiting due to N warning(s)" error is -Wall's own: not an error of the design
  errs=$({ grep '^%Error' "$w/lint.log" || true; } | { grep -v 'Exiting due to' || true; } | wc -l)
  warn_our=$(grep -E '^%Warning' "$w/lint.log" | grep -c -E "$D/trx/|$D/layer2_cps1.v" || true)
  if [ "$errs" != 0 ] || [ -n "$bad" ]; then
    { grep -E '^%Error' "$w/lint.log" || true; } | { grep -v 'Exiting due to' || true; } | head -10; echo "$bad" | head -10; echo "findings by class:"; echo "$bad" | sed -E "s/^%Warning-([A-Z0-9]+).*/\1/" | sort | uniq -c
    say "lint log: $w/lint.log"; fatal "Verilator: $errs errors, findings in our files above"
  fi
  # the machine's own ports: no missing / width finding anywhere
  { grep -E '^%Warning-(PINMISSING|WIDTH[A-Z]*|MULTIDRIVEN|LATCH|CASEINCOMPLETE)' "$w/lint.log" || true; } | { grep -v -E "/rtl/(fx68k|jt51|jt6295|jtframe|jteeprom)/|jtcores/modules" || true; } | head -5 > "$w/other.txt"
  [ ! -s "$w/other.txt" ] || { cat "$w/other.txt"; fatal "Verilator: width / pin findings in the vendored machine's wiring"; }
  say "lint: layer2_cps1 + whole machine (${#args[@]} machine files, $(ls "$D"/trx/*.v | wc -l) glue files): 0 errors, 0 findings in our files ($warn_our notes: unused template inputs, empty pins, unused parameters)"
  [ "${KEEP:-0}" = 1 ] && say "lint log kept: $w/lint.log" || rm -rf "$w"
}

stage_check() {
  need_branch; need_py; template
  local bad=0 f
  # 1. files
  for f in layer2_cps1.v cps_timing.tcl cps_mem_timing.tcl mono/core.toml mono/build_mono.tcl mono/build.sh mono/synth_ooc.tcl mono/host/top.v mono/host/pins.xdc mono/host/bootrom_pkg.vhd mono/stubs/overlay_stub.v mono/avid_pins.xdc rtl/files.tcl rtl/NOTICE trx/cps_core.v trx/cps_mem.v; do
    [ -f "$D/$f" ] || { say "FATAL: cores/cps1/$f missing"; bad=1; }
  done
  [ "$bad" = 0 ] || exit 1
  # every path of files.tcl (the globbed trx/*.v apart) exists, relative to host/
  local missing=0 n=0 q
  while read -r q; do
    n=$((n+1)); q=${q//\$cr/$D/rtl}; q=${q//\$cps/$D}
    [ -e "$q" ] || { say "FATAL: files.tcl names $q: missing"; missing=1; }
  done < <(grep -o -E '\$(cr|cps/fix)/[^] \\]+' "$D/rtl/files.tcl")
  [ "$missing" = 0 ] || exit 1
  say "check: files.tcl: $n paths exist; trx/*.v = $(ls "$D"/trx/*.v | wc -l) files"
  # the installed glue is the work repo's
  for f in "$PLAN"/rtl/cps_*.v; do cmp -s "$f" "$D/trx/$(basename "$f")" || { say "FATAL: trx/$(basename "$f") differs from rtl/ of the work repo (run install)"; bad=1; }; done
  cmp -s "$PLAN/rtl/cps_timing.tcl" "$D/cps_timing.tcl" && cmp -s "$PLAN/rtl/cps_mem_timing.tcl" "$D/cps_mem_timing.tcl" || { say "FATAL: the timing scripts differ from rtl/ (run install)"; bad=1; }
  # layer2_cps1.v is what the generator makes
  python3 -I "$PLAN/tools/gen_layer2.py" "$TPL/cores/neogeo/layer2_neogeo.v" | cmp -s - "$D/layer2_cps1.v" || { say "FATAL: layer2_cps1.v is not what gen_layer2.py makes (hand edit? run install)"; bad=1; }
  [ "$bad" = 0 ] || exit 1
  # 2. ports
  python3 -I "$PLAN/tools/check_layer2.py" "$TPL/cores/neogeo/layer2_neogeo.v" "$D/layer2_cps1.v" "$D/trx/cps_core.v" "$D/mono/host/top.v" || fatal "check_layer2.py"
  if [ -f "$TRX/tools/check_layer2_pins.py" ]; then
    ( cd "$TRX" && HOSTDIR=cores/cps1/mono/host python3 tools/check_layer2_pins.py cores/cps1/layer2_cps1.v layer2_cps1 cps_core | tail -2 ) || fatal "check_layer2_pins.py"
  fi
  ( cd "$TRX" && python3 tools/core_toml.py --check | tail -1 && echo "s9: check: core_toml.py: cps1 id=$(python3 tools/core_toml.py get cps1 id) order=$(python3 tools/core_toml.py get cps1 order) delivery=$(python3 tools/core_toml.py get cps1 delivery) lane list: $(python3 tools/core_toml.py list cfw | grep -c -x cps1)" ) || fatal "core_toml.py --check"
  # 3. the host copy: boot ROM (the CORE boot ROM, blob 886c4cff07), pins, no trng, av_v60
  local got; got=$(git -C "$TRX" hash-object "$D/mono/host/bootrom_pkg.vhd")
  [ "$got" = "$BOOT_BLOB" ] || fatal "mono/host/bootrom_pkg.vhd is blob ${got:0:10}, expected $BOOT_BLOB (host/bootrom_core_pkg.vhd of $TAG)"
  cmp -s "$D/mono/host/bootrom_pkg.vhd" "$TRX/host/bootrom_core_pkg.vhd" || fatal "bootrom_pkg.vhd differs from host/bootrom_core_pkg.vhd"
  say "check: boot ROM = host/bootrom_core_pkg.vhd, git blob ${got:0:10} (not the fast-start ROM fbd3547c)"
  grep -q 'set_property CONFIG_MODE SPIx1 \[current_design\]' "$D/mono/host/pins.xdc" && grep -q 'BITSTREAM.CONFIG.CONFIGRATE 16' "$D/mono/host/pins.xdc" || fatal "pins.xdc: SPIx1 / CONFIGRATE 16 missing"
  grep -q -E '\btrng\b' "$D/mono/host/top.v" && fatal "host/top.v has trng"
  grep -q '\.av_v60(av_v60)' "$D/mono/host/top.v" || fatal "host/top.v does not connect av_v60"
  say "check: pins.xdc SPIx1 + CONFIGRATE 16, no trng, av_v60 connected"
  # the A/V port: every host file is the SNES copy's (the Neo Geo's does not work on A/V), but for the three gen_mono.py writes
  local snes=$TPL/cores/snes/mono/host diffs
  diffs=$(diff -rq "$snes" "$D/mono/host" | grep -v -E "/(FROM|bootrom_pkg.vhd|overlay.v) " || true)
  [ -z "$diffs" ] || { echo "$diffs" | head -5; fatal "mono/host differs from cores/snes/mono/host (run install)"; }
  grep -qF 'av_rgb #(.PORT(1)) avr (' "$D/mono/host/hdmi_out.v" && grep -qF '$hd/trx_tone.v' "$D/mono/build_mono.tcl" || fatal "A/V scan-out / trx_tone.v missing in the host copy"
  say "check: mono/host = cores/snes/mono/host (A/V scan-out av_rgb PORT(1), trx_tone.v), but for overlay.v paths, boot ROM, FROM"
  # the recipe, layer-2 side: VMODE bit -> raster + av_v60 inside cps_core
  grep -q 'cps_raster raster' "$D/trx/cps_core.v" && grep -q '\.av_v60(av_v60)' "$D/trx/cps_core.v" && grep -q 'vmode60' "$D/trx/cps_core.v" || fatal "cps_core.v: raster / av_v60 / vmode60 wiring missing"
  # build_mono.tcl names the files it reads; timing hooks
  for f in 'source $cps/rtl/files.tcl' 'source $cps/cps_timing.tcl' 'source $cps/cps_mem_timing.tcl' 'cps1_mono.bit' 'read_xdc ../cores/cps1/mono/avid_pins.xdc'; do
    grep -qF -- "$f" "$D/mono/build_mono.tcl" || fatal "build_mono.tcl: missing: $f"
  done
  say "check: build_mono.tcl reads files.tcl, layer2_cps1.v, cps_timing.tcl, cps_mem_timing.tcl"
  # no game data
  local bad_files; bad_files=$(find "$D" \( -name '*.rom' -o -name '*.zip' -o -name '*.7z' -o -name '*.mra' -o -name '*.bit' -o -name '*.dcp' -o -name '*.cfw' -o -name '*.cor' \) | head -5)
  [ -z "$bad_files" ] || { echo "$bad_files"; fatal "game data or build output under cores/cps1"; }
  say "check: no .rom / .zip / .mra / .bit / .dcp / .cfw / .cor under cores/cps1"
  # 4. the machine
  lint_full
  say "check: OK"
}

register() {   # host/layers.txt, section ignore: every tracked file of cores/ is in exactly one section (ci/layers_check.sh); a large core is in no layer key. Idempotent.
  grep -qx cores/cps1 "$TRX/host/layers.txt" && return 0
  [ "$(grep -cx cores/diag "$TRX/host/layers.txt")" = 1 ] || fatal "host/layers.txt: the line cores/diag is not there exactly once"
  sed -i 's#^cores/diag$#cores/diag\ncores/cps1#' "$TRX/host/layers.txt"
  say "commit: host/layers.txt: cores/cps1 registered"
}

stage_commit() {
  need_branch
  cd "$TRX"
  local extra; extra=$(git status --porcelain | grep -v -E ' (cores/cps1/|host/layers.txt$)' || true)
  [ -z "$extra" ] || { echo "$extra" | head; fatal "changes outside cores/cps1: not ours (commit or stash them)"; }
  register
  git add host/layers.txt cores/cps1 ':!cores/cps1/app'          # the app is S10's own commit (scripts/s10.sh commit)
  if git diff --cached --quiet; then say "commit: nothing to commit"; else
    git -c user.name=OldMan2525 -c user.email=81668787+OldMan2525@users.noreply.github.com commit -q -F - <<'MSG'
S9: Capcom CPS-1 core (jtcps1) on MultiCore v0.3.10: layer 2, glue, flat host copy, descriptor

cores/cps1: rtl/ (vendored jtcps1 + jtframe/fx68k/jt51/jt6295/jteeprom/T80 unchanged, NOTICE, SHA256SUMS, files.tcl), trx/ (cps_core, cps_mem + caches, frame writer, audio, pads, registers, header replay, clocks),
layer2_cps1.v (generated from layer2_neogeo.v), cps_timing.tcl + cps_mem_timing.tcl, mono/ (host copy of the Neo Geo's with the core boot ROM, build_mono.tcl, build.sh, core.toml: id cps1, experimental).
The app is S10's (cores/cps1/app, its own commit); no ROM, no game data.
MSG
  fi
  git log --oneline -1
  say "commit: OK ($(git ls-files cores/cps1 | wc -l) tracked files under cores/cps1)"
}

stage_help() { echo "s9: next: bash $PLAN/scripts/s10.sh install, commit; then bash $PLAN/scripts/v0310.sh build, pack (v0310.sh all does everything)"; }

case "${1:-}" in
  branch)  stage_branch;;
  vendor)  stage_vendor;;
  install) stage_install;;
  check)   stage_check;;
  commit)  stage_commit;;
  all)     stage_branch; stage_vendor; stage_install; stage_check; stage_commit; stage_help;;
  help)    stage_help;;
  *) sed -n '2,15p' "$0"; exit 2;;
esac
