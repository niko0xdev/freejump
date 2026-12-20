#!/bin/sh
# Build, sign, optionally notarize, and package FreeJump.app into a macOS DMG.
# Supports FREEJUMP_ARCH=arm64|x86_64|universal (defaults to host architecture).
# By default, requires a valid "Developer ID Application: ..." signing identity
# in the macOS Keychain. Pass --allow-adhoc only for local preview DMGs.
set -eu

allow_adhoc=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --allow-adhoc)
            allow_adhoc=1
            shift
            ;;
        --)
            shift
            break
            ;;
        -*)
            echo "Unknown option: $1" >&2
            echo "Usage: sh scripts/release-dmg.sh [--allow-adhoc] [OUTPUT_DIR] [VERSION]" >&2
            exit 2
            ;;
        *)
            break
            ;;
    esac
done

root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
out=${1:-"$root/dist"}
version=${2:-$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$root/Resources/Info.plist")}
arch=${FREEJUMP_ARCH:-$(uname -m)}

identity=${FREEJUMP_SIGN_IDENTITY:-}
if [ -z "$identity" ] || [ "$identity" = "auto" ]; then
    identity=$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' \
        | head -n 1 || true)
fi

if [ -z "$identity" ]; then
    if [ "$allow_adhoc" -eq 1 ]; then
        identity="-"
        echo "Warning: No 'Developer ID Application' identity found; building ad-hoc preview DMG (not notarized)." >&2
    else
        cat >&2 <<'EOF'
Error: No valid "Developer ID Application" signing identity found in Keychain.

To install your Apple Developer ID certificate:
  1. Open Xcode -> Settings -> Accounts -> sign in with your Apple Developer account.
  2. Click "Manage Certificates..." -> "+" -> select "Developer ID Application".
  3. Re-run: sh scripts/release-dmg.sh

(Optional) For notarization, store credentials once with:
  xcrun notarytool store-credentials freejump-notary --apple-id <EMAIL> --team-id <TEAM_ID> --password <APP_PASSWORD>
Then run:
  FREEJUMP_NOTARY_PROFILE=freejump-notary sh scripts/release-dmg.sh

To build a local unnotarized preview DMG without a certificate:
  sh scripts/release-dmg.sh --allow-adhoc
EOF
        exit 2
    fi
fi

mkdir -p "$out"
out=$(CDPATH='' cd -- "$out" && pwd)
work=$(mktemp -d "$out/.freejump-dmg.XXXXXX")
trap 'rm -rf -- "$work"' EXIT HUP INT TERM

stage="$work/stage"
dmg_root="$work/dmg"
mkdir -p "$stage" "$dmg_root"

FREEJUMP_ARCH="$arch" FREEJUMP_SIGN_IDENTITY="$identity" sh "$root/scripts/bundle.sh" "$stage"
codesign --verify --deep --strict --verbose=2 "$stage/FreeJump.app"

/bin/cp -R "$stage/FreeJump.app" "$dmg_root/FreeJump.app"
ln -s /Applications "$dmg_root/Applications"
if [ -f "$root/Resources/FreeJump.icns" ]; then
    /bin/cp "$root/Resources/FreeJump.icns" "$dmg_root/.VolumeIcon.icns"
    if [ -x /usr/bin/SetFile ]; then
        /usr/bin/SetFile -a C "$dmg_root" || true
    fi
fi

dmg_name="FreeJump-${version}-${arch}.dmg"
dmg_path="$out/$dmg_name"
rm -f "$dmg_path"

/usr/bin/hdiutil create \
    -volname "FreeJump $version ($arch)" \
    -srcfolder "$dmg_root" \
    -ov \
    -format UDZO \
    "$dmg_path"

if [ "$identity" != "-" ]; then
    /usr/bin/codesign --force --sign "$identity" --timestamp "$dmg_path"
    /usr/bin/codesign --verify --verbose=2 "$dmg_path"

    if [ -n "${FREEJUMP_NOTARY_PROFILE:-}" ]; then
        xcrun notarytool submit "$dmg_path" --keychain-profile "$FREEJUMP_NOTARY_PROFILE" --wait
        xcrun stapler staple "$dmg_path"
        xcrun stapler validate "$dmg_path"
        echo "Notarized and stapled: $dmg_path"
    else
        echo "Signed with Developer ID (not notarized; set FREEJUMP_NOTARY_PROFILE to notarize)."
    fi
fi

/usr/bin/hdiutil verify "$dmg_path"
(
    cd "$out"
    rm -f SHA256SUMS.txt
    for f in $(ls -1 "FreeJump-${version}-"*.dmg 2>/dev/null | sort); do
        shasum -a 256 "$f" >> SHA256SUMS.txt
    done
)
cat "$out/SHA256SUMS.txt"
printf '%s\n' "$dmg_path"
