#!/usr/bin/env bash
# Convert a private 2044 KiB network rootfs without changing the source.
set -euo pipefail
umask 077
src=$(realpath -- "$1")
dst=$(realpath -m -- "$2")
tools=$(cd "$(dirname "$0")" && pwd)
test -f "$src" && test "$(stat -c %s "$src")" = 2093056 || { echo "expected the 2044 KiB network rootfs" >&2; exit 1; }
if [ -e "$dst" ] || [ -L "$dst" ]; then echo "choose a new output path" >&2; exit 1; fi
mkdir -p "$(dirname "$dst")"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
cp "$src" fs.img
chmod 600 fs.img
debugfs -R 'cat /bin/dropbear.gz' fs.img 2>/dev/null | gzip -dc > dropbear
test -s dropbear
cp "$tools/rootfs/s31-init" init
cp "$tools/web/tgoskits.html" index.html
chmod 644 index.html
cp "$tools/rootfs/s31-hosts" hosts
chmod 755 dropbear init
chmod 644 hosts
e2fsck -fn fs.img >/dev/null
resize2fs fs.img 2172K >/dev/null
debugfs -w -f - fs.img >edit.log 2>&1 <<'EDIT'
rm /bin/dropbear.gz
rm /www/index.html
write index.html /www/index.html
set_inode_field /www/index.html mode 0100644
set_inode_field /www/index.html uid 0
set_inode_field /www/index.html gid 0
rm /bin/start-services
symlink /bin/cmp busybox
symlink /bin/md5sum busybox
symlink /bin/seq busybox
symlink /bin/tr busybox
write dropbear /bin/dropbear
write init /etc/init
write hosts /etc/hosts
set_inode_field /bin/dropbear uid 0
set_inode_field /bin/dropbear gid 0
set_inode_field /bin/dropbear mode 0100755
set_inode_field /etc/init uid 0
set_inode_field /etc/init gid 0
set_inode_field /etc/init mode 0100755
set_inode_field /etc/hosts uid 0
set_inode_field /etc/hosts gid 0
EDIT
for applet in cmp md5sum seq tr; do
    debugfs -R "stat /bin/$applet" fs.img 2>/dev/null | grep 'Fast link dest: "busybox"' >/dev/null
done
for path in /bin/dropbear /etc/init /etc/hosts /www/index.html; do
    debugfs -R "cat $path" fs.img 2>/dev/null | cmp - "$(basename "$path")"
done
for path in /bin/iperf3 /bin/smp_stress /www/cgi-bin/status /root/.ssh/authorized_keys /etc/dropbear/dropbear_ed25519_host_key; do
    debugfs -R "stat $path" fs.img 2>/dev/null | grep 'Type: regular' >/dev/null
done
e2fsck -fn fs.img >/dev/null
test "$(stat -c %s fs.img)" = "$((0x21f000))"
( set -C; cat fs.img > "$dst" )
echo "local network image: $dst (2172 KiB)"
