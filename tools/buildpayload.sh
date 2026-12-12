#!/usr/bin/env bash
# Build the stage-3 payload from the WSL checkout. Override ROOTFS for a new image.
set -euo pipefail
tools=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
base=${S31_DIR:-$HOME/starry-esp32s31}
export STARRYOS_DIR=${STARRYOS_DIR:-$base/StarryOS}
export RISCV32_MUSL_CROSS=${RISCV32_MUSL_CROSS:-$base/toolchains/riscv32-linux-musl-cross}
export APP_FEATURES=${APP_FEATURES:-"esp32s31 smp"}
rootfs=${ROOTFS:-$HOME/repro2/rootfs.ext2}

bash "$tools/build_kernel.sh"
bash "$tools/make_payload.sh" "$STARRYOS_DIR/$(basename "$STARRYOS_DIR")_esp32s31.bin" "$rootfs"
