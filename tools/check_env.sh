#!/usr/bin/env bash
# Check the host dependencies needed by this repository.
#
# Usage: tools/check_env.sh [STARRYOS_DIR]
set -u

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STARRYOS_DIR="${1:-${STARRYOS_DIR:-$REPO_ROOT/StarryOS}}"
RUSTUP_TOOLCHAIN="${RUSTUP_TOOLCHAIN:-nightly-2026-06-01}"
RISCV32_MUSL_CROSS="${RISCV32_MUSL_CROSS:-$HOME/riscv32-linux-musl-cross}"

missing=0

check_cmd() {
    local name="$1" hint="$2"
    if command -v "$name" >/dev/null 2>&1; then
        printf '  ok      %-28s %s\n' "$name" "$(command -v "$name")"
    else
        printf '  MISSING %-28s %s\n' "$name" "$hint"
        missing=$((missing + 1))
    fi
}

echo "host tools:"
check_cmd git    "apt install git"
check_cmd make   "apt install build-essential"
check_cmd gcc    "apt install build-essential"
check_cmd python3 "apt install python3"
check_cmd mke2fs  "apt install e2fsprogs"
check_cmd e2fsck  "apt install e2fsprogs"
check_cmd unsquashfs "apt install squashfs-tools"
check_cmd rustup  "https://rustup.rs"
check_cmd cargo   "https://rustup.rs"
check_cmd rust-objcopy "cargo install cargo-binutils"

echo
echo "riscv32 cross gcc ($RISCV32_MUSL_CROSS):"
if [ -x "$RISCV32_MUSL_CROSS/bin/riscv32-linux-musl-gcc" ]; then
    printf '  ok      %s\n' "$("$RISCV32_MUSL_CROSS/bin/riscv32-linux-musl-gcc" -dumpversion 2>/dev/null)"
elif command -v riscv32-linux-musl-gcc >/dev/null 2>&1; then
    printf '  ok      riscv32-linux-musl-gcc in PATH\n'
else
    echo "  MISSING riscv32-linux-musl-gcc (needed by lwext4_rust/build.rs)"
    echo "          build one with musl-cross-make, see REPRODUCE.md step 2,"
    echo "          then set RISCV32_MUSL_CROSS=/path/to/riscv32-linux-musl-cross"
    missing=$((missing + 1))
fi

echo
echo "rust toolchain ($RUSTUP_TOOLCHAIN):"
if rustup toolchain list 2>/dev/null | grep -q "^$RUSTUP_TOOLCHAIN"; then
    printf '  ok      toolchain installed\n'
    if rustup target list --installed --toolchain "$RUSTUP_TOOLCHAIN" 2>/dev/null \
        | grep -q '^riscv32imac-unknown-none-elf$'; then
        printf '  ok      riscv32imac-unknown-none-elf\n'
    else
        echo "  MISSING riscv32imac-unknown-none-elf"
        echo "          rustup target add riscv32imac-unknown-none-elf --toolchain $RUSTUP_TOOLCHAIN"
        missing=$((missing + 1))
    fi
else
    echo "  MISSING toolchain $RUSTUP_TOOLCHAIN"
    echo "          rustup toolchain install $RUSTUP_TOOLCHAIN --profile minimal \\"
    echo "              --component rust-src,llvm-tools"
    missing=$((missing + 1))
fi

echo
echo "patched upstream tree:"
if [ -f "$STARRYOS_DIR/patches/axplat-esp32s31/axconfig.toml" ]; then
    printf '  ok      %s\n' "$STARRYOS_DIR"
elif [ -d "$STARRYOS_DIR/.git" ]; then
    echo "  not patched: $STARRYOS_DIR (run tools/apply_port.sh $STARRYOS_DIR)"
    missing=$((missing + 1))
else
    echo "  missing: $STARRYOS_DIR (run tools/apply_port.sh)"
    missing=$((missing + 1))
fi

echo
if [ "$missing" -eq 0 ]; then
    echo "environment looks good."
else
    echo "$missing check(s) failed."
    exit 1
fi
