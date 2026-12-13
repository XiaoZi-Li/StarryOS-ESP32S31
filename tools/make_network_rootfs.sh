#!/usr/bin/env bash
# Build a private, board-specific rootfs using the module flash image as input.
set -euo pipefail
umask 077
tools=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
image=${1:?usage: make_network_rootfs.sh flash.bin client.pub dropbear_host_key [output.ext2]}
public_key=${2:?supply an SSH client public key}
host_key=${3:?supply a Dropbear Ed25519 host key}
out=${4:-$tools/../out/network.ext2}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
vendor=$tmp/vendor
root=$tmp/root

ssh-keygen -l -f "$public_key" >/dev/null
grep -Eq '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-[^ ]+) ' "$public_key"
test -s "$host_key"
unsquashfs -quiet -o 6356992 -d "$vendor" "$image" \
    bin/busybox lib/libc.so usr/sbin/dropbear usr/bin/iperf3 \
    usr/lib/libiperf.so.0.0.0 lib/libatomic.so.1.2.0
mkdir -p "$root"/{bin,lib,root/.ssh,etc/dropbear,www/cgi-bin}
chmod 755 "$root"/{bin,lib,etc,www,www/cgi-bin}
install -m 600 "$public_key" "$root/root/.ssh/authorized_keys"
install -m 600 "$host_key" "$root/etc/dropbear/dropbear_ed25519_host_key"
printf '/bin/sh\n/bin/ash\n/bin/login-shell\n' > "$root/etc/shells"
printf 'root:x:0:0:root:/root:/bin/login-shell\n' > "$root/etc/passwd"
install -m 755 "$tools/rootfs/login-shell" "$root/bin/login-shell"
install -m 644 "$tools/rootfs/profile" "$root/etc/profile"
install -m 644 "$tools/rootfs/motd" "$root/etc/motd"
install -m 644 "$tools/web/index.html" "$root/www/index.html"
install -m 755 "$tools/web/cgi-bin/status" "$root/www/cgi-bin/status"
chmod 644 "$root/etc/shells" "$root/etc/passwd"
ln -s busybox "$root/bin/httpd"
install -m 755 "$vendor/usr/bin/iperf3" "$root/bin/"
install -m 755 "$vendor/usr/lib/libiperf.so.0.0.0" "$root/lib/libiperf.so.0"
install -m 755 "$vendor/lib/libatomic.so.1.2.0" "$root/lib/libatomic.so.1"
USERLAND="$vendor/lib" bash "$tools/build_smp_stress.sh" "$root/bin/smp_stress"

# The 2044 KiB ext2 slot fits the compressed server. /tmp uses MemoryFs.
gzip -9nc "$vendor/usr/sbin/dropbear" > "$root/bin/dropbear.gz"
cat > "$root/bin/start-services" <<'EOF'
#!/bin/sh
set -e
umask 077
gunzip -c /bin/dropbear.gz > /tmp/dropbear
chmod 700 /tmp/dropbear
httpd -f -p 80 -h /www &
/tmp/dropbear -F -E -s -p 22 -P /tmp/dropbear.pid -r /etc/dropbear/dropbear_ed25519_host_key &
EOF
chmod 755 "$root/bin/start-services"
cp "$vendor/bin/busybox" "$vendor/lib/"
bash "$tools/make_rootfs.sh" "$vendor/lib" "$out" "$root"

# mke2fs -d preserves the build user's uid. Dropbear checks the owner of
# authorized_keys and each directory up to and including the home directory.
for path in /root /root/.ssh /root/.ssh/authorized_keys /etc/dropbear /etc/dropbear/dropbear_ed25519_host_key; do
    printf 'set_inode_field %s uid 0\nset_inode_field %s gid 0\n' "$path" "$path"
done | debugfs -w -f - "$out" >/dev/null
e2fsck -fn "$out" >/dev/null
