#!/usr/bin/env bash
# Extract the dynamically linked BusyBox and musl libc from the vendor
# ESP32-S31 Linux image.
#
# The vendor root filesystem is an 8 MiB squashfs stored at flash offset
# 0x610000 (`rootfs` partition of the stock layout). Both work as input:
#   - the vendor release image  (esp32s31-flash.zip -> flash.bin)
#   - a full 16 MiB flash readback of the board
#
# Usage: tools/extract_userland.sh <vendor-image> [output-dir]
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMG="${1:?usage: extract_userland.sh <vendor-image> [output-dir]}"
OUT="${2:-$REPO_ROOT/out/userland}"
OFFSET=6356992          # 0x610000, start of the vendor `rootfs` partition

if [ ! -f "$IMG" ]; then
    echo "error: image not found: $IMG" >&2
    exit 1
fi
if ! command -v unsquashfs >/dev/null 2>&1; then
    echo "error: unsquashfs not found (apt install squashfs-tools)" >&2
    exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "==> extracting bin/busybox and lib/libc.so from offset $OFFSET"
unsquashfs -q -o "$OFFSET" -d "$TMP/rootfs" "$IMG" bin/busybox lib/libc.so

mkdir -p "$OUT"
cp "$TMP/rootfs/bin/busybox" "$OUT/busybox"
cp "$TMP/rootfs/lib/libc.so" "$OUT/libc.so"
chmod 755 "$OUT/busybox" "$OUT/libc.so"

echo
file "$OUT/busybox" "$OUT/libc.so" || true
ls -l "$OUT"
echo
echo "done: userland in $OUT"
