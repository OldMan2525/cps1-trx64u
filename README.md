# Capcom CPS-1 core for TRX64U-MultiCore

The Capcom CP System (CPS-1) arcade board (Ghouls'n Ghosts, Strider, Final Fight, Street Fighter II and relatives: 68000, Z80,
YM2151, OKI MSM6295, three scroll layers, sprites, stars) for the [TRX64U-MultiCore](https://github.com/Jondalar/TRX64U-MultiCore)
host on the Commodore 64 Ultimate. The machine is [jotego's jtcps1](https://github.com/jotego/jtcores) (`cores/cps1`).
It is a large (flat) core: host and core are one bitstream. Credits: [CREDITS.md](CREDITS.md).

**Status: experimental, core id `cps1`.** Tested: **Ghouls'n Ghosts** on a C64 Ultimate (XC7A50T) with TRX64U-MultiCore
(picture, sound and play; NTSC, including the A/V port on a Commodore 1702). Everything else is untested.
v0.4.0 is the same machine built for host **0.4.0**, with a new menu app; Ghouls'n Ghosts runs on it (2026-12-30). The XC7A100T file runs on real hardware too (2026-12-31), the same as the other one.
Please report bugs in [Issues](../../issues).

## Games
One game = one MiSTer `.rom` made from jotego's MRA (below). The CPS-1 games of jotego's `jtcps1` MRAs load (up to 12 MB of ROM);
only Ghouls'n Ghosts has been tried. CPS-1.5 / QSound games (Cadillacs and Dinosaurs, The Punisher, Warriors of Fate, ...) and CPS-2
are a different machine and do not run here.

## Known issues in this release
- The game runs at the board's 59.64 Hz while the output is 60 Hz (or 50 Hz), so every few seconds a frame is shown twice (at 50 Hz
  more often).
- DIP switches are raw hex nibbles (with each game's defaults from the MRA when DIP source = Game defaults).
- The Tasks list has three diagnostic entries (DDR2 echo test, VRAM marker test, Save debug dump) for bug reports.

## Install
Download the file for your FPGA from the [latest release](../../releases/latest): `cps1.cor` for the XC7A50T (C64 Ultimate) or `cps1_100T.cor` for the XC7A100T (the host refuses the other one), and put it as `cps1.cor` in the cores folder of the
host (`/Usb0/cores/`).

## Make a .rom (you supply the game)
No game data is included or distributed here. You need your own MAME-style ROM zip and the game's `.mra` file from jotego's
[jtbin](https://github.com/jotego/jtbin) (`mra/`, the ones for `jtcps1`), then MiSTer's `mra` tool
([mra-tools-c](https://github.com/sebdel/mra-tools-c)):

    mra -z /folder/with/the/zips "Ghouls'n Ghosts (World).mra"

Copy the resulting `.rom` to the stick. Name it after the MAME set (e.g. `ghouls.rom`) or keep the MRA's game name: the app picks
the game's default DIP switches by it.

## Use
Start the core, open the Library (F3), pick the `.rom`, **Run**. The game is also the "Game" slot on Home (**Reload the game**).

| Control | Player 1 | Player 2 |
|---|---|---|
| Stick | joystick port 1 | joystick port 2 |
| Button 1 | joystick fire | joystick fire |
| Buttons 2 / 3 / 4 / 5 / 6 | SPACE / Z / X / C / V | right SHIFT / `/` / `,` / `.` / `:` |
| Start | F1 | F7 |
| Coin | F5 | + |
| Service | F3 | = |

**USB pads (Xbox layout by default):** buttons 1 2 3 = X Y RB, buttons 4 5 6 = A B LB, Start = Start, Back = Coin; D-pad or left
stick. In Ghouls'n Ghosts button 1 is attack and button 2 is jump. Change the map with "Map buttons, pad 1 / 2".
"Joystick ports: Swapped" exchanges the two C64 ports.

**Settings:** *Video system* NTSC 60 Hz (default), PAL 50 Hz or PAL-60, for HDMI and the A/V port; CPU 10 MHz (as the board) or
12 MHz; PCB type; test switch; DIP source (game defaults or manual) and the DIP nibbles; FM, PCM and effects levels; joystick ports;
pad map.

## Build
See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md). The registers are in [docs/regs.md](docs/regs.md).

## Versioning
A release `vX.Y.Z` is built against TRX64U-MultiCore host `X.Y.Z` and runs only on that host.

| Release | Host |
|---|---|
| v0.4.0 | 0.4.0 (app on SDK 0.10.0, first file for the XC7A100T; the machine is unchanged) |
| v0.3.10 | 0.3.10 (app on SDK 0.9.0, `Reset` and `Restart Core` in F1; the machine is unchanged) |
| v0.3.7 | 0.3.7 (smoother scrolling, background lines fixed) |
| v0.3.6 | 0.3.6 (first release: Ghouls'n Ghosts) |

## Licence
GPL v3 or later: see [LICENSE](LICENSE) and [NOTICE](NOTICE). Provenance: [PROVENANCE.md](PROVENANCE.md).
