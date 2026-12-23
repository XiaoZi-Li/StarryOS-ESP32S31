#!/usr/bin/env bash
# Assemble the deployment payload for the ESP32-S31 loader:
#
#   0x000000  kernel flat binary, padded to 9088 KiB
#   0x8e0000  ext2 root filesystem (0x21F000 = 2172 KiB)
#
# then emit the 12-byte size/CRC32 manifest that the loader reads from
# flash 0x210000 + 0xB00000 - 12 = 0xD0FFF4. The loader reads this fixed
# window instead of the vendor 4 MiB `linux` partition, which is too small
# for the full-featured 32-bit kernel.
#
# Usage: tools/tgoskits_payload.sh <kernel.bin> [rootfs.ext2] [output.bin]
#   rootfs defaults to <repo>/out/tgoskits.ext2
#   output defaults to <repo>/out/tgoskits.bin
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KERNEL="${1:?usage: tgoskits_payload.sh <kernel.bin> [rootfs.ext2] [output.bin]}"
ROOTFS="${2:-$REPO_ROOT/out/tgoskits.ext2}"
OUT="${3:-$REPO_ROOT/out/tgoskits.bin}"
PAD=$((0x8e0000))       # must match rootfs-paddr - 0x50000000 in the kernel
ROOTFS_SIZE=$((0x21f000))

[ -f "$KERNEL" ] || { echo "error: kernel binary not found: $KERNEL" >&2; exit 1; }
[ -f "$ROOTFS" ] || { echo "error: rootfs image not found: $ROOTFS" >&2; exit 1; }

ksize=$(stat -c %s "$KERNEL")
rsize=$(stat -c %s "$ROOTFS")
if [ "$ksize" -gt "$PAD" ]; then
    echo "error: kernel is $ksize bytes, larger than the 9088 KiB slot" >&2
    exit 1
fi
if [ "$rsize" -ne "$ROOTFS_SIZE" ]; then
    echo "error: rootfs is $rsize bytes, expected $ROOTFS_SIZE (0x21f000)" >&2
    exit 1
fi

# Verify the memory footprint as well as the file size before padding.
python3 - "$KERNEL" "$PAD" <<'CHECK'
import struct, sys
with open(sys.argv[1], 'rb') as kernel:
    header = kernel.read(64)
if len(header) != 64 or header[56:60] != b'RSC\x05':
    raise SystemExit("invalid RV32 image header")
size = struct.unpack_from("<Q", header, 16)[0]
if not 64 <= size <= int(sys.argv[2]):
    raise SystemExit("kernel memory footprint overlaps rootfs")
CHECK
umask 077
mkdir -p "$(dirname "$OUT")"
cp "$KERNEL" "$OUT"
truncate -s "$PAD" "$OUT"
cat "$ROOTFS" >> "$OUT"

python3 "$REPO_ROOT/tools/s31_manifest.py" "$OUT" "$OUT.manifest"

echo
echo "payload: $OUT"
ls -l "$OUT" "$OUT.manifest"
echo
echo "flash with:"
echo "  esptool --chip esp32s31 -p COM6 -b 921600 write-flash \\"
echo "    0x210000 $(basename "$OUT") \\"
echo "    0xD0FFF4 $(basename "$OUT").manifest"
