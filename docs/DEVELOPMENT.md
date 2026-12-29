# Building the core

Needs: Linux, git, python3, g++, iverilog, Verilator 5, Docker with a Vivado 2024.1 Artix-7 image (`vivado-env:2024.1` of
TRX64U-MultiCore), a `riscv32-unknown-elf-` toolchain image for the app, and about 35 minutes. One Vivado run at a time.

## One command

    git clone https://github.com/OldMan2525/cps1-trx64u ~/cps1-build
    export UP=https://github.com/Jondalar/TRX64U-MultiCore UP_URL=https://github.com/jotego/jtcores.git EEPROM_URL=https://github.com/jotego/jteeprom.git
    bash ~/cps1-build/scripts/v0310.sh tree

fetches jtcores at its pin (`~/jtcores`), makes `~/trx-cps1-0310` = MultiCore `v0.3.10` on the branch `cps1-0.3.10`, vendors jtcps1 with `patches/cps1-trx.patch` into
`cores/cps1/rtl`, installs the glue, layer 2, the flat host copy (from the tag `v0.3.7`) and the app, checks, lints and commits.

`v0310.sh build` runs the author's helper `build_core.sh`, then `v0310.sh pack` links the app from SDK 0.9.0 (downloaded, sha256 checked) with a `riscv32-unknown-elf-gcc` in the PATH or in
the Docker image `1541u-build:latest`, and writes `~/trx64-artifacts/cps1-<commit>.cor`. Without the helper, the tree's own command makes the bitstream (`cores/cps1/mono/build.sh`):

    cd ~/trx-cps1-0310
    docker run --rm -v "$PWD":/src -w /src vivado-env:2024.1 cores/cps1/mono/build.sh

The build fails when timing is not met.

## Benches
`scripts/s3.sh` (DDR2 bridge and caches), `scripts/s4.sh all` (glue), `sim/padchain` (pads), `app/tests/` (run by `scripts/v0310.sh test`),
`scripts/lint.sh` (the machine with `synth/files.f`). `scripts/s0.sh` and `synth/` also hold the out-of-context synthesis runs.
