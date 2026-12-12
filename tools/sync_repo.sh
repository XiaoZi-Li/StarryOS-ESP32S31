#!/usr/bin/env bash
# Refresh the stage-3 overlays in the sibling port repository.
set -euo pipefail
workspace=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
dest=${PORT_DIR:-$workspace/starryos-esp32s31-port}/stage2-riscv32/patches
board=$dest/board-bringup
base=${S31_DIR:-$HOME/starry-esp32s31}
kernel=${STARRYOS_DIR:-$base/StarryOS}
platform=$kernel/patches/axplat-esp32s31
sdk=$base/refs/esp32-s31-linux

write_patch() {
    local output=$1
    shift
    git "$@" > "$output.tmp"
    test -s "$output.tmp" || { echo "Empty patch: $output" >&2; exit 1; }
    mv "$output.tmp" "$output"
}
# Compare the actual build tree against the pinned core, including the
# vendor changes. The external checkout can contain stale debug edits.
write_patch "$board/opensbi-core-smp.patch" -C "$sdk/external/opensbi" \
    --work-tree="$base/opensbi-build/src" diff HEAD -- firmware include lib
write_patch "$board/opensbi-smp.patch" -C "$sdk" diff HEAD -- opensbi/platform/esp32s31/platform.c
cp "$platform/axconfig.toml" "$dest/axplat-esp32s31/"
cp "$platform"/src/{boot,power,irq,time}.rs "$dest/axplat-esp32s31/src/"
cp "$kernel"/kernel/src/{lib,dma,eth}.rs "$board/kernel/src/"
cp "$kernel/Cargo.toml" "$board/starryos/"
cp "$kernel"/src/{main.rs,init-board.sh} "$board/starryos/src/"
wc -l "$board"/opensbi{,-core}-smp.patch
