#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")" && pwd)
mode=${1:-device}
case "$mode" in
  device) sdk=iphoneos; target=aarch64-apple-ios; triple=arm64-apple-ios16.0 ;;
  simulator) sdk=iphonesimulator; target=aarch64-apple-ios-sim; triple=arm64-apple-ios16.0-simulator ;;
  *) echo 'usage: build-ios.sh [device|simulator]' >&2; exit 2 ;;
esac
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"
sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path)
clang=$(xcrun --sdk "$sdk" -f clang)
clangxx=$(xcrun --sdk "$sdk" -f clang++)
"$root/build-ios-media.sh" "$mode"

export SDKROOT="$sdk_path"
export IPHONEOS_DEPLOYMENT_TARGET=16.0
export FFMPEG_DIR="$root/vendor/ffmpeg/$target"
export PKG_CONFIG_ALLOW_CROSS=1
export PKG_CONFIG_PATH="$FFMPEG_DIR/lib/pkgconfig"
export BINDGEN_EXTRA_CLANG_ARGS="-target $triple -isysroot $sdk_path"
export CMAKE_SYSTEM_NAME=iOS
export CMAKE_OSX_SYSROOT="$sdk_path"
export CMAKE_OSX_ARCHITECTURES=arm64
export CMAKE_OSX_DEPLOYMENT_TARGET=16.0
export GGML_NATIVE=OFF
export GGML_OPENMP=OFF
export GGML_METAL=OFF
target_key=${target//-/_}
export "CC_$target_key=$clang"
export "CXX_$target_key=$clangxx"
project_root=$(dirname "$root")
cargo_root=${CARGO_HOME:-$HOME/.cargo}
native_flags="-target $triple -isysroot $sdk_path -ffile-prefix-map=$project_root=/nous-cut -ffile-prefix-map=$cargo_root=/cargo"
export "CFLAGS_$target_key=$native_flags"
export "CXXFLAGS_$target_key=$native_flags"
export "CARGO_TARGET_$(printf '%s' "$target_key" | tr '[:lower:]' '[:upper:]')_LINKER=$clang"
fingerprint=$(shasum -a 256 "$FFMPEG_DIR"/lib/*.a | shasum -a 256 | cut -d ' ' -f 1)
fingerprint_file="$root/target/$target/.media-fingerprint"
if [[ ! -f $fingerprint_file || $(cat "$fingerprint_file") != "$fingerprint" ]]; then
  # ffmpeg-sys embeds the native archives in its rlib. Its upstream build
  # script watches FFMPEG_DIR, but not changes to the archives at that path.
  cargo clean --manifest-path "$root/Cargo.toml" --target "$target" -p ffmpeg-sys-the-third
fi
separator=$'\x1f'
if [[ ! ${CARGO_ENCODED_RUSTFLAGS+x} && -n ${RUSTFLAGS:-} ]]; then
  read -r -a rust_flags <<< "$RUSTFLAGS"
  CARGO_ENCODED_RUSTFLAGS=$(IFS=$separator; printf '%s' "${rust_flags[*]}")
fi
export CARGO_ENCODED_RUSTFLAGS="${CARGO_ENCODED_RUSTFLAGS:+$CARGO_ENCODED_RUSTFLAGS$separator}--remap-path-prefix=$project_root=/nous-cut$separator--remap-path-prefix=$cargo_root=/cargo"
cargo build --locked --manifest-path "$root/Cargo.toml" --target "$target" --release --lib -j "${NOUS_BUILD_JOBS:-8}"
printf '%s\n' "$fingerprint" > "$fingerprint_file"
printf '%s\n' "$root/target/$target/release/libnous_cut_engine.a"
