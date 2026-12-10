#!/usr/bin/env bash
# Clone upstream StarryOS at the pinned commit and apply the ESP32-S31 port.
#
# Usage: tools/apply_port.sh [destination]
# Default destination: <repo>/StarryOS (gitignored)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="${1:-$REPO_ROOT/StarryOS}"
UPSTREAM_URL="${UPSTREAM_URL:-https://github.com/Starry-OS/StarryOS.git}"
PATCH="$REPO_ROOT/patches/esp32s31-port.patch"
COMMIT="$(awk '/^commit:/{print $2}' "$REPO_ROOT/patches/UPSTREAM.txt")"

if [ -z "$COMMIT" ]; then
    echo "error: cannot read the pinned commit from patches/UPSTREAM.txt" >&2
    exit 1
fi

if [ -d "$DEST/.git" ]; then
    echo "==> using existing checkout: $DEST"
else
    echo "==> cloning $UPSTREAM_URL into $DEST"
    git clone "$UPSTREAM_URL" "$DEST"
fi

cd "$DEST"

if ! git cat-file -e "$COMMIT^{commit}" 2>/dev/null; then
    echo "==> fetching the pinned commit"
    git fetch origin
fi

echo "==> checking out $COMMIT"
git checkout --quiet "$COMMIT"

if [ -d "$DEST/patches/axplat-esp32s31" ]; then
    echo "==> port patch already applied"
    exit 0
fi

echo "==> applying patches/esp32s31-port.patch"
git apply --binary --check "$PATCH"
git apply --binary "$PATCH"

echo
echo "done: $DEST is at $COMMIT with the ESP32-S31 port applied."
echo "next: tools/build_kernel.sh"
