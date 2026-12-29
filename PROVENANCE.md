# Provenance

Where every third-party or derived part comes from and what was changed. State: 2026-12-29 (v0.3.10; the sources of the machine are those of v0.3.7).

## Upstream (fetched at build time, not stored here)
| Upstream | Commit |
|---|---|
| https://github.com/jotego/jtcores (`cores/cps1`, `modules/jtframe`, submodules fx68k, jt51, jt6295) | `b25314ad8e978e13e678ecca1e1ed0467249e105` |
| https://github.com/jotego/jteeprom | `72a28e36e3b4ea737e861eef662287f769fd1dc9` |
| https://github.com/Jondalar/TRX64U-MultiCore (build environment) | tag `v0.3.10` (`2395b4d8`); host copy and layer 2 template from tag `v0.3.7` (`d33b827`) |

## Changes to upstream
`patches/cps1-trx.patch` (applied by `scripts/s1.sh` / `s9.sh` in the build tree, where it is also stored with checksums and a
NOTICE) changes `jtcps1_dma.v`, `jtcps1_video.v`, `jtcps1_game.v`, `jtcps1_main.v`, `jtcps1_pal.v` and `jtcps1_scroll.v`, each change behind a define
(`synth/defines`): taps for the tile-map shadow and the frame writer, the palette in 6 clocks per pixel (`JTCPS1_PAL_6CLK`),
the first tile row preloaded (`JTCPS1_DMA_PRELOAD`), tile rows loaded early and retried until the row starts (`JTCPS1_DMA_EARLY`),
the scroll line buffer chosen when it is read and the tile row bank held while it is drawn from (`JTCPS1_SCR_LATE`).
Work RAM, VRAM and the ROMs are in the host's DDR2 (`rtl/cps_mem.v`, `rtl/cps_cache.v`, `rtl/cps_scr_shadow.v`).

## Taken or adapted from TRX64U-MultiCore (Alex Damhuis, GPL-3.0-or-later)
| File here | Source |
|---|---|
| rtl/cps_audio.v, cps_pad.v, cps_regs.v, cps_raster.v, cps_pixw.v, cps_clk.v, cps_cfgsync.v | the Neo Geo core's modules (each header says so) |
| app/lib/cps1.cc, app/*.toml | the shape of cores/neogeo/app |
| app/lib/hk_defaults.h | copy of the core apps' shared header |
| layer2_cps1.v, mono/ (not stored here) | generated in the build tree by tools/gen_layer2.py (from cores/neogeo/layer2_neogeo.v) and tools/gen_mono.py (from cores/snes/mono) |

The rest of this repository was written for this project by OldMan2525.

## Checks
`tools/check_no_roms.sh` (optionally `--against` a folder of your ROM files) looks for game data in the tracked files.
Comments that name `docs/S*.md`, `PLAN.md` or scripts not in this repository (`s12`, `s13`, `s16`, `s17`) refer to private work
notes and debug tools which are not part of it.
