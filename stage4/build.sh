#!/usr/bin/env bash
set -euo pipefail
base=${S31_DIR:-$HOME/s31-audio}
tools="$PWD/StarryOS-ESP32S31-publish-1223/tools"
f="$base/$1"
mkdir -p "$f"
export PATH="$HOME/.cargo/bin:$HOME/starry-esp32s31/toolchains/riscv32-linux-musl-cross/bin:$PATH"
export CARGO_PROFILE_RELEASE_OPT_LEVEL=z CARGO_BUILD_JOBS=6 CARGO_NET_OFFLINE=true
unset RUSTFLAGS
cd "$base/tgoskits"
git rev-parse HEAD; date -Is
cargo xtask starry build --preset esp32s31 > "$f/driver.log" 2>&1 || { tail -18 "$f/driver.log"; exit 1; }
o=$PWD/target/riscv32imac-unknown-none-elf/release/starryos
grep 'starry build .* done' "$f/driver.log"
cp "$o" "$f/elf"
rust-objcopy --strip-all -O binary "$o" "$o.bin"
root=${ROOTFS:-$base/audio.ext2}
test -s "$root" || { echo "Run bash stage4/app.sh first" >&2; exit 1; }
sha256sum "$root" | cut -c1-64 > "$f/root.sha"
bash "$tools/tgoskits_payload.sh" "$o.bin" "$root" "$f/tgoskits-m2-payload.bin" > "$f/pack.log"
sha256sum "$f"/*.bin; date -Is
