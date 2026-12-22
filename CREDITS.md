# Credits

## The machine
- **Jose Tejada (jotego)**: jtcps1, jtframe, jt51 (YM2151), jt6295 (OKI MSM6295), jteeprom, from
  [jtcores](https://github.com/jotego/jtcores) at `b25314a`. jotego's MRAs (jtbin) are the source of the `.rom` layout and the DIP defaults.
- **Jorge Cwik**: fx68k (68000).
- **Daniel Wallner**, **MikeJ** and **Sorgelig**: T80 (Z80).

## The platform
- **Alex Damhuis / Jondalar**: [TRX64U-MultiCore](https://github.com/Jondalar/TRX64U-MultiCore), the host; the Neo Geo core's
  layer-2 shell, app, pad, register, raster and frame-writer patterns; the Super Nintendo core's flat host copy.

## This repository
- Glue (DDR2 bridge and caches, tile-map shadow, frame writer, video raster, audio, controls, registers, `.rom` header replay),
  the patch to jtcps1, the core app, build scripts and benches: **OldMan2525**, with Claude (Anthropic) as coding assistant.
