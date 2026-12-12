#!/usr/bin/env bash
# Build the user-mode SMP test against the board's soft-float musl.
set -euo pipefail
tools=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
base=${S31_DIR:-$HOME/starry-esp32s31}
cc=${RISCV32_MUSL_CROSS:-$base/toolchains/riscv32-linux-musl-cross}/bin/riscv32-linux-musl-gcc
musl=${MUSL_SRC:-$HOME/musl-cross-make/musl-1.2.6}
libdir=${USERLAND:-$base/board-userland}
out=${1:-$tools/../out/smp_stress}
mkdir -p "$(dirname "$out")"
crt=$(mktemp --suffix=.o)
trap 'rm -f "$crt"' EXIT
flags=(-march=rv32imac -mabi=ilp32 -O2 -fPIE)

# The bundled GCC's Scrt1.o uses ilp32d. Rebuild only the entry point and
# use the same libc.so and PT_INTERP path as the root filesystem's BusyBox.
"$cc" "${flags[@]}" -c "$musl/crt/Scrt1.c" -o "$crt" \
    -include "$musl/src/include/features.h" -I"$musl/src/internal" -I"$musl/arch/riscv32"
"$cc" "${flags[@]}" -std=c11 -Wall -Wextra -Werror -pthread -nostdlib -pie -s \
    -Wl,-z,now,--dynamic-linker=/lib/ld-musl-riscv32-sf.so.1 \
    "$crt" "$tools/smp_stress.c" -L"$libdir" -lc -o "$out"
ls -l "$out"
