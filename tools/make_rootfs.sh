#!/usr/bin/env bash
# Build the ext2 root filesystem that the kernel mounts from PSRAM.
#
# The image is exactly 0x1FF000 (2044 KiB) bytes and must stay that size:
# it is linked into the deployment payload at ROOTFS_PADDR = 0x50200000,
# and rootfs-size in patches/axplat-esp32s31/axconfig.toml is fixed.
#
# Usage: tools/make_rootfs.sh [userland-dir] [output-image] [extra-root]
# extra-root can supply board services, tests and their configuration.
#   userland-dir defaults to <repo>/out/userland (see extract_userland.sh)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
USERLAND="${1:-$REPO_ROOT/out/userland}"
OUT="${2:-$REPO_ROOT/out/rootfs.ext2}"
EXTRA_ROOT="${3:-}"
SIZE=$((0x1ff000))
BLOCKS=$((SIZE / 1024))
ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT

if [ ! -x "$USERLAND/busybox" ] || [ ! -f "$USERLAND/libc.so" ]; then
    echo "error: $USERLAND must contain busybox and libc.so" >&2
    echo "       run tools/extract_userland.sh first" >&2
    exit 1
fi

mkdir -p "$ROOT"/{bin,lib,etc,root,tmp,dev,proc,sys,run}
cp "$USERLAND/busybox" "$ROOT/bin/busybox"
chmod 755 "$ROOT/bin/busybox"

# musl's libc.so is also the dynamic loader. Keep the same layout as the
# vendor rootfs: a real libc.so plus the ld-musl-* symlink.
cp "$USERLAND/libc.so" "$ROOT/lib/libc.so"
chmod 755 "$ROOT/lib/libc.so"
ln -sf libc.so "$ROOT/lib/ld-musl-riscv32-sf.so.1"

# BusyBox dispatches on argv[0], so create the usual applet links.
for applet in \
    sh ash ls cat cp mv rm mkdir rmdir ln chmod chown touch stat \
    dd df du free ps kill killall sleep date uname uptime dmesg \
    mount umount mknod sync reboot poweroff halt clear stty tty \
    echo printf test '[' true false env pwd id whoami grep sed awk \
    cut head tail wc sort uniq find xargs tar gzip gunzip hexdump od \
    vi top ping ifconfig ip route netstat nc wget mdev chroot su login; do
    ln -sf busybox "$ROOT/bin/$applet"
done

cat > "$ROOT/etc/passwd" <<'EOF'
root:x:0:0:root:/root:/bin/sh
EOF
cat > "$ROOT/etc/group" <<'EOF'
root:x:0:
EOF
cat > "$ROOT/etc/hostname" <<'EOF'
starry-s31
EOF
cat > "$ROOT/etc/fstab" <<'EOF'
# filesystems are mounted by StarryOS
EOF
cat > "$ROOT/root/.profile" <<'EOF'
export HOME=/root
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
EOF

if [ -n "$EXTRA_ROOT" ]; then
    cp -a "$EXTRA_ROOT/." "$ROOT/"
fi

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
truncate -s "$SIZE" "$OUT"
# Keep the feature set within what lwext4 supports: no journal, no checksums,
# no 64-bit block numbers, no flex_bg, no htree. ext2 keeps the on-disk inode
# layout simple; lwext4 mounts it through the same ext4 driver.
mke2fs -q -F -t ext2 -b 1024 -I 128 -N 256 -O ^resize_inode \
    -d "$ROOT" "$OUT" "$BLOCKS"

e2fsck -fn "$OUT" >/dev/null
echo
echo "rootfs image: $OUT"
ls -l "$OUT"
dumpe2fs -h "$OUT" 2>/dev/null | grep -E 'Block count|Block size|Inode count|Filesystem features'
