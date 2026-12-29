#!/usr/bin/env bash
# The CPS-1 core on MultiCore v0.3.10 / SDK 0.9.0, in a build tree of its own (~/trx-cps1-0310; no other core's tree is touched).
#   bash scripts/v0310.sh all      tree, build, pack (35 to 60 minutes; one Vivado run at a time, it refuses to start beside another)
#   bash scripts/v0310.sh tree     jtcores at its pin (scripts/s0.sh; ~/jtcores when it is there and untouched), v0.3.10 + cores/cps1 (scripts/s9.sh, s10.sh), checked, committed on the branch cps1-0.3.10
#   bash scripts/v0310.sh build    build_core.sh (the bitstream; its own pack uses the shared app and may stop: ignored, `pack` makes the real .cor)
#   bash scripts/v0310.sh pack     the CPS-1's own app from the published SDK 0.9.0 + this build's bitstream -> ~/trx64-artifacts/cps1-<commit>.cor
#   bash scripts/v0310.sh test     optional: the app's checks and benches (s10_check.sh) against SDK 0.9.0's sources (a minute, no Vivado)
# Every step stops with "STOP:" and the reason. Safe to run again.
# Env overrides: T (tree), UP / UP_URL / EEPROM_URL (git URLs or local paths of MultiCore, jtcores, jteeprom), JT (jtcores checkout), ART (output folder), BIT (bitstream).
set -euo pipefail
ID=cps1; W=$(cd "$(dirname "$0")/.." && pwd); T=${T:-$HOME/trx-$ID-0310}; TAG=v0.3.10; BR=$ID-0.3.10
export UP=${UP:-git@github.com:Jondalar/TRX64U-MultiCore.git}
JT_PIN=b25314ad8e978e13e678ecca1e1ed0467249e105; JT_MODS="fx68k:1217ab8 jt51:2ca6601 jt6295:f55e8e2 jteeprom:72a28e3"
SDK=trx64-sdk-0.9.0.tar.gz; SHA=9f5d1c6199bc913cee6baf3ccb0f3ca20aab9eefbb5f16f5b9890484e3b279b6
OUT=$W/s0310_out; ART=${ART:-$HOME/trx64-artifacts}; mkdir -p "$OUT"
stop() { echo "STOP: $*"; exit 1; }
clean() { [ -z "$(git -C "$1" status --porcelain)" ] || stop "$1 has uncommitted changes (git -C $1 status --short)"; }
run() { # run <log name> <what> <command...>: quiet, the end of the log on trouble
  local l=$OUT/$1.log w=$2; shift 2
  "$@" > "$l" 2>&1 || { tail -12 "$l"; stop "$w (log $l)"; }
}

pristine() { # the checkout $1 is at the pin and nobody changed a file in it
  local m d=$1            # jtcores has files of its own under modules/jteeprom; s0.sh puts the jteeprom repository there, as for every release of this core
  [ "$(git -C "$d" rev-parse HEAD 2>/dev/null)" = "$JT_PIN" ] && [ -z "$(git -C "$d" status --porcelain -uno --ignore-submodules -- . ':(exclude)modules/jteeprom')" ] || return 1
  for m in $JT_MODS; do
    [ -e "$d/modules/${m%:*}/.git" ] || continue          # not fetched yet: s0.sh does it
    [ "$(git -C "$d/modules/${m%:*}" rev-parse --short=7 HEAD)" = "${m#*:}" ] && [ -z "$(git -C "$d/modules/${m%:*}" status --porcelain -uno)" ] || return 1
  done
}
upstream() { # sets JT: ~/jtcores when it can be used, else an own checkout beside it
  if [ -z "${JT:-}" ]; then
    JT=$HOME/jtcores
    if [ -e "$JT" ] && ! pristine "$JT"; then JT=$HOME/jtcores-${JT_PIN:0:7}; echo "tree: ~/jtcores is at another commit or has changes: using $JT"; fi
  fi
  export JT
  run upstream "jtcores: scripts/s0.sh" bash "$W/scripts/s0.sh" fetch
  pristine "$JT" || stop "$JT is not jotego/jtcores ${JT_PIN:0:7} with its pinned modules ($JT_MODS), unchanged"
}

tree() {
  clean "$W"
  command -v g++ >/dev/null || stop "no g++: sudo apt install -y build-essential"
  command -v verilator >/dev/null || [ -x "$HOME/tools/oss-cad-suite/bin/verilator" ] || stop "no verilator (the lint of the installed core): the OSS CAD Suite in ~/tools, or sudo apt install -y verilator"
  upstream
  export TRX=$T TAG BR
  run branch   "the MultiCore tree (s9.sh branch)" bash "$W/scripts/s9.sh" branch
  run vendor   "s9.sh vendor"   bash "$W/scripts/s9.sh" vendor
  run install  "s9.sh install"  bash "$W/scripts/s9.sh" install
  run app      "s10.sh install" bash "$W/scripts/s10.sh" install
  run check    "s9.sh check"    bash "$W/scripts/s9.sh" check
  grep -E 'boot ROM =|lint:|check: OK' "$OUT/check.log" | cut -c1-150
  run commit   "s9.sh commit"   bash "$W/scripts/s9.sh" commit
  run appc     "s10.sh commit"  bash "$W/scripts/s10.sh" commit
  cd "$T"
  run gates    "the tree's own checks" bash -c "python3 tools/core_toml.py --check && python3 tools/check_core_id.py && bash ci/layers_check.sh && python3 tools/check_large_copies.py"
  [ -z "$(git status --short --ignored "cores/$ID" | grep '^!!' || true)" ] || stop ".gitignore of $T hides a file of cores/$ID"
  clean "$T"; clean "$W"
  echo "tree: OK $(git log --oneline -1)"
}
ready() {
  cd "$T" || stop "no $T: run tree first"
  [ "$(git branch --show-current)" = "$BR" ] && [ -f "cores/$ID/app/sdk.toml" ] || stop "$T is not on $BR with cores/$ID: run tree first"
  clean "$T"
}
build() {
  ready
  [ -z "$(docker ps --format '{{.Image}}' | grep vivado || true)" ] || stop "another Vivado run is on (docker ps): wait for it, then: bash $W/scripts/v0310.sh build, then pack"
  export PATH="$HOME/bin:$PATH"; command -v build_core.sh >/dev/null || stop "no build_core.sh in ~/bin"
  rm -f "$OUT/build.ok"; date +%s > "$OUT/build.start"
  echo "build: started $(date +%H:%M), log $OUT/build.log"
  TRX_REPO="$T" build_core.sh "$ID" > "$OUT/build.log" 2>&1 || true
  grep -nE 'mono cache|WNS|timing failed|no bitstream|=== impl' "$OUT/build.log" | tail -8 || true
  ! grep "cannot remove /srv/trx64-build/app-src" "$OUT/build.log" || stop "root-owned files: with no other build running, sudo rm -rf /srv/trx64-build/app-src, then build again"
  grep -qE 'mono cache hit|WNS' "$OUT/build.log" || { tail -25 "$OUT/build.log"; stop "no bitstream was made"; }
  ! grep -qE "timing failed|mono $ID: (no bitstream|stopped)" "$OUT/build.log" || stop "timing failed or no bitstream: keep $OUT/build.log"
  ! grep -q 'NOT the current key' "$OUT/build.log" || stop "build_core.sh took an older bitstream from its cache: keep $OUT/build.log"
  # a file Vivado could not read or a dropped constraint gives only a warning, and a wrong core
  if grep -nE 'CRITICAL WARNING.*(Synth 8-4445|Synth 8-2898|Designutils 20-1307|could not open|cannot open)' "$OUT/build.log" | head -5 | grep .; then stop "Vivado skipped a file or a constraint"; fi
  git rev-parse HEAD > "$OUT/build.ok"
  echo "build: OK"
}
sdk() {
  mkdir -p "$HOME/trx64-sdk"
  [ -s "$HOME/trx64-sdk/$SDK" ] || curl -fsSL -o "$HOME/trx64-sdk/$SDK" "https://github.com/trx64-mc/sdk-foundation/releases/download/sdk-0.9.0/$SDK" || stop "download of $SDK"
  echo "$SHA  $HOME/trx64-sdk/$SDK" | sha256sum -c --quiet || stop "the SDK file is not sdk-0.9.0's (delete $HOME/trx64-sdk/$SDK)"
}
pack() {
  ready
  local BIT=${BIT:-/srv/trx64-build/cache/multicore/runs/local/large-$ID/${ID}_mono.bit} C; C=$(git rev-parse --short=8 HEAD)
  [ "$(cat "$OUT/build.ok" 2>/dev/null)" = "$(git rev-parse HEAD)" ] || stop "no good build of $C: run build first"
  [ -s "$BIT" ] || stop "no bitstream at $BIT: run build first"
  grep -q 'mono cache hit' "$OUT/build.log" 2>/dev/null || [ "$(stat -c %Y "$BIT")" -ge "$(cat "$OUT/build.start" 2>/dev/null || echo 9999999999)" ] || stop "the bitstream is older than this build: run build again"
  sdk; mkdir -p "$ART"; rm -rf "$OUT/app" "$OUT/cor"; mkdir -p "$OUT/app" "$OUT/cor"
  if command -v riscv32-unknown-elf-gcc >/dev/null; then bash tools/sdk_core_app.sh "$HOME/trx64-sdk/$SDK" "$ID" "$OUT/app" > "$OUT/link.log" 2>&1 || { tail -20 "$OUT/link.log"; stop "the app does not link"; }
  else docker run --rm --init --entrypoint /bin/bash --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$T:/w" -v "$HOME/trx64-sdk:/sdk:ro" -v "$OUT/app:/out" -w /w 1541u-build:latest \
    -c "RV_PREFIX=riscv32-unknown-elf- bash tools/sdk_core_app.sh /sdk/$SDK $ID /out" > "$OUT/link.log" 2>&1 || { tail -20 "$OUT/link.log"; stop "the app does not link"; }; fi
  grep 'sdk_core_app: ok' "$OUT/link.log" | cut -c1-80
  mget() { TRX_CORE_DESC="$T/cores/$ID/mono/core.toml" python3 tools/core_toml.py get "$ID" "$1"; }
  bash tools/pack_large_cor.sh --id "$ID" --name "$(mget name)" --short "$(mget short)" --version "$(mget version)" --bit "$BIT" --app-bin "$OUT/app/$ID.app" --heap 0 \
    --sizes "cores/$ID/app/sdk.toml" --bit-commit "$C" --app-commit "$C" --out "$OUT/cor" > "$OUT/pack.log" 2>&1 || { tail -20 "$OUT/pack.log"; stop "the packer stopped"; }
  cp "$OUT/cor/$ID.cor" "$ART/$ID-$C.cor"; ls -l "$ART/$ID-$C.cor" | awk '{print $5, $9}'; sha256sum "$ART/$ID-$C.cor"
  echo "pack: OK"
}
tests() { # the tree's own coreapp/src is not SDK 0.9.0's: a scratch clone gets the base sources of the pinned SDK, the ones the app is linked from
  ready; sdk
  local X; X=$(mktemp -d); trap "rm -rf '$X'" EXIT
  git clone -q "$T" "$X/t" || stop "scratch clone"
  tar -xzf "$HOME/trx64-sdk/$SDK" -C "$X" || stop "unpacking $SDK"
  cp -r "$X/${SDK%.tar.gz}"/menusim/. "$X/t/" || stop "the SDK has no menusim"
  TRX=$X/t bash "$W/scripts/s10_check.sh" all || stop "a check is red"
  echo "test: OK"
}
case "${1:-}" in tree|build|pack) "$1" ;; test) tests ;; all) tree; build; pack ;; *) sed -n '2,10p' "$0"; exit 2 ;; esac
