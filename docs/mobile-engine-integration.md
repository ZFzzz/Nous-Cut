# Nous Cut 手机剪辑引擎

采用已经确认的原生 SwiftUI 界面与 Concat AGPL 路线。Concat 固定在
`22dcbdc776e4906d43a343f309c61e09bdf3c239`，完整源码和许可在
`third_party/concat`。`engine` 的 C ABI 直接调用 `concat-api`，所有剪辑命令、
渲染、字幕、模型下载和异步事件均沿用上游。Swift 在后台串行队列调用它。

每次手动操作或 AI 试剪使用同一份完整 Concat document。试剪在独立工程中
执行，预览确认后把该 document 存入草稿。现有草稿版本号、范围约束和冲突
检查继续负责应用试剪，撤销恢复完整 document，避免手动和 AI 覆盖彼此。
耗时任务支持进度和取消，输出完成后才替换素材。iOS 被系统挂起时暂停本地
计算，回到前台后恢复任务状态。

Concat 现有手机桥围绕 Android，iOS 需构建 FFmpeg、ONNX Runtime、Whisper、
Rust 静态库，并连接 Swift 预览与音频。Sideloadly 用于签名安装构建好的 IPA。
没有 iOS SDK 时，构建应明确失败，避免把旧 IPA 作为本次交付。

OpenCut Classic 只引入能补充现有能力的实现，并保留 MIT 版权和固定版本。
首项补充为 SRT/ASS 字幕文件导入。其网页 UI 不进入原生页面。

内容消除使用独立修复引擎。静态图片在 LaMa 模型可用时使用 LaMa，缺少时
使用 MI-GAN；视频使用 MI-GAN 固定选区逐帧处理并保留音频。白色选区代表
需要修复的区域，照片可用画笔选区。`media.cutout` 还支持将灰度选区应用到
静态图片，生成透明 PNG。MI-GAN 代码及官方权重为 MIT，LaMa 模型许可为
Apache 2.0。视频运动跟踪与跨帧一致性仍需专门的视频修复引擎。

0.3.5 在主机和 iPhone 16 Pro 模拟器完成 LaMa 静态图真实推理。原生画笔
选区、预览和确认按钮在模拟器通过，但该选区经完整 AI 会话提交并消除的流程
尚未验证。iOS 18.3 模拟器的 Vision 点选因无法创建推理上下文未完成，macOS
上的 Vision 分割结果不能代表 iPhone。最终 JavaScript 回归逐文件运行 57 项，
全部通过、无跳过。真机点选、性能、内存与更广泛的修复画质仍需验收。

验收要求覆盖正常入口、AI 工具调用、真实预览、取消、撤销、保存恢复和导出。
当前接入与真机验证状态记录在后续验证报告中。
