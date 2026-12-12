#!/usr/bin/env bash
# The platform is in the vendor tree. The patched core is a separate build copy.
set -euo pipefail
base=${S31_DIR:-$HOME/starry-esp32s31}
TC=${RISCV32_MUSL_CROSS:-$base/toolchains/riscv32-linux-musl-cross}/bin/riscv32-linux-musl-
SDK=$base/refs/esp32-s31-linux
SRC=$base/opensbi-build/src
OUT=$base/opensbi-build/out
make -C "$SRC" PLATFORM_DIR="$SDK/opensbi/platform" PLATFORM=esp32s31 \
  O="$OUT" CROSS_COMPILE="$TC" \
  PLATFORM_RISCV_ISA=rv32imac_zicsr2p0_zifencei2p0 \
  PLATFORM_RISCV_ABI=ilp32 \
  ESP32S31_FB_UNCACHED=0 ESP32S31_USB_SERIAL_JTAG_CONSOLE=0
ls -l "$OUT"/platform/esp32s31/firmware/fw_jump.bin
