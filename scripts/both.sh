# The steps every core of OldMan2525 shares for MultiCore v0.4.0 / SDK 0.10.0: both FPGAs, one app. Sourced by scripts/v0400.sh, the same file in every repository.
# The caller sets ID W T BR TAG, and for the XC7A50T either NEW50=1 (a Vivado run) or REL50 (tag of the release whose tested bitstream is packed again), COR50 (sha256 of
# that release's .cor), COM50 (its build commit) and GW50 (gateware_id of the tree it was built from: another gateware stops here).
SDKV=0.10.0; SDK=trx64-sdk-$SDKV.tar.gz; SHA=00426ecc3aa1c259f094d85282757e71230ff65f9a6aaa8e759c4bf8fe7e935b
SDKDIR=${SDKDIR:-$HOME/trx64-sdk}; OUT=${OUT:-$W/v0400_out}; ART=${ART:-$HOME/trx64-artifacts}; CACHE=${CACHE:-/srv/trx64-build/cache}; mkdir -p "$OUT"
stop() { echo "STOP: $*"; exit 1; }
g() { git -c user.name=OldMan2525 -c user.email=81668787+OldMan2525@users.noreply.github.com "$@"; }
on_tree() { cd "$T" 2>/dev/null || stop "no $T: run tree first"; [ "$(git branch --show-current)" = "$BR" ] && [ -d "cores/$ID" ] && [ -z "$(git status --short)" ] || stop "$T is not clean on $BR: run tree first"; }
mget() { TRX_CORE_DESC="$T/cores/$ID/mono/core.toml" python3 "$T/tools/core_toml.py" get "$ID" "$1"; }
# what the bitstream is made of: every file of the core but the app, benches, tools, logo, papers and the descriptor (the version is in no bitstream)
gateware_id() { git -C "$T" ls-tree -r HEAD "cores/$ID" | grep -vE "	cores/$ID/((app|sim|tools|logo|docs|app-goldens)/|mono/(core\.toml|reports/|host/FROM)|[^/]*\.(md|sh)\$)" | sha256sum | cut -c1-16; }

get_sdk() {
  mkdir -p "$SDKDIR"
  [ -s "$SDKDIR/$SDK" ] || curl -fsSL -o "$SDKDIR/$SDK" "https://github.com/trx64-mc/sdk-foundation/releases/download/sdk-$SDKV/$SDK" || stop "download of $SDK"
  echo "$SHA  $SDKDIR/$SDK" | sha256sum -c --quiet || stop "the SDK file is not sdk-$SDKV's (delete $SDKDIR/$SDK)"
  SDKFILE="$SDKDIR/$SDK"; if declare -F sdk_patch >/dev/null; then sdk_patch; fi
}
# the core's app, before Vivado: a link error is told in a minute, not in an hour. The app is the same for both FPGAs.
app() {
  on_tree; get_sdk; rm -rf "${OUT:?}/app"; mkdir -p "$OUT/app"
  if command -v riscv32-unknown-elf-gcc >/dev/null; then bash tools/sdk_core_app.sh "$SDKFILE" "$ID" "$OUT/app" > "$OUT/link.log" 2>&1 || { tail -20 "$OUT/link.log"; stop "the app does not link"; }
  else docker run --rm --init --entrypoint /bin/bash --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$T:/w" -v "$(dirname "$SDKFILE"):/sdk:ro" -v "$OUT/app:/out" -w /w 1541u-build:latest \
    -c "RV_PREFIX=riscv32-unknown-elf- bash tools/sdk_core_app.sh /sdk/$(basename "$SDKFILE") $ID /out" > "$OUT/link.log" 2>&1 || { tail -20 "$OUT/link.log"; stop "the app does not link"; }; fi
  [ -s "$OUT/app/$ID.app" ] || { tail -20 "$OUT/link.log"; stop "no app after the link"; }
  git rev-parse HEAD > "$OUT/app.ok"; grep 'sdk_core_app: ok' "$OUT/link.log" | cut -c1-80
}
# lane <id | id_100t>: MultiCore's own Vivado lane on a clean clone of the tree; $OUT/<lane>.path = the finished .bit in the build cache
lane() {
  on_tree; local l=$1 log="$OUT/$1.log" dps key bit suffix=""; case "$l" in *_100t) suffix=_100t ;; esac
  dps=$(docker ps --format '{{.Image}}') || stop "docker ps failed: cannot tell whether another Vivado run is on"
  ! grep -q vivado <<<"$dps" || stop "another Vivado run is on (docker ps): wait for it, then: bash $W/scripts/v0400.sh build, then pack"
  [ -w "$CACHE" ] || stop "the build cache $CACHE is not writable"
  rm -f "$OUT/$l.path"; rm -rf "${OUT:?}/ci-src"; git clone -q --depth 1 --branch "$BR" "file://$T" "$OUT/ci-src" || stop "clone of $T"
  echo "build $l: started $(date +%H:%M), log $log"
  docker run --rm --init --user "$(id -u):$(id -g)" -v "$CACHE:/cache" -v "$OUT/ci-src:/src" -w /src -e HOME=/tmp -e TRX_VIVADO_THREADS="${TRX_VIVADO_THREADS:-$(nproc)}" \
    vivado-env:2024.1 ci/child.sh vivado "large:$l" > "$log" 2>&1 || true
  grep -E 'mono cache hit|Post Routing Timing|WNS mono|timing failed|no bitstream|CHILD RED|stopped at the time limit' "$log" | cut -c1-170 | tail -6 || true
  ! grep -qE 'timing failed|no bitstream|CHILD RED|stopped at the time limit' "$log" || stop "no good bitstream for $l: keep $log"
  if grep -nE 'CRITICAL WARNING.*(Synth 8-4445|Synth 8-2898|Designutils 20-1307|could not open|cannot open|not a valid site)' "$log" | head -5 | grep .; then stop "Vivado skipped a file or a constraint"; fi
  key=$(grep -oE "::group::mono $ID [0-9a-f]+" "$log" | tail -1 | awk '{print $NF}'); [ -n "$key" ] || { tail -20 "$log"; stop "no bitstream key in $log"; }
  bit="$CACHE/multicore/bit/mono-$l-$key/${ID}_mono$suffix.bit"; [ -s "$bit" ] && [ -f "$(dirname "$bit")/DONE" ] || stop "no finished bitstream $bit"
  echo "$(git rev-parse HEAD) $(sha256sum < "$bit" | cut -d' ' -f1) $bit" > "$OUT/$l.path"
  echo "build $l: OK"
}
# the XC7A50T's tested bitstream out of the released .cor (record 5 is the .bit file as it is)
bit50() {
  on_tree; [ "$(gateware_id)" = "$GW50" ] || stop "the gateware is not the one of release $REL50 ($(gateware_id), not $GW50): the XC7A50T needs a Vivado run (NEW50=1)"
  local c="$OUT/$ID-$REL50.cor"
  [ -s "$c" ] || curl -fsSL -o "$c" "https://github.com/OldMan2525/$REPO/releases/download/$REL50/$ID.cor" || stop "download of $ID.cor $REL50"
  echo "$COR50  $c" | sha256sum -c --quiet || stop "$c is not the released file (delete it)"
  python3 -I - "$T/tools" "$c" "$OUT/${ID}_mono.bit" "$ID" <<'PY' || stop "no bitstream in the released .cor"
import hashlib, json, sys
sys.path.insert(0, sys.argv[1]); import cor_pack
m, recs = cor_pack.parse(open(sys.argv[2], "rb").read())[:2]
bit = bytes(recs[5]); assert m["id"] == sys.argv[4] and hashlib.sha256(bit).hexdigest() == m["bit_sha256"] and m["idcode"] == "0362c093"
open(sys.argv[3], "wb").write(bit); print("XC7A50T: the tested bitstream of", m["version"], m["bit_sha256"][:16])
PY
  echo "$(git rev-parse HEAD) $(sha256sum < "$OUT/${ID}_mono.bit" | cut -d' ' -f1) $OUT/${ID}_mono.bit" > "$OUT/$ID.path"
}
build() { lane "${ID}_100t"; if [ "${NEW50:-0}" = 1 ]; then lane "$ID"; else bit50; fi; }
pack_one() {   # <lane> <fpga> <file name> <bit commit>
  local h s b; read -r h s b < "$OUT/$1.path" 2>/dev/null || stop "no bitstream for $1: run build first"
  [ "$h" = "$(git rev-parse HEAD)" ] && [ "$(sha256sum < "$b" | cut -d' ' -f1)" = "$s" ] || stop "the bitstream of $1 is not this tree's: run build again (unchanged gateware comes from the cache)"
  rm -rf "${OUT:?}/cor-$1"; mkdir -p "$OUT/cor-$1"
  bash tools/pack_large_cor.sh --id "$ID" --name "$(mget name)" --short "$(mget short)" --version "$(mget version)" --bit "$b" --fpga "$2" --app-bin "$OUT/app/$ID.app" --heap "${HEAP:-0}" \
    --sizes "cores/$ID/app/sdk.toml" --bit-commit "$4" --app-commit "$C" --out "$OUT/cor-$1" > "$OUT/pack-$1.log" 2>&1 || { tail -20 "$OUT/pack-$1.log"; stop "the packer stopped ($2)"; }
  cp "$OUT/cor-$1/$ID.cor" "$ART/$3"; ls -l "$ART/$3" | awk '{print $5, $9}'; sha256sum "$ART/$3"
}
pack() {
  on_tree; mkdir -p "$ART"; C=$(git rev-parse --short=8 HEAD)
  [ -s "$OUT/app/$ID.app" ] && [ "$(cat "$OUT/app.ok" 2>/dev/null)" = "$(git rev-parse HEAD)" ] || stop "no app of this tree: run app first"
  pack_one "${ID}_100t" xc7a100t "${ID}_100T-$C.cor" "$C"
  pack_one "$ID" xc7a50t "$ID-$C.cor" "$([ "${NEW50:-0}" = 1 ] && echo "$C" || echo "$COM50")"
  echo "pack: OK ($ID, both FPGAs)"
}
main() { case "${1:-}" in tree|app|build|pack) "$1" ;; all) tree; app; build; pack ;; *) echo "usage: v0400.sh all | tree | app | build | pack"; exit 2 ;; esac; }
