#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
mode=${1:-device}
case "$mode" in
  device) sdk=iphoneos; platform=iphoneos; target=arm64-apple-ios16.0; supported=iPhoneOS ;;
  simulator) sdk=iphonesimulator; platform=iphonesimulator; target=arm64-apple-ios16.0-simulator; supported=iPhoneSimulator ;;
  *) echo 'usage: build-standalone.sh [device|simulator]' >&2; exit 2 ;;
esac
if [[ -z ${DEVELOPER_DIR:-} && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"
version=0.4.0
build_number=40
model_profile=${NOUS_MODEL_PROFILE:-standard}
python3 "$root/ios/prepare-model-bundle.py" --profile "$model_profile"
work=$(mktemp -d "${TMPDIR:-/tmp}/nous-cut-standalone.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
app=$work/Payload/NousCut.app
mkdir -p "$app"
optimization=-O
swift_build_flags=(-whole-module-optimization)
mkdir -p "$work/Sources"
cp "$root"/ios/Standalone/*.swift "$work/Sources/"
build_files=("$work"/Sources/*.swift)
if [[ $mode == simulator && -n ${NOUS_CUT_SMOKE_SOURCE:-} ]]; then
  optimization=-Onone
  swift_build_flags=(-whole-module-optimization)
  build_files+=(-D NOUS_CUT_SMOKE "$NOUS_CUT_SMOKE_SOURCE")
fi

sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path)
if [[ $mode == device ]]; then rust_target=aarch64-apple-ios; else rust_target=aarch64-apple-ios-sim; fi
if [[ ${NOUS_SKIP_ENGINE_BUILD:-0} != 1 ]]; then "$root/engine/build-ios.sh" "$mode"; fi
engine_library="$root/engine/target/$rust_target/release/libnous_cut_engine.a"
if [[ ! -s $engine_library ]]; then echo "Missing Concat engine: $engine_library" >&2; exit 1; fi
bridge="$root/ios/ConcatAI"
header="$work/NousCut-Bridging-Header.h"
printf '#include "%s"\n#include "%s"\n' "$bridge/XiaohongshuImport.h" "$root/engine/include/NousCutEngine.h" > "$header"
xcrun --sdk "$sdk" clang -fobjc-arc -target "$target" -isysroot "$sdk_path" \
  "-ffile-prefix-map=$root=/nous-cut" \
  -D NOUS_CUT_STANDALONE -c "$bridge/main.m" -o "$work/xiaohongshu.o"
xcrun --sdk "$sdk" swiftc -swift-version 5 "$optimization" -sdk "$sdk_path" \
  -target "$target" -D NOUS_CONCAT -import-objc-header "$header" \
  -file-prefix-map "$work=/nous-cut/ios/Standalone" \
  -file-prefix-map "$root=/nous-cut" \
  "${swift_build_flags[@]}" \
  "${build_files[@]}" "$work/xiaohongshu.o" "$engine_library" \
  -lc++ -lz -framework CoreML -framework Accelerate -framework Metal \
  -framework VideoToolbox -framework AudioToolbox -framework CoreMedia \
  -framework CoreVideo -framework Security -framework SystemConfiguration \
  -o "$app/NousCut"

esbuild_cmd=(npx --yes esbuild@0.25.12)
if [[ -n ${ESBUILD:-} ]]; then esbuild_cmd=("$ESBUILD"); fi
"${esbuild_cmd[@]}" "$root/ios/Standalone/native-entry.mjs" --bundle --format=iife --target=safari16 \
  --alias:node:crypto="$root/ios/Standalone/browser-crypto.mjs" --outfile="$app/engine.js"

for translations in "$root"/ios/Standalone/Localizations/*.lproj; do
  ditto "$translations" "$app/${translations##*/}"
done

mkdir -p "$app/Fonts"
cp "$root/ios/Standalone/Fonts/NousCutSerif-Regular.ttf" "$root/ios/Standalone/Fonts/OFL-NotoSerifSC.txt" "$app/Fonts/"
ffmpeg -hide_banner -loglevel error -f lavfi -i color=c=black:s=64x64:r=1 -t 301 \
  -c:v libx264 -pix_fmt yuv420p -movflags +faststart "$app/blank.mp4"
mkdir -p "$app/Models" "$app/Licenses"
python3 "$root/ios/prepare-model-bundle.py" --profile "$model_profile" "$app/Models"
cp "$root/engine/models/MI-GAN-LICENSE" "$app/Licenses/"
cp "$root/ios/ThirdPartyNotices.md" "$app/Licenses/Nous-Cut-iOS-Notices.md"
cp "$root/ios/Licenses/"*.txt "$app/Licenses/"
cp "$root/third_party/concat/LICENSE" "$app/Licenses/Concat-AGPL-3.0.txt"
cp "$root/third_party/concat/THIRD_PARTY_NOTICES.md" "$app/Licenses/Concat-Upstream-Notices.md"
cp "$root/third_party/concat/src/patches/whisper-rs-sys/whisper.cpp/LICENSE" "$app/Licenses/whisper.cpp-LICENSE.txt"
cp "$root/third_party/concat/src/crates/concat-speech/assets/beat-this/LICENSE" "$app/Licenses/Beat-This-LICENSE.txt"
cp "$root/third_party/concat/src/crates/concat-speech/assets/deepfilternet3/LICENSE-MIT" "$app/Licenses/DeepFilterNet3-LICENSE-MIT.txt"
cp "$root/third_party/concat/src/crates/concat-vision/models/NOTICE.md" "$app/Licenses/Concat-Cutout-Models-Notice.md"
mkdir -p "$app/Licenses/Concat-Fonts"
cp "$root/third_party/concat/src/crates/concat-text/fonts/"LICENSE* "$app/Licenses/Concat-Fonts/"
cp "$root/third_party/opencut-subtitles/LICENSE" "$app/Licenses/OpenCut-MIT.txt"
cp "$root/third_party/opencut-subtitles/UPSTREAM.md" "$app/Licenses/OpenCut-Source.md"
cp "$root/third_party/openfilm/LICENSE" "$app/Licenses/OpenFilm-MIT.txt"
cp "$root/third_party/openfilm/UPSTREAM.txt" "$app/Licenses/OpenFilm-Source.txt"
cp "$root/engine/vendor/src/ffmpeg-8.1/COPYING.GPLv2" "$app/Licenses/FFmpeg-GPL-2.0.txt"
cp "$root/engine/vendor/src/x264-b35605a/COPYING" "$app/Licenses/x264-GPL-2.0.txt"
cp "$root/engine/vendor/src/libvpx-1.17.0/LICENSE" "$app/Licenses/libvpx-BSD.txt"
cp "$root/engine/vendor/src/libvpx-1.17.0/PATENTS" "$app/Licenses/libvpx-PATENTS.txt"
cp "$root/engine/vendor/src/aom-3.13.1/LICENSE" "$app/Licenses/libaom-BSD.txt"
cp "$root/engine/vendor/src/aom-3.13.1/PATENTS" "$app/Licenses/libaom-PATENTS.txt"

plist=$app/Info.plist
sed -e 's/$(EXECUTABLE_NAME)/NousCut/g' -e 's/$(PRODUCT_BUNDLE_IDENTIFIER)/com.nousquest.concatai.preview/g' \
    -e 's/ConcatSceneDelegate/NousCutSceneDelegate/g' "$root/ios/ConcatAI/Info.plist" > "$plist"
python3 - "$plist" "$version" "$supported" "$build_number" <<'PLIST'
import plistlib, sys
path, version, platform, build_number = sys.argv[1:]
with open(path, 'rb') as file:
    data = plistlib.load(file)
for key in ('ConcatServerURL', 'NSAppTransportSecurity', 'NSLocalNetworkUsageDescription'):
    data.pop(key, None)
data.update(CFBundleShortVersionString=version, CFBundleVersion=build_number,
    CFBundleDevelopmentRegion='en', CFBundleLocalizations=['zh-Hans', 'zh-Hant', 'en', 'ja', 'ko', 'es', 'pt-BR'],
    MinimumOSVersion='16.0', CFBundleSupportedPlatforms=[platform], UIDeviceFamily=[1, 2],
    NSSpeechRecognitionUsageDescription='Nous Cut turns your speech into editing instructions.',
    NSMicrophoneUsageDescription='Nous Cut uses the microphone for voice input.',
    NSPhotoLibraryAddUsageDescription='Nous Cut saves your exports to your photo library.',
    NSPhotoLibraryUsageDescription='Nous Cut accesses your photo library so you can choose photos and videos to edit.')
with open(path, 'wb') as file:
    plistlib.dump(data, file)
PLIST
partial=$work/assets.plist
xcrun --sdk "$sdk" actool "$root/ios/ConcatAI/Assets.xcassets" --compile "$app" --platform "$platform" \
  --minimum-deployment-target 16.0 --target-device iphone --target-device ipad \
  --app-icon AppIcon --output-partial-info-plist "$partial"
python3 - "$plist" "$partial" <<'PLIST'
import plistlib, sys
path, partial = sys.argv[1:]
with open(path, 'rb') as file:
    data = plistlib.load(file)
with open(partial, 'rb') as file:
    data.update(plistlib.load(file))
with open(path, 'wb') as file:
    plistlib.dump(data, file)
PLIST
plutil -lint "$plist"
printf APPL???? > "$app/PkgInfo"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
output_dir="$root/ios/build/$mode"
if [[ $model_profile == full ]]; then output_dir="$output_dir-full-models"; fi
mkdir -p "$output_dir"
rm -rf -- "$output_dir/NousCut.app"
ditto "$app" "$output_dir/NousCut.app"
printf '%s\n' "$output_dir/NousCut.app"
if [[ $mode == device ]]; then
  out="$root/ios/Nous-Cut-$version-ios-arm64.ipa"
  if [[ $model_profile == full ]]; then out="${out%.ipa}-full-models.ipa"; fi
  ditto -c -k --keepParent "$work/Payload" "$work/NousCut.ipa"
  mv "$work/NousCut.ipa" "$out"
  (cd "$root/ios" && shasum -a 256 "${out##*/}" > "${out##*/}.sha256")
  printf '%s\n' "$out"
  printf '%s\n' "$out.sha256"
fi
