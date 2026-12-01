# 安装移动端预览版 · Install the mobile preview

[GitHub Releases](https://github.com/ZFzzz/Nous-Cut/releases/tag/mobile-preview-2026-12-01)

## iOS 0.4.0 · ARM64 · iOS 16+

下载 IPA 的两个分卷和 SHA-256 文件到同一目录。合并后用 Sideloadly 或自己的 iOS 签名流程重签，再装到 iPhone。

Download both IPA parts and the IPA checksum into the same folder. Join the parts, verify the result, then re-sign the IPA with Sideloadly or your iOS signing workflow and install it on an iPhone.

macOS / Linux

~~~sh
cat Nous-Cut-0.4.0-ios-arm64-full-models.ipa.part-aa \
    Nous-Cut-0.4.0-ios-arm64-full-models.ipa.part-ab \
    > Nous-Cut-0.4.0-ios-arm64-full-models.ipa
shasum -a 256 -c Nous-Cut-0.4.0-ios-arm64-full-models.ipa.sha256
~~~

Windows · Command Prompt (cmd.exe)

~~~bat
copy /b Nous-Cut-0.4.0-ios-arm64-full-models.ipa.part-aa+Nous-Cut-0.4.0-ios-arm64-full-models.ipa.part-ab Nous-Cut-0.4.0-ios-arm64-full-models.ipa
certutil -hashfile Nous-Cut-0.4.0-ios-arm64-full-models.ipa SHA256
~~~

Windows 上请将输出与校验文件中的 SHA-256 比对。Compare the Windows output with the SHA-256 value in the checksum file.

## Android 0.1.1 · ARM64 · Android 8+

在 ARM64 手机上打开 APK 安装。需要时在系统提示中为当前来源允许安装。也可以用 Android Platform Tools 安装。

Download and open the APK on an ARM64 device. Allow installation from your chosen source if prompted, or install it with Android Platform Tools.

~~~sh
shasum -a 256 -c Nous-Cut-0.1.1-android-arm64.apk.sha256
adb install -r Nous-Cut-0.1.1-android-arm64.apk
~~~

各端完整包都包含对应的本地模型。对话剪辑需要你配置的模型服务。

Each full installer includes the local models available on its platform. Chat editing connects to a model service you configure.

## Build from source

- [iOS source build](ios-source-build.md)
- [Android source build](android-source-build.md)
- [Build inputs for the full installers](build-assets.md)
