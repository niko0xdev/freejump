#!/bin/sh
# Build the pinned TinyASR runtime and stage its offline models in an app bundle.
set -eu

if [ "$#" -ne 3 ]; then
    echo "Usage: sh scripts/build-tinyasr.sh CACHE_DIRECTORY APP_CONTENTS ARCH" >&2
    exit 2
fi
cache=$1
contents=$2
arch=$3
revision=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
upstream=https://github.com/dkaraush/tinyasr.git
models_url="https://raw.githubusercontent.com/dkaraush/tinyasr/$revision/models"
root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)

mkdir -p "$cache" "$contents/Frameworks" "$contents/Resources/TinyASR"
cache=$(CDPATH='' cd -- "$cache" && pwd)
source="$cache/source"
mkdir -p "$source" "$cache/models"
if [ "$(git -C "$source" rev-parse HEAD 2>/dev/null || true)" != "$revision" ]; then
    git -C "$source" init -q
    git -C "$source" config remote.origin.url "$upstream"
    git -C "$source" config remote.origin.promisor true
    git -C "$source" config remote.origin.partialclonefilter blob:none
    git -C "$source" sparse-checkout set --no-cone /Cargo.toml /LICENSE /README.md /src/
    git -C "$source" fetch --depth=1 --filter=blob:none origin "$revision"
    git -C "$source" checkout --quiet --detach "$revision"
fi

install_model() {
    name=$1
    digest=$2
    model="$cache/models/$name"
    if ! printf '%s  %s\n' "$digest" "$model" | shasum -a 256 -c --status 2>/dev/null; then
        curl --fail --silent --show-error --location --retry 3 --max-time 180 \
            --output "$model.gz.part" "$models_url/$name.gz"
        gzip -dc "$model.gz.part" > "$model.part"
        printf '%s  %s\n' "$digest" "$model.part" | shasum -a 256 -c
        mv "$model.part" "$model"
        rm "$model.gz.part"
    fi
    /usr/bin/install -m 644 "$model" "$contents/Resources/TinyASR/$name"
}

install_model en-ru-uk.tzf 78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69
install_model vi.tzf 6c4f2ad58ad6444bae8c636c98d0ed6ef8305f266bac5769d948dcb366ade31f
install_model silero_vad.onnx f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31
install_model tinylid.bin fd4535843d26625a3267b5ca269e145007c62188da718672930bb409653e64bc
/usr/bin/install -m 644 "$source/LICENSE" "$contents/Resources/TinyASR/TinyASR-LICENSE.txt"
/usr/bin/install -m 644 "$root/ThirdParty/Silero-VAD-MIT.txt" "$contents/Resources/TinyASR/Silero-VAD-LICENSE.txt"

build_library() {
    cpu=$1
    target=$2
    output="$cache/libtinyasr-$cpu.dylib"
    MACOSX_DEPLOYMENT_TARGET=14.0 CARGO_TARGET_DIR="$cache/target" \
        cargo build --manifest-path "$source/Cargo.toml" --release --features c-api --target "$target"
    xcrun clang -dynamiclib -target "$cpu-apple-macos14.0" \
        -Wl,-force_load,"$cache/target/$target/release/libtinyasr.a" \
        -Wl,-install_name,@rpath/libtinyasr.dylib \
        -lresolv -liconv -framework Security -framework CoreFoundation -o "$output"
}

library="$contents/Frameworks/libtinyasr.dylib"
case "$arch" in
    arm64)
        build_library arm64 aarch64-apple-darwin
        /usr/bin/install -m 755 "$cache/libtinyasr-arm64.dylib" "$library"
        ;;
    x86_64)
        build_library x86_64 x86_64-apple-darwin
        /usr/bin/install -m 755 "$cache/libtinyasr-x86_64.dylib" "$library"
        ;;
    universal)
        build_library arm64 aarch64-apple-darwin
        build_library x86_64 x86_64-apple-darwin
        /usr/bin/lipo -create "$cache/libtinyasr-arm64.dylib" "$cache/libtinyasr-x86_64.dylib" -output "$library"
        ;;
    *) echo "Unsupported TinyASR architecture '$arch'." >&2; exit 2 ;;
esac
