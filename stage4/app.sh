#!/usr/bin/env bash
set -euo pipefail
d=${S31_DIR:-$HOME/s31-audio}
src=${PANEL:-$HOME/s31-20261223/evening/panel.ext2}
cc=${CC:-$HOME/starry-esp32s31/toolchains/riscv32-linux-musl-cross/bin/riscv32-linux-musl-gcc}
musl=${MUSL_SRC:-$HOME/musl-cross-make/musl-1.2.6}
flags=(-Os -march=rv32imac -mabi=ilp32 -fPIE)
"$cc" "${flags[@]}" -c "$musl/crt/Scrt1.c" -o "$d/s31crt.o" -include "$musl/src/include/features.h" -I"$musl/src/internal" -I"$musl/arch/riscv32"
"$cc" "${flags[@]}" -std=c11 -Wall -Wextra -Werror -nostdlib -pie -s -Wl,-z,now,--dynamic-linker=/lib/ld-musl-riscv32-sf.so.1 "$d/s31crt.o" stage4/s31voice.c -L"$HOME/starry-esp32s31/board-userland" -lc -o "$d/s31voice"
cp "$src" "$d/audio.tmp"
debugfs -w -R "write $d/s31voice /bin/s31voice" "$d/audio.tmp"
debugfs -R "dump /bin/s31voice $d/readback" "$d/audio.tmp"
cmp "$d/readback" "$d/s31voice"
e2fsck -fn "$d/audio.tmp" > "$d/e2fsck.log"
mv "$d/audio.tmp" "$d/audio.ext2"
ls -l "$d/s31voice"
