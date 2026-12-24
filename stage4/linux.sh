#!/usr/bin/env bash
set -euo pipefail
base=$HOME/s31-audio
linux=$base/linux
src=$linux/linux-7.3.7
drv=$src/drivers/misc
prefix=$HOME/starry-esp32s31/stage3-tools/local/usr
export PATH=$HOME/.cargo/bin:$prefix/bin:$PATH BISON_PKGDATADIR=$prefix/share/bison
export ARCH=riscv CROSS_COMPILE=riscv64-linux-gnu-
mkdir -p "$base/$1" "$linux/ffi"
cp stage4/linux-adapter.rs "$linux/ffi/adapter.rs"
cp "$base/tgoskits/drivers/ax-driver/src/s31_audio/engine.rs" "$linux/ffi/"
cp stage4/linux-pcm.c "$drv/s31pcm.c"
(
cd "$base/tgoskits"
rustc --edition 2024 --crate-type lib --emit=obj -C panic=abort -C opt-level=s -C relocation-model=static --target riscv32imac-unknown-none-elf "$linux/ffi/adapter.rs" -o "$drv/s31engine.o_shipped"
riscv64-linux-gnu-nm -u "$drv/s31engine.o_shipped"
)
grep -q 's31engine' "$drv/Makefile" || echo 'obj-y += s31pcm.o s31engine.o' >> "$drv/Makefile"
grep -q 'bin/s31voice ' "$linux/initramfs.list" || echo "file /bin/s31voice $base/s31voice 0755 0 0" >> "$linux/initramfs.list"
make -s -j5 -C "$src" O="$linux/build" Image > "$base/$1/build.log" 2>&1 || { tail -18 "$base/$1/build.log"; exit 1; }
image=$linux/build/arch/riscv/boot/Image
test "$(stat -c %s "$image")" -le $((0x400000-12))
cp "$image" "$base/$1/Image"
sha256sum "$base/$1/Image"
