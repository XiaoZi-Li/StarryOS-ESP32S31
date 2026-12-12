#!/usr/bin/env bash
# Build a RAM-only CoreBoard-1 Linux Image for the Ethernet comparison.
# Inputs: pristine Linux 7.3.7, the esp32-s31-linux BSP and extracted vendor
# BusyBox, musl and iperf3. Run under Linux/WSL on a native Linux filesystem.
# From $S31_DIR, extract the module firmware's userland with:
#   unsquashfs -o 6356992 -d stage3-vendor flash.bin bin/busybox lib/libc.so \
#       lib/libatomic.so.1.2.0 usr/bin/iperf3 usr/lib/libiperf.so.0.0.0
# Use a fresh LINUX_BUILD_DIR when changing the kernel release or BSP.
set -euo pipefail
base=${S31_DIR:-$HOME/starry-esp32s31}
linux=${LINUX_SRC:-$base/linux-7.3.7}
sdk=${S31_BSP:-$base/refs/esp32-s31-linux}
vendor=${S31_USERLAND:-$base/stage3-vendor}
work=${LINUX_BUILD_DIR:-$base/stage3-linux}
board=$sdk/br2-external/board/esp32s31
export ARCH=riscv
export CROSS_COMPILE=${CROSS_COMPILE:-riscv64-linux-gnu-}
local_tools=$base/stage3-tools/local/usr
if [[ -x $local_tools/bin/bison ]]; then
    export PATH="$local_tools/bin:$PATH"
    export BISON_PKGDATADIR="$local_tools/share/bison"
fi
mkdir -p "$work"
cd "$work"
work=$PWD
out=$work/build
mkdir -p "$out"

# Mirror the BSP's LINUX_PRE_PATCH_HOOKS. Stage in a separate tree so an
# interrupted patch application never contaminates the clean input tree.
test -f "$linux/Makefile"
src=$work/linux-7.3.7
if [[ ! -d $src ]]; then
    staging=$(mktemp -d "$work/source.XXXXXXXX")
    cp -a --reflink=auto "$linux/." "$staging/"
    cp -a "$sdk"/linux/{arch,drivers,include,Documentation} "$staging/"
    for patch in "$sdk"/linux/patches/*.patch; do
        patch --batch -s -d "$staging" -p1 < "$patch"
    done
    # S41ethernet.sh normally runs ethtool -G eth0 rx 64 tx 64 before
    # link-up. Set the same defaults here to save the ethtool dependency.
    sed -i -E '/^#define DMA_DEFAULT_[RT]X_SIZE[[:space:]]/s/512$/64/' \
        "$staging/drivers/net/ethernet/stmicro/stmmac/common.h"
    mv -T "$staging" "$src"
fi
test "$(grep -Ec '^#define DMA_DEFAULT_[RT]X_SIZE[[:space:]]+64$' \
    "$src/drivers/net/ethernet/stmicro/stmmac/common.h")" -eq 2

cat > init <<'EOF'
#!/bin/sh
export PATH=/bin:/usr/bin
busybox mount -t devtmpfs devtmpfs /dev
busybox mount -t proc proc /proc
busybox mount -t sysfs sysfs /sys
busybox ifconfig lo up
if busybox ifconfig eth0 192.168.1.51 netmask 255.255.255.0 up; then
    busybox ifconfig eth0
    iperf3 -v
    iperf3 -s -4 &
fi
while :; do
    busybox setsid -c /bin/sh -i </dev/ttyS0 >/dev/ttyS0 2>&1
    busybox sleep 1
done
EOF
cat > initramfs.list <<EOF
dir /bin 0755 0 0
dir /lib 0755 0 0
dir /dev 0755 0 0
dir /sys 0755 0 0
dir /proc 0755 0 0
dir /tmp 1777 0 0
dir /usr 0755 0 0
dir /usr/bin 0755 0 0
nod /dev/console 0600 0 0 c 5 1
file /init $work/init 0755 0 0
file /bin/busybox $vendor/bin/busybox 0755 0 0
slink /bin/sh busybox 0777 0 0
file /lib/libc.so $vendor/lib/libc.so 0755 0 0
slink /lib/ld-musl-riscv32-sf.so.1 libc.so 0777 0 0
file /lib/libatomic.so.1 $vendor/lib/libatomic.so.1.2.0 0755 0 0
file /lib/libiperf.so.0 $vendor/usr/lib/libiperf.so.0.0.0 0755 0 0
file /usr/bin/iperf3 $vendor/usr/bin/iperf3 0755 0 0
EOF
for app in cat dmesg free ifconfig ip ls ping ps uname; do
    echo "slink /bin/$app busybox 0777 0 0" >> initramfs.list
done

cat > baseline.fragment <<EOF
CONFIG_CMDLINE="earlycon=sbi console=ttyS0,115200 rdinit=/init"
CONFIG_BLK_DEV_INITRD=y
CONFIG_INITRAMFS_SOURCE="$work/initramfs.list"
CONFIG_RD_GZIP=y
CONFIG_INITRAMFS_COMPRESSION_GZIP=y
CONFIG_BINFMT_SCRIPT=y
CONFIG_DEBUG_INFO_NONE=y
CONFIG_EXTRA_FIRMWARE=""
EOF
# The vendor DTB exposes hart 1 to Linux. The RAM-only root has no disk,
# wireless firmware, USB host, panel, IPv6 clients or routing services.
for option in SMP USB_SUPPORT PHY_ESP32S31_USB I2C NEW_LEDS BLOCK ZRAM SWAP \
    SCSI VFAT_FS EXFAT_FS EXT4_FS NETFILTER WIREGUARD TUN BT WIRELESS WLAN \
    ESP32S31_HOSTED CFG80211 IPV6 IP_MULTICAST WATCHDOG PSTORE \
    DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT; do
    echo "# CONFIG_$option is not set" >> baseline.fragment
done

"$src/scripts/kconfig/merge_config.sh" -m -Q -O "$out" "$board/linux.config" \
    "$board/linux-headless.fragment" "$board/linux-coreboard1.fragment" baseline.fragment
make -s -C "$src" O="$out" olddefconfig
for option in ARCH_RV32I SOC_ESP32S31 ESP32S31_CLIC SERIAL_ESP32 ESP32S31_CACHE \
    STMMAC_ETH DWMAC_ESP32S31 MOTORCOMM_PHY COMMON_CLK_ESP32S31 NVMEM_ESP32S31_EFUSE \
    PINCTRL_ESP32S31 DEVTMPFS INITRAMFS_COMPRESSION_GZIP BUILTIN_DTB BINFMT_SCRIPT; do
    grep -qx "CONFIG_$option=y" "$out/.config" || {
        echo "Missing CONFIG_$option in $out/.config" >&2
        exit 1
    }
done
grep -Fxq 'CONFIG_BUILTIN_DTB_NAME="espressif/esp32s31_coreboard1"' "$out/.config"
make -C "$src" O="$out" -j"${JOBS:-10}" Image
image=$out/arch/riscv/boot/Image
size=$(stat -c %s "$image")
echo "$image: $size bytes"
if ((size > 0x400000 - 12)); then
    echo "Image overlaps the 12-byte loader manifest" >&2
    exit 1
fi
