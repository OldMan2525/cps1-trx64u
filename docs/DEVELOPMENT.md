# Building the core

Needs: Linux, git, python3, g++, iverilog, Verilator 5, Docker with a Vivado 2024.1 Artix-7 image (`vivado-env:2024.1` of
TRX64U-MultiCore), a `riscv32-unknown-elf-` toolchain image for the app, and about 35 minutes. One Vivado run at a time.

The scripts expect these checkouts (`TRX`, `JT` override the last two):

    git clone https://github.com/OldMan2525/cps1-trx64u ~/cps1-plan
    git clone https://github.com/Jondalar/TRX64U-MultiCore ~/TRX64U-MultiCore
    git -C ~/TRX64U-MultiCore checkout -q v0.3.7
    UP_URL=https://github.com/jotego/jtcores.git EEPROM_URL=https://github.com/jotego/jteeprom.git bash ~/cps1-plan/scripts/s0.sh fetch

## 1. The core into the MultiCore tree

    UP=https://github.com/Jondalar/TRX64U-MultiCore.git bash ~/cps1-plan/scripts/s9.sh all

makes a separate checkout `~/trx-cps1` with branch `cps1-0.3.7` from `v0.3.7`, vendors jtcps1 with `patches/cps1-trx.patch` into `cores/cps1/rtl`, installs the glue,
layer 2 and flat host copy, checks and lints, and commits.

## 2. The app's files

    bash ~/cps1-plan/scripts/s10.sh install
    bash ~/cps1-plan/scripts/s10.sh check
    bash ~/cps1-plan/scripts/s10.sh commit

## 3. Gateware
The releases are built with the author's helper `build_core.sh cps1`, which runs the tree's flat build and app lane on a
committed checkout. Without it, the tree's own command is (see `cores/cps1/mono/build.sh`):

    cd ~/trx-cps1
    docker run --rm -v "$PWD":/src -w /src vivado-env:2024.1 cores/cps1/mono/build.sh

The build fails when timing is not met.

## 4. The core's own app and the .cor
The app is linked from the host's SDK package (`SDKDIR`, default: where `build_core.sh` leaves it):

    bash ~/cps1-plan/scripts/s10.sh nolink
    bash ~/cps1-plan/scripts/s10.sh link
    bash ~/cps1-plan/scripts/s10.sh pack

`link` uses the Docker image `1541u-build:latest` (a `riscv32-unknown-elf-gcc` image). `pack` writes `~/cps1-cor/cps1.cor`;
set `BIT=` to the flat bitstream if you built without `build_core.sh`. The `.cor` that `build_core.sh` itself writes carries
the shared app, not this core's: do not use it.

## Benches
`scripts/s3.sh` (DDR2 bridge and caches), `scripts/s4.sh all` (glue), `sim/padchain` (pads), `app/tests/` (run by `s10.sh check`),
`scripts/lint.sh` (the machine with `synth/files.f`). `scripts/s0.sh` and `synth/` also hold the out-of-context synthesis runs.
