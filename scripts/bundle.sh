#!/bin/sh
# Compile, assemble, and verify a local macOS bundle containing FreeJump and
# FreeJumpMCP. Does not launch, install, create identities/profiles, or notarize.
set -eu
if [ "$#" -ne 1 ] || [ ! -d "$1" ]; then
    echo "Usage: sh scripts/bundle.sh EXISTING_OUTPUT_DIRECTORY" >&2
    exit 2
fi
root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
out=$(CDPATH='' cd -- "$1" && pwd)
dest="$out/FreeJump.app"
if [ -e "$dest" ] || [ -L "$dest" ]; then
    echo "Refusing to overwrite existing FreeJump.app" >&2
    exit 2
fi
work=$(mktemp -d "$out/.freejump-build.XXXXXX")
trap 'rm -rf -- "$work"' EXIT HUP INT TERM
scratch="$work/swift"
swift build --package-path "$root" --scratch-path "$scratch" --configuration release --product FreeJump
swift build --package-path "$root" --scratch-path "$scratch" --configuration release --product FreeJumpMCP
bin=$(swift build --package-path "$root" --scratch-path "$scratch" -c release --show-bin-path)
temp="$work/FreeJump.app"
mkdir -p "$temp/Contents/MacOS" "$temp/Contents/Resources"
/bin/cp "$root/Resources/Info.plist" "$temp/Contents/Info.plist"
/usr/bin/install -m 755 "$bin/FreeJump" "$temp/Contents/MacOS/FreeJump"
/usr/bin/install -m 755 "$bin/FreeJumpMCP" "$temp/Contents/MacOS/FreeJumpMCP"
/usr/bin/install -m 644 "$root/ThirdParty/Freefall-MIT.txt" "$temp/Contents/Resources/Freefall-MIT.txt"
/usr/bin/install -m 644 "$root/Resources/FreeJump.icns" "$temp/Contents/Resources/FreeJump.icns"
if [ -d "$bin/FreeJump_FreeJumpApp.bundle" ]; then
    /bin/cp -R "$bin/FreeJump_FreeJumpApp.bundle" "$temp/Contents/Resources/FreeJump_FreeJumpApp.bundle"
fi
/usr/bin/plutil -lint "$temp/Contents/Info.plist"

identity=${FREEJUMP_SIGN_IDENTITY:--}
if [ "$identity" = "auto" ]; then
    detected=$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' \
        | head -n 1 || true)
    if [ -n "$detected" ]; then
        identity="$detected"
    else
        identity="-"
    fi
fi

if [ "$identity" = "-" ]; then
    /usr/bin/codesign --force --sign - "$temp/Contents/MacOS/FreeJumpMCP"
    /usr/bin/codesign --force --sign - "$temp"
    echo "Signature: ad hoc (not notarized)"
else
    case "$identity" in
        "Developer ID Application: "*)
            /usr/bin/codesign --force --options runtime --timestamp --sign "$identity" "$temp/Contents/MacOS/FreeJumpMCP"
            /usr/bin/codesign --force --options runtime --timestamp --sign "$identity" "$temp"
            echo "Signature: Developer ID Application (Hardened Runtime, timestamped)"
            ;;
        "Apple Development: "*)
            /usr/bin/codesign --force --sign "$identity" --timestamp=none "$temp/Contents/MacOS/FreeJumpMCP"
            /usr/bin/codesign --force --sign "$identity" --timestamp=none "$temp"
            echo "Signature: Apple Development (not notarized)"
            ;;
        *)
            echo "Provide the label of an existing Apple Development or Developer ID Application identity (or 'auto' / '-')." >&2
            exit 2
            ;;
    esac
fi
/usr/bin/codesign --verify --deep --strict "$temp"
/bin/mv "$temp" "$dest"
printf '%s\n' "$dest"
