# Nous Cut iOS 源码构建

本说明对应 Nous Cut 0.4.0，构建号 40。原生界面使用 Swift，编辑引擎使用固定版本 Concat Rust 源码。大模型通过 JSON 工具契约调用同一编辑引擎。

## 交付内容

仓库包含原生 iOS 客户端、移动引擎、对话工具、固定版本 Concat 源码和字幕组件。媒体依赖源码归档位于 `engine/vendor/src`，Rust 依赖由 `engine/Cargo.lock` 固定，JavaScript 打包使用 esbuild 0.25.12。请在构建前按 [模型构建资源](build-assets.md) 准备模型权重。

标准版随应用包含 MI-GAN、LaMa、ViTMatte、RVM、SlimSAM 和一套多语种 Whisper Base。参考视频的口播分析、去停顿、精彩片段和自动字幕可以共用 Whisper Base。Concat 的内置分割、降噪和节拍模型包含在对应源码目录。`ios/bundled-models.json` 记录两种打包配置的模型文件和校验值。构建时 `ios/prepare-model-bundle.py` 校验并复制所选文件，同时在应用内写入与实际文件一致的模型清单。

图片目标点选在 iOS 17 或更高版本优先使用 Vision 前景实例分割，无法识别时使用随包的 SlimSAM。iOS 16 使用 SlimSAM 点选。可继续点选遗漏部分并用画笔调整，识别效果取决于素材。

## 本次构建环境

| 项目 | 版本 |
| --- | --- |
| 主机架构 | Apple Silicon arm64 |
| Xcode | 16.2 |
| iOS SDK | 18.2 |
| 最低 iOS 版本 | 16.0 |
| Rust / Cargo | 1.100.0 |
| Node.js / npm | 24.19.0 / 11.17.0 |
| CMake | 4.5.0 |
| pkg-config | 3.0.10 |
| 主机 FFmpeg | 8.1 |

需要完整 Xcode、已完成首次启动的开发工具、Rust rustup、Node.js，以及 PATH 中的 CMake、pkg-config、FFmpeg、curl、tar 和 make。主机 FFmpeg 需要 libx264，用来生成应用内占位视频。首次构建会获取 npm 打包工具和 ONNX Runtime 预编译库，需要可用网络。在需要代理的环境中配置 `HTTP_PROXY` 和 `HTTPS_PROXY`。

## 准备工具链

在源码根目录执行以下命令。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"
rustup toolchain install 1.100.0
export RUSTUP_TOOLCHAIN=1.100.0
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
xcrun --sdk iphoneos --show-sdk-path
xcrun --sdk iphonesimulator --show-sdk-path
```

## 构建模拟器应用

```sh
NOUS_BUILD_JOBS=2 bash ios/build-standalone.sh simulator
```

产物位于 `ios/build/simulator/NousCut.app`，适用于 arm64 iOS 模拟器。可先列出设备，再安装到已启动的模拟器。

```sh
xcrun simctl list devices available
xcrun simctl install booted ios/build/simulator/NousCut.app
xcrun simctl launch booted com.nousquest.concatai.preview
```

## 构建设备 IPA

```sh
NOUS_BUILD_JOBS=2 bash ios/build-standalone.sh device
```

设备应用位于 `ios/build/device/NousCut.app`，IPA 位于 `ios/Nous-Cut-0.4.0-ios-arm64.ipa`。构建脚本使用 ad hoc 签名生成供预览的包。通过 Sideloadly 安装时，将 IPA 拖入 Sideloadly 并使用自己的开发签名完成重签和安装。

同一份引擎源码已经成功构建后，可以使用 `NOUS_SKIP_ENGINE_BUILD=1` 复用该目标的 Rust 静态库。修改 Rust、Cargo 依赖或媒体库后应执行完整构建。

### 全模型离线包

从发布页下载并解压全模型构建资源后，可以构建全模型离线包。该配置随应用分发其他 Whisper 版本、Chatterbox、IS-Net、Real-ESRGAN 和 Spleeter。输出位于 `ios/build/device-full-models`，IPA 文件名为 `ios/Nous-Cut-0.4.0-ios-arm64-full-models.ipa`。

```sh
NOUS_MODEL_PROFILE=full NOUS_BUILD_JOBS=2 bash ios/build-standalone.sh device
```

## 固定媒体依赖

| 依赖 | 固定版本 |
| --- | --- |
| Concat | 0.2.13，commit `22dcbdc776e4906d43a343f309c61e09bdf3c239` |
| OpenCut 字幕解析 | commit `cf5e79e919144200294fb9fed22a222592a0aeea` |
| FFmpeg | 8.1 |
| x264 | commit `b35605a` |
| libvpx | 1.17.0 |
| libaom | 3.13.1 |

`engine/build-ios-media.sh` 将源码编译为目标平台的静态库。`engine/build-ios.sh` 在媒体库发生变化后清理 FFmpeg Rust 绑定的旧缓存，再使用锁定依赖构建 `libnous_cut_engine.a`。`ios/build-standalone.sh` 编译 Swift、链接引擎、打包 JavaScript、模型与许可，最后生成应用和 IPA。

## 许可与校验

Concat 和本工程引擎的 AGPL 文本位于 `third_party/concat/LICENSE` 和 `engine/LICENSE`。OpenCut、OpenFilm、FFmpeg、x264、libvpx、libaom、模型及字体许可保留在各自源码目录。应用包的 `Licenses` 和 `Fonts` 目录包含随包分发的许可。

模型分卷和安装包附带独立的 SHA-256 校验文件。本说明提供按固定源码与依赖版本重新构建的过程，编译器、SDK、签名和压缩时间戳会影响最终安装包的字节校验值。
