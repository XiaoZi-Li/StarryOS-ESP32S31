#!/usr/bin/env bash
# Run a guest built from an isolated source tree, never a board image.
set -euo pipefail
board=$(cd "$(dirname "$0")/../.." && pwd)
kernel=$(cd "$1" && pwd)
userland=$(cd "$2" && pwd)
qemu="${QEMU_RISCV32:-qemu-system-riscv32}"
out="$kernel/target/riscv32imac-unknown-none-elf/release"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
umask 077
cd "$kernel"
cargo xtask starry build --preset rv32-virt-check
rust-objcopy --strip-all -O binary "$out/starryos" "$work/virt.bin"
# The only overlay is the deterministic PID 1 script. No keys or host settings.
mkdir -p "$work/overlay/etc"
install -m 755 "$board/tools/qemu-rv32/init" "$work/overlay/etc/init"
bash "$board/tools/make_rootfs.sh" "$userland" "$work/test.ext2" "$work/overlay"
resize2fs "$work/test.ext2" 2172K
e2fsck -fn "$work/test.ext2"
log="$out/virt-acceptance.log"
timeout -k 3 60 "$qemu" -M virt -cpu rv32 -smp 1 -m 32M -nographic \
    -monitor none -serial stdio -no-reboot -bios default -kernel "$work/virt.bin" \
    -device "loader,file=$work/test.ext2,addr=0x80ce0000,force-raw=on" >"$log" 2>&1 || {
        tail -20 "$log"; exit 1
    }
tr -d '\000\r' < "$log" | sed -r 's/\x1b\[[0-9;]*m//g' > "$work/clean"
if grep -Eq 'panicked at|user exception:|SIGILL|SIGSEGV|ARCEOS_PANIC' "$work/clean"; then
    tail -20 "$work/clean"; exit 1
fi
for marker in RV32_USERSHELL_STARTED RV32_FILES_PIPE_EXIT_WAIT_OK RV32_STARRY_DONE; do
    grep -Fx "$marker" "$work/clean"
done
grep -E '^Linux starry .*riscv32' "$work/clean"
printf 'Guest completed; capture at %s\n' "$log"
