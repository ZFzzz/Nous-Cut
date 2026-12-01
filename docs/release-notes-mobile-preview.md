# Nous Cut 移动端开源预览 · Open-source mobile preview

Nous Cut 把对话剪辑和手动时间线放在同一个工程里。可以用自然语言让 AI 修剪素材、调整音量或添加字幕，也可以先预览试剪再应用，接着在时间线上继续调整。

Nous Cut combines chat editing and a manual timeline in one project. Describe changes in everyday language, review the trial edit, and continue on the timeline after applying the result.

| 完整预览包 / Full preview | 版本 / Version | 设备 / Device |
| --- | --- | --- |
| iOS | 0.4.0 · Build 40 | iOS 16+ · ARM64 · 两个 IPA 分卷 / two IPA parts |
| Android | 0.1.1 · Build 2 | Android 8+ · ARM64 · APK |

- **iOS** · 下载两个 IPA 分卷和校验文件，合并后重签安装。Download both IPA parts and the checksum, then join and re-sign the IPA.
- **Android** · 下载 APK 和校验文件。Download the APK and its checksum.
- 安装包包含各端的本地模型。AI 对话需要你配置模型服务。Local models are bundled. Chat editing requires a model provider you configure.
- 从源码构建完整版时，使用对应的模型分卷和校验文件。Use the separate model archive and checksum if building the full app from source.

[安装与校验 / Install and verify](https://github.com/ZFzzz/Nous-Cut/blob/main/docs/install-preview.md) · [源码构建用模型 / Build-time models](https://github.com/ZFzzz/Nous-Cut/blob/main/docs/build-assets.md) · [许可证 / License](https://github.com/ZFzzz/Nous-Cut/blob/main/LICENSE)
