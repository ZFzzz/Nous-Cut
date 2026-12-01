# Nous Cut Android 源码构建

本说明对应 Nous Cut 0.1.1，构建号 2。原生应用位于 `third_party/concat/android-native`。界面采用 Kotlin 和 Jetpack Compose，时间线、预览和导出使用 Concat Rust 引擎。应用标识为 `app.nouscut.editor`，面向 Android 8.0 及以上的 ARM64 设备。

## 构建 ARM64 APK

准备 JDK 17、Android SDK Platform 35、Build Tools 35、NDK `28.2.13676358`、Rustup、Cargo NDK、CMake 和 Python 3。让 `ANDROID_HOME` 指向 Android SDK，并让 `ANDROID_NDK_HOME` 指向对应 NDK。以下命令在源码目录根部运行。

仓库将 FFmpeg 8.1 源码归档放在 `third_party/concat/src/vendor/ffmpeg/src/`。运行前在该目录执行 `tar -xf ffmpeg-8.1.tar.xz`，使构建脚本使用随包附带的版本。然后按 [模型构建资源](build-assets.md) 准备模型权重。

```sh
cd third_party/concat/src
rustup target add aarch64-linux-android
scripts/ffmpeg-mobile.sh aarch64-linux-android
scripts/android-libs.sh aarch64-linux-android
cd ../android-native
./build-rust.sh release aarch64-linux-android
python3 scripts/stage-models.py
./gradlew :app:assembleRelease -PofflineModels=true
```

APK 输出在 `app/build/outputs/apk/release/`。本地预览构建使用 Gradle 的调试证书。手机启用 USB 调试后，可用 `adb install -r app/build/outputs/apk/release/app-release.apk` 安装。

`stage-models.py` 按 `ios/bundled-models.json` 校验并打包六个 Whisper 模型。自动字幕首次使用某个模型时，会从 APK 解包到私有目录。模型权重本身合计约 1.43 GB。只验证剪辑引擎和界面时，可省略模型准备以及 `-PofflineModels=true`。

Concat 的源码和许可位于 `third_party/concat`。Rust、FFmpeg 和原生运行库的构建脚本随源码提供。模型的大小和哈希记录在 `ios/bundled-models.json`，模型许可及依赖声明位于 Android 工程的 `app/src/main/assets/licenses/`。

模型分卷和 APK 附带独立的 SHA-256 校验文件。
