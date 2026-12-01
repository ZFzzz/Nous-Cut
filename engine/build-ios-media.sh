#!/usr/bin/env bash
set -euo pipefail
mode=${1:-device}
case "$mode" in
  device) sdk=iphoneos; triple=arm64-apple-ios16.0; rust=aarch64-apple-ios ;;
  simulator) sdk=iphonesimulator; triple=arm64-apple-ios16.0-simulator; rust=aarch64-apple-ios-sim ;;
  *) echo 'usage: build-ios-media.sh [device|simulator]' >&2; exit 2 ;;
esac
root=$(cd "$(dirname "$0")" && pwd)
prefix=$root/vendor/ffmpeg/$rust
work=$root/vendor/src
mkdir -p "$prefix" "$work"
sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path)
cc=$(xcrun --sdk "$sdk" -f clang)
ar=$(xcrun --sdk "$sdk" -f ar)
ranlib=$(xcrun --sdk "$sdk" -f ranlib)
jobs=${NOUS_BUILD_JOBS:-8}
project_root=$(dirname "$root")
source_map="-ffile-prefix-map=$project_root=/nous-cut"
fetch() {
  local url=$1 archive=$2
  if [[ ! -s $archive ]]; then curl -fL --retry 3 --connect-timeout 20 "$url" -o "$archive.partial"; mv "$archive.partial" "$archive"; fi
}
redact_config_path() {
  python3 - "$1" "$project_root" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
path.write_bytes(path.read_bytes().replace(sys.argv[2].encode(), b'/nous-cut'))
PY
}
# This exact x264 revision is also used by the local desktop FFmpeg.
if [[ ! -f $prefix/lib/libx264.a ]]; then
  fetch https://code.videolan.org/videolan/x264/-/archive/b35605a/x264-b35605a.tar.bz2 "$work/x264-b35605a.tar.bz2"
  if [[ ! -d $work/x264-b35605a ]]; then tar -xf "$work/x264-b35605a.tar.bz2" -C "$work"; fi
  build=$work/build-x264-$rust
  mkdir -p "$build"
  (cd "$build"; CC="$cc -target $triple -isysroot $sdk_path" AR="$ar" RANLIB="$ranlib" \
    "$work/x264-b35605a/configure" --prefix="$prefix" --host=aarch64-apple-darwin --sysroot="$sdk_path" \
    --enable-static --disable-cli --disable-asm --enable-pic; make -j"$jobs"; make install)
fi
if [[ ! -s $prefix/lib/libvpx.a || ! -f $prefix/.nous-libvpx-v2 ]]; then
  fetch https://github.com/webmproject/libvpx/archive/refs/tags/v1.17.0.tar.gz "$work/libvpx-1.17.0.tar.gz"
  if [[ ! -d $work/libvpx-1.17.0 ]]; then tar -xf "$work/libvpx-1.17.0.tar.gz" -C "$work"; fi
  build=$work/build-libvpx-$rust
  mkdir -p "$build"
  (cd "$build"; CC="$cc" CXX="$(xcrun --sdk "$sdk" -f clang++)" AR="$ar" \
    LDFLAGS="-target $triple -isysroot $sdk_path" \
    "$work/libvpx-1.17.0/configure" --prefix="$prefix" --target=generic-gnu \
    --extra-cflags="-target $triple -isysroot $sdk_path" \
    --extra-cxxflags="-target $triple -isysroot $sdk_path" \
    --enable-pic --enable-static --disable-shared --enable-vp9-highbitdepth \
    --disable-examples --disable-tools --disable-docs --disable-unit-tests; \
    redact_config_path vpx_config.c; \
    make -j"$jobs"; make install)
  touch "$prefix/.nous-libvpx-v2"
fi
if [[ ! -s $prefix/lib/libaom.a ]]; then
  fetch https://aomedia.googlesource.com/aom/+archive/refs/tags/v3.13.1.tar.gz "$work/aom-3.13.1.tar.gz"
  if [[ ! -d $work/aom-3.13.1 ]]; then mkdir -p "$work/aom-3.13.1"; tar -xf "$work/aom-3.13.1.tar.gz" -C "$work/aom-3.13.1"; fi
  build=$work/build-aom-$rust
  cmake -S "$work/aom-3.13.1" -B "$build" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdk_path" -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 -DCMAKE_C_COMPILER="$cc" \
    -DCMAKE_CXX_COMPILER="$(xcrun --sdk "$sdk" -f clang++)" \
    -DCMAKE_C_FLAGS="-target $triple" -DCMAKE_CXX_FLAGS="-target $triple" \
    -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DBUILD_SHARED_LIBS=OFF -DAOM_TARGET_CPU=generic -DENABLE_DOCS=OFF \
    -DENABLE_EXAMPLES=OFF -DENABLE_TOOLS=OFF -DENABLE_TESTS=OFF
  cmake --build "$build" -j "$jobs"
  cmake --install "$build"
fi
if [[ ! -f $prefix/.nous-media-v3 ]]; then
  fetch https://ffmpeg.org/releases/ffmpeg-8.1.tar.xz "$work/ffmpeg-8.1.tar.xz"
  if [[ ! -d $work/ffmpeg-8.1 ]]; then tar -xf "$work/ffmpeg-8.1.tar.xz" -C "$work"; fi
  build=$work/build-ffmpeg-$rust
  mkdir -p "$build"
  (cd "$build"; PKG_CONFIG_PATH="$prefix/lib/pkgconfig" "$work/ffmpeg-8.1/configure" \
    --prefix="$prefix" --target-os=darwin --arch=aarch64 --cpu=armv8-a --enable-cross-compile \
    --cc="$cc" --cxx="$(xcrun --sdk "$sdk" -f clang++)" --ar="$ar" --ranlib="$ranlib" \
    --sysroot="$sdk_path" --extra-cflags="-target $triple -I$prefix/include $source_map" \
    --extra-ldflags="-target $triple -L$prefix/lib" --enable-static --disable-shared --enable-pic \
    --disable-programs --disable-doc --disable-debug --disable-autodetect --disable-network \
    --disable-iconv --disable-bzlib --disable-lzma --disable-sdl2 --disable-xlib \
    --enable-zlib --enable-videotoolbox --enable-audiotoolbox --enable-gpl --enable-libx264 \
    --enable-libvpx --enable-libaom; \
    redact_config_path config.h; \
    make -j"$jobs"; make install)
  for library in avcodec avformat avfilter avutil swscale swresample x264 vpx aom; do
    test -s "$prefix/lib/lib$library.a"
  done
  touch "$prefix/.nous-media-v3"
fi
printf '%s\n' "$prefix"
