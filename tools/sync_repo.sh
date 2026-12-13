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
cp "$platform"/src/{boot,power,irq,time,lib,diag}.rs "$dest/axplat-esp32s31/src/"
mkdir -p "$board/kernel/src/syscall/net" "$board/kernel/src/config" "$board/axnet-ng/src/device"
cp "$kernel/kernel/src/config/riscv32.rs" "$board/kernel/src/config/"
mkdir -p "$board/kernel/src/mm" "$board/kernel/src/task" "$board/kernel/src/pseudofs"
cp "$kernel/kernel/src/mm/mod.rs" "$board/kernel/src/mm/"
cp "$kernel/kernel/src/task/user.rs" "$board/kernel/src/task/"
cp "$kernel/kernel/src/pseudofs/proc.rs" "$board/kernel/src/pseudofs/"
mkdir -p "$board/axtask/src/future"
cp "$kernel/patches/axtask/src/future/time.rs" "$board/axtask/src/future/"
cp "$kernel"/kernel/src/{lib,board,dma,eth,ipi_test,net_s31}.rs "$board/kernel/src/"
cp "$kernel/kernel/Cargo.toml" "$board/kernel/"
cp "$kernel/kernel/src/syscall/net/socket.rs" "$board/kernel/src/syscall/net/"
cp "$kernel/patches/axdriver/Cargo.toml" "$board/axdriver/"
cp "$kernel"/patches/axdriver/src/{dummy,prelude}.rs "$board/axdriver/src/"
cp "$kernel"/patches/axnet-ng/src/{lib,consts,tcp,router,listen_table}.rs "$board/axnet-ng/src/"
cp "$kernel/patches/axnet-ng/src/device/ethernet.rs" "$board/axnet-ng/src/device/"
cp "$kernel/Cargo.toml" "$board/starryos/"
mkdir -p "$board/starryos/make"
cp "$kernel/make/config.mk" "$board/starryos/make/"
cp "$kernel"/src/{main.rs,init-board.sh} "$board/starryos/src/"
wc -l "$board"/opensbi{,-core}-smp.patch

# Build the incremental kernel patch from the pinned stage-2 patch, without
# touching the developer's index or picking up unrelated untracked files.
patches=$workspace/StarryOS-ESP32S31/patches
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GIT_INDEX_FILE=$tmp/index
git -C "$kernel" read-tree "$(awk '/^commit:/{print $2}' "$patches/UPSTREAM.txt")"
git -C "$kernel" apply --cached --binary --whitespace=nowarn "$patches/esp32s31-port.patch"
git -C "$kernel" add -N kernel/src/{dma,eth,ipi_test,net_s31}.rs \
    patches/axhal/src/diag.rs patches/axplat-esp32s31/src/diag.rs \
    patches/axcpu/src/diag.rs
write_patch "$patches/esp32s31-stage3.patch" -C "$kernel" diff --binary -- \
    Cargo.toml make/config.mk src/{main.rs,init-board.sh} kernel/Cargo.toml \
    kernel/src/{lib,board,dma,eth,ipi_test,net_s31,config/riscv32,syscall/net/socket,mm/mod,task/user,pseudofs/proc}.rs \
    patches/axplat-esp32s31/{axconfig.toml,src/{boot,power,irq,time,lib,diag}.rs} \
    patches/axcpu/src/{lib,diag,riscv/trap}.rs \
    patches/axdriver/{Cargo.toml,src/{dummy,prelude}.rs} \
    patches/axhal/{Cargo.toml,src/{lib,diag}.rs} \
    patches/axruntime/src/lib.rs \
    patches/axtask/{src/api.rs,src/future/time.rs} \
    patches/axnet-ng/src/{lib,consts,tcp,router,listen_table,device/ethernet}.rs
