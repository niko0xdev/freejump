#!/bin/sh
# One-line installer for FreeJump (macOS 14+, Apple Silicon & Intel).
# Downloads the signed & notarized DMG from GitHub Releases and verifies SHA-256 BEFORE mounting.
set -eu

REPO="niko0xdev/freejump"
VERSION="${FREEJUMP_VERSION:-latest}"
ARCH="$(uname -m)"
case "$ARCH" in
    arm64|x86_64) ;;
    *)
        echo "Unsupported architecture: $ARCH" >&2
        exit 1
        ;;
esac

if [ "$VERSION" = "latest" ]; then
    BASE_URL="https://github.com/${REPO}/releases/latest/download"
    VERSION="$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" | sed -n 's/.*"tag_name": *"v\([^"]*\)".*/\1/p' | head -n 1)"
    if [ -z "$VERSION" ]; then
        echo "Could not resolve latest FreeJump version." >&2
        exit 1
    fi
else
    VERSION="${VERSION#v}"
    BASE_URL="https://github.com/${REPO}/releases/download/v${VERSION}"
fi

DMG="FreeJump-${VERSION}-${ARCH}.dmg"
TMPDIR_WORK="$(cd "$(mktemp -d /tmp/freejump-install.XXXXXX)" && pwd -P)"
MOUNT_DIR="$TMPDIR_WORK/mnt"
cleanup() {
    if mount | grep -q "on $MOUNT_DIR "; then
        hdiutil detach "$MOUNT_DIR" -quiet || true
    fi
    rm -rf "$TMPDIR_WORK"
}
trap cleanup EXIT HUP INT TERM

echo "Downloading FreeJump ${VERSION} (${ARCH})..."
curl -fL --progress-bar "${BASE_URL}/${DMG}" -o "${TMPDIR_WORK}/${DMG}"
curl -fsSL "${BASE_URL}/SHA256SUMS.txt" -o "${TMPDIR_WORK}/SHA256SUMS.txt"

echo "Verifying SHA-256 checksum..."
(
    cd "$TMPDIR_WORK"
    EXPECTED="$(grep "  ${DMG}\$" SHA256SUMS.txt || grep " ${DMG}\$" SHA256SUMS.txt || true)"
    if [ -z "$EXPECTED" ]; then
        echo "Checksum entry missing for ${DMG}!" >&2
        exit 1
    fi
    echo "$EXPECTED" | shasum -a 256 -c -
)

mkdir -p "$MOUNT_DIR"
hdiutil attach "${TMPDIR_WORK}/${DMG}" -nobrowse -readonly -mountpoint "$MOUNT_DIR" -quiet

DEST="/Applications"
if [ ! -w "$DEST" ]; then
    DEST="$HOME/Applications"
    mkdir -p "$DEST"
fi

echo "Installing FreeJump.app to ${DEST}..."
rm -rf "${DEST}/FreeJump.app"
/usr/bin/ditto "${MOUNT_DIR}/FreeJump.app" "${DEST}/FreeJump.app"
echo "Installed FreeJump ${VERSION} to ${DEST}/FreeJump.app"
echo "Launch with: open -a FreeJump"
