#!/usr/bin/env bash
# Build the StarryOS kernel flat binary for the ESP32-S31 board.
#
# Requirements (checked by tools/check_env.sh):
#   - Linux / WSL2 with make, gcc, python3
#   - Rust nightly-2026-06-01 with the riscv32imac-unknown-none-elf target
#   - a riscv32-linux-musl cross gcc named "riscv32-linux-musl-gcc"
#     (needed by lwext4_rust/build.rs). Set RISCV32_MUSL_CROSS to its prefix.
#
# Layout expected by this script:
#   $STARRYOS_DIR  upstream StarryOS checkout with patches/esp32s31-port.patch
#                  already applied (default: <repo>/StarryOS)
#
# Output: $STARRYOS_DIR/StarryOS_esp32s31.bin
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STARRYOS_DIR="${STARRYOS_DIR:-$REPO_ROOT/StarryOS}"
PLAT_CONFIG="$STARRYOS_DIR/patches/axplat-esp32s31/axconfig.toml"

# Cross toolchain: a musl-cross-make style install with
#   $RISCV32_MUSL_CROSS/bin/riscv32-linux-musl-gcc
RISCV32_MUSL_CROSS="${RISCV32_MUSL_CROSS:-$HOME/riscv32-linux-musl-cross}"
export PATH="$RISCV32_MUSL_CROSS/bin:$HOME/.cargo/bin:/usr/local/bin:/usr/bin:/bin"

# Upstream pins an older nightly; the riscv32 work uses this one.
export RUSTUP_TOOLCHAIN="${RUSTUP_TOOLCHAIN:-nightly-2026-06-01}"
export RUSTFLAGS="${RUSTFLAGS:--A warnings}"

MEM="${MEM:-14848K}"   # PSRAM available to the kernel (see axconfig.toml)
LTO="${LTO:-y}"
LOG="${LOG:-info}"

if [ ! -f "$PLAT_CONFIG" ]; then
    echo "error: $PLAT_CONFIG not found." >&2
    echo "       Apply patches/esp32s31-port.patch to an upstream checkout first" >&2
    echo "       (see REPRODUCE.md, step 2), or set STARRYOS_DIR." >&2
    exit 1
fi
if ! command -v riscv32-linux-musl-gcc >/dev/null 2>&1; then
    echo "error: riscv32-linux-musl-gcc not found in PATH." >&2
    echo "       Set RISCV32_MUSL_CROSS to the toolchain prefix." >&2
    exit 1
fi
if ! rustup target list --installed --toolchain "$RUSTUP_TOOLCHAIN" 2>/dev/null | grep -q riscv32imac-unknown-none-elf; then
    echo "error: target riscv32imac-unknown-none-elf missing for $RUSTUP_TOOLCHAIN." >&2
    echo "       rustup target add riscv32imac-unknown-none-elf --toolchain $RUSTUP_TOOLCHAIN" >&2
    exit 1
fi

cd "$STARRYOS_DIR"
# APP_FEATURES can be overridden from the environment (e.g. "esp32s31 smp").
APP_FEATURES="${APP_FEATURES:-esp32s31}"
make ARCH=riscv32 \
     MYPLAT=axplat-esp32s31 \
     PLAT_CONFIG="$PLAT_CONFIG" \
     APP_FEATURES="$APP_FEATURES" \
     BUS=mmio \
     DWARF=n \
     MEM="$MEM" \
     LTO="$LTO" \
     LOG="$LOG" \
     build

echo
# The flat binary is named after the checkout directory
# (e.g. StarryOS_esp32s31.bin when the tree is cloned as "StarryOS").
echo "kernel binary:"
ls -l "$STARRYOS_DIR"/*_esp32s31.bin
