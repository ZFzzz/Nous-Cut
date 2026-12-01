# Nous Cut

[简体中文](README.md) · [繁體中文](docs/README.zh-Hant.md) · [English](docs/README.en.md) · [日本語](docs/README.ja.md) · [한국어](docs/README.ko.md) · [Español](docs/README.es.md) · [Português (Brasil)](docs/README.pt-BR.md)

**基于 Concat 的开源移动端 AI 视频剪辑器**

Nous Cut 为刚开始剪视频的人设计。你可以导入照片和视频，用日常语言说「把第二段原声关掉，再给口播加字幕」，也可以直接在时间线上拖动、分割和调整素材。对话剪辑和自由剪辑共用同一个工程，AI 生成的试剪由你预览，再决定应用或放弃。

Nous Cut 以 **Concat 的 Rust 剪辑引擎**为底座，沿用它的工程模型、时间线命令、预览和导出能力，在此基础上开发原生 iOS 和 Android 界面，并加入对话剪辑、按需追问、试剪确认和可自定义的模型设置。

## App 截图

| iOS 创作首页 | iOS 对话剪辑 | iOS 自由剪辑 | Android 编辑器 |
| :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/ios-home.png" alt="iOS 创作首页" width="186"> | <img src="docs/screenshots/ios-chat.png" alt="iOS 对话剪辑" width="186"> | <img src="docs/screenshots/ios-timeline.png" alt="iOS 自由剪辑" width="186"> | <img src="docs/screenshots/android-editor.png" alt="Android 编辑器" width="186"> |

截图来自 iOS 和 Android 模拟器，使用自制示例素材。

## 从素材到成片

1. **导入素材。** 从相册选择照片和视频，进入编辑器。掌握剪辑工具前，也可以先在「怎么和 AI 说」里选一条例句。
2. **说出想要的效果。** 在对话剪辑里输入或说出要求。可以先选中一个素材，再说「把这段背景音乐调小一点」。当指令里的人物、镜头或范围不明确时，AI 会请你确认。
3. **预览试剪。** AI 调用真实剪辑工具生成试剪。应用前可以播放检查，也可以放弃本轮结果。应用后仍能切换到自由剪辑继续微调。
4. **保存或导出。** 把工程留在草稿箱随时接着剪，或按客户端提供的分辨率、帧率和格式导出。

## 能剪什么

| 能力 | 可以做什么 |
| --- | --- |
| 多轨剪辑 | 修剪、分割、替换、复制和排序素材，使用变速、倒放、定格以及画中画 |
| 构图与画面 | 调整裁剪、位置、缩放和不透明度，应用滤镜、转场、蒙版和关键帧 |
| 音频 | 提取视频原声到独立音轨，再用于其他素材。通过波形定位内容，调整音量和淡入淡出。引擎也支持人声降噪、节拍检测和人声伴奏分离 |
| 文字与字幕 | 添加文字和自动字幕，调整字幕样式。iOS 支持导入 SRT、ASS 和 WebVTT 字幕 |
| 抠像与修图 | iOS 提供自动抠像、色度抠像、目标点选和画笔修正。支持消除照片中的选定区域，以及在模型可用时做画质增强 |
| 参考视频 | iOS 可分析本地参考视频的镜头、代表帧、画面文字、口播和节拍。识别到可替换的素材槽时，可以用自己的素材试剪 |
| 草稿与导出 | 保存可继续编辑的草稿，支持撤销和重做。iOS 提供视频、GIF 和实况照片导出 |

iOS 和 Android 的工具入口、随包模型和验证范围随版本变化。现有引擎能力与验证结果见 [剪辑能力与大模型 API](docs/concat-capabilities.md)。

## 模型怎么接入

在「模型设置」中填写兼容 Chat Completions 的服务地址和 API Key，再选择支持工具调用的剪辑模型。需要按画面内容定位主体或判断构图时，可以另外配置视觉模型。

原生客户端在设备上处理时间线、素材和导出。对话需要连接你配置的模型服务，相关指令与工程上下文会用于模型请求，视觉分析还可能发送必要的画面帧。自动字幕等本地处理能力取决于对应模型是否已包含在安装包或已安装到设备。

开发者可从 [工具契约](ai/concat-contract.json) 查看请求和参数。iOS 通过 C ABI 调用 Concat，Android 通过 UniFFI 调用 Concat 的移动接口。AI 试剪在独立工程状态中执行，确认后才应用到当前草稿。 [移动引擎集成说明](docs/mobile-engine-integration.md)

## 下载与构建

[下载移动端预览版](https://github.com/ZFzzz/Nous-Cut/releases/tag/mobile-preview-2026-12-01) · [安装、合并与校验步骤](docs/install-preview.md)

| 完整安装包 | 版本 | 下载体积 |
| --- | --- | ---: |
| iOS ARM64 IPA | 0.4.0 · Build 40 | 约 3.00 GB，两个分卷合并后重签安装 |
| Android ARM64 APK | 0.1.1 · Build 2 | 约 1.35 GB，单文件安装 |

两端随完整包分发各自的本地模型。AI 对话使用你配置的模型服务，需要网络连接。App 界面支持简体中文、繁體中文、英语、日语、韩语、西班牙语和巴西葡萄牙语。

| 平台 | 客户端 | 构建与安装 |
| --- | --- | --- |
| iOS 16+ | SwiftUI / UIKit | 使用 Xcode 工具链构建模拟器版或设备 IPA。预览 IPA 可通过 Sideloadly 重签安装。 [iOS 源码构建](docs/ios-source-build.md) |
| Android 8.0+ · ARM64 | Kotlin / Jetpack Compose | 使用 JDK、Android SDK / NDK 和 Rust 构建 APK，可用 adb 安装测试。 [Android 源码构建](docs/android-source-build.md) |

### 开发状态

当前提供移动端预览构建。iOS 已有模拟器和引擎验证记录，真机性能、长任务和部分模型的表现仍在验证。视频内容消除目前按固定区域逐帧修复，移动目标的跨帧一致性仍待完善。参考分析能帮助借鉴镜头和节奏，复杂动效与版式的还原程度取决于原视频和识别结果。 [验证记录与边界](docs/concat-capabilities.md#验证记录与边界)

## 代码入口

| 路径 | 内容 |
| --- | --- |
| [ios/Standalone](ios/Standalone) | iOS 原生编辑器、项目管理、模型设置与媒体处理入口 |
| [third_party/concat/android-native](third_party/concat/android-native) | 基于 Concat Android 客户端适配的 Nous Cut Android |
| [engine](engine) | iOS Rust 引擎桥接、媒体依赖构建和扩展工具 |
| [ai](ai) | 剪辑工具契约、对话执行逻辑和网页预览服务 |
| [third_party/concat](third_party/concat) | 固定版本的 Concat 上游源码和项目适配 |

## 开源许可与致谢

Nous Cut 采用 **AGPL-3.0-or-later** 开源发布。随包的第三方组件、模型权重和字体保留各自的许可证。 [项目许可证](LICENSE) · [Android 发布声明](third_party/concat/android-native/app/src/main/assets/licenses/Nous-Cut-Android.md)

| 项目 | 在 Nous Cut 中的用途 |
| --- | --- |
| [Concat](https://github.com/jub0t/Concat) | 项目底座。使用其 Rust 剪辑引擎和 Android 客户端作为适配基础，固定在 0.2.13 的源码版本。 [上游许可与声明](third_party/concat/THIRD_PARTY_NOTICES.md) |
| [OpenCut](https://github.com/OpenCut-app/OpenCut) | iOS 的 SRT 和 ASS 字幕解析。 [源码出处与版本](third_party/opencut-subtitles/UPSTREAM.md) |
| [OpenFilm](https://github.com/openfilm/openfilm) | iOS 的 WebVTT 字幕处理。 [源码出处与版本](third_party/openfilm/UPSTREAM.txt) |
| FFmpeg、Whisper / whisper.cpp、ONNX Runtime | 媒体处理、语音转写和本地模型推理。 [iOS 第三方许可清单](ios/ThirdPartyNotices.md) · [Android 随包许可](third_party/concat/android-native/app/src/main/assets/licenses) |

参考视频分析、素材审阅和试剪检查的工作流设计参考了 OpenMontage。 [设计与集成记录](docs/openmontage-integration.md)

## 反馈与贡献

报告问题时，请附上 App 版本、设备与系统版本、复现步骤和预期结果。如果问题出在对话剪辑，可以加上当时的指令和试剪表现。隐藏 API Key，并使用可以公开分享的素材。欢迎提交剪辑工具、模型兼容、原生交互和平台构建方面的改进。
