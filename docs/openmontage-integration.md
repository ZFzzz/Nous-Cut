# OpenMontage 能力核对与 Nous Cut 整合设计

核查日期为 2026-11-29。研究版本为 `OpenMontageInc/OpenMontage` 的
`2e003e65fa99a0f329478a2c1cdcf26bc481933a`。README、架构说明、工具注册、
流水线、产物 schema 与关键工具实现共同作为依据。没有运行该仓库的工具或安装其依赖。

## 产品方向

Nous Cut 面向剪辑新手。用户可以说“人物居中”“声音小一点”“把这一段裁成竖屏”，
由系统取得当前素材和播放位置、查看必要的画面信息、调用真实剪辑工具并生成试剪。
只有目标或范围确实有歧义时才追问。用户预览后应用或放弃。

自由剪辑沿用原生 iOS、深黑界面与 PingFang 字体。本轮依据用户提供的
`IMG_2275.PNG` 调整编辑布局。预览、独立播放控制行、固定左侧播放头、可滚动时间线、
连续缩略帧、音频波形和底部工具栏形成一套操作区域。选中素材展示该类型的常用工具，
分类和参数在底部展开，左侧提供返回。采用最新截图的中央播放头。

## 整体能力核对

下表记录实际源码中的能力类别。服务适配器的存在只能证明代码接入方式，账号权限、
模型权重、云端费用和输出效果需要分别验证。上游说明中的工具数量存在不同口径，
本报告按能力核对。

| 能力 | OpenMontage 对应实现 | Nous Cut 当前基础与整合决定 |
| --- | --- | --- |
| 创意 brief、脚本、分镜、素材、剪辑、合成、交付 | `pipeline_defs/`、`schemas/artifacts/` | 采用结构化业务步骤，复用现有任务、追问和试剪生命周期 |
| 素材技术探测与抽帧 | `audio_probe`、`frame_sampler`、`video_analyzer` | 复用 `media.probe`、`media.filmstrip`、`preview.frame` |
| 画面理解、视觉问答、场景描述 | `video_understand`、`visual_qa` | 本轮补通用 `inspect_clip`，读取当前试剪的多时点真实画面，使用用户配置的视觉模型 |
| 素材审阅约束规划 | `source_media_review.schema.json`、`lib/source_media_review.py` | 返回采样时间、技术事实和不确定性，目标依赖画面且缺少视觉信息时追问 |
| 参考视频分析与风格方向 | `video_analysis_brief.schema.json`、参考分析工具 | 已有参考视频与模板路径，保留当前隐藏模板的产品决定，独立核验参考版式保真 |
| 转录、词级时间戳与字幕 | `transcriber`、多家 ASR、`subtitle_gen` | 已有 Whisper 转录、字幕放置、样式与 SRT/ASS/VTT 导入及 SRT/VTT 导出。词级重分段和卡拉 OK 字幕尚未接入 |
| 长视频提炼、播客重制、批量短片 | `clip-factory.yaml`、`podcast-repurpose.yaml` | 需要转录内容与候选片段排名，尚未接入完整自动生产流程 |
| 去停顿、静音标记与静音加速 | `silence_cutter` | 上游用 FFmpeg 静音检测并保留语音边缘，需要按当前音轨、源时间和变速映射移植，尚未新增此专用工具 |
| 人脸跟踪、横转竖构图 | `face_tracker`、`auto_reframe` | 上游标为 experimental，需 MediaPipe/OpenCV，存在居中裁剪回退。当前补画面审阅和现有变换工具的依据，连续主体跟随尚未接入 |
| 素材语义索引、检索与镜头匹配 | `corpus_builder`、`clip_search`、`direct_clip_search` | 需要本地嵌入模型或服务与索引维护，手机端尚未接入 |
| 素材库与公共档案检索 | `stock_sources/`、Pexels/Pixabay 等 | 每个来源需要独立的服务与素材许可处理，当前素材选择继续走用户相册和文件 |
| 裁切、排列、转场、画中画与空间布局 | `video_trimmer`、`video_stitch`、`video_compose` | 使用已有 Concat 文档命令和渲染引擎，当前重点修复原生入口、参数面板和时间线交互 |
| 节拍与配乐蒙太奇 | `bgm_montage_lite` | 已有 Beat This! 与节拍源时间数据，完整按音乐自动选镜、组合和重构流程尚未接入 |
| 多轨混音、ducking、标准化、降噪 | `audio_mixer`、`audio_enhance` | 已有多轨、音量、淡入淡出、DeepFilterNet、Spleeter 与声音效果。自动闪避与响度标准化需专门验证，未作为本轮完成能力 |
| 配音、音色克隆、变声、翻译配音 | 多路 TTS、`localization-dub.yaml` | 已有配音和 Chatterbox 接口，部分推理待验。多厂商云服务和端到端本地化配音尚未接入 |
| AI 音乐与音效生成 | `music_gen`、Suno、ElevenLabs 等适配器 | 依赖专门模型或云服务及配置，尚未新增服务入口 |
| 图片与视频生成 | 图像/视频 provider、ComfyUI、GPU 本地方案 | 属于独立生成服务，需要账号或本地 GPU，尚未接入手机生产链路 |
| 数字人、口型同步、角色动画 | `avatar/`、`character/`、`ink-theater/` | 需专门模型和渲染服务，尚未接入 |
| 3D、图表、代码、数学动画 | Blender、Three.js、SVG、Manim 工具 | 需独立运行时与素材生成流程，尚未接入 |
| 动态排版与合成 | Remotion、HyperFrames/GSAP、FFmpeg | 手机成片继续使用 Concat。接入这些运行时需额外技术适配，并核对各自商用许可 |
| 画质提升、抠图、面部修复、LUT | Real-ESRGAN、rembg、GFPGAN/CodeFormer 等封装 | 已有 Real-ESRGAN、RVM/IS-Net/SlimSAM、LaMa/MI-GAN。rembg 静态图片封装不足以证明发丝级视频抠像提升 |
| 合成前检查与成片检查 | `composition_validator`、`visual_qa`、`final_review.schema.json` | 已有参数、范围和产物应用校验及 `media.quality`，本轮把实际试剪检查状态和警告展示给用户 |
| 任务状态、缓存、恢复和成本管理 | `checkpoint`、`BaseTool` 缓存、`cost_tracker` | 复用现有 revision、快照、隔离试剪、取消和重试，新增可见步骤。未将尚未执行的操作标成完成，未对非幂等编辑盲目续跑 |
| 制作看板与过程回放 | Backlot | 本轮采用业务步骤与当前进度展示。完整阶段看板与历史过程回放尚未接入 |
| 平台输出与交付包 | `media_profiles`、`export_bundle` | 已有分辨率/帧率导出、GIF/实况与字幕分享。多平台批量交付、发布和生产资料打包尚未接入 |

## 本轮新增接口设计

### 画面审阅

`inspect_clip` 接受真实工程中的 `clipId` 和可选问题。服务端根据当前试剪视图及
所选范围校验，读取片段可见时间的多个采样帧。使用时间线 `preview.frame` 时，
变速、倒放、定格、裁剪与叠层均由实际渲染结果表达。返回坐标空间为 `composite`，
采样描述不冒充完整视频理解。重叠遮挡和无视觉模型的情况明确保留不确定性。

普通素材审阅提供技术数据。需要识别人物位置、画面内容或按内容取舍时，使用视觉模型
或用户的明确选择。画面分析不给出可直接当作源图蒙版的坐标。

### 计划和执行

`set_edit_plan` 定义最多六个中文业务步骤，`update_edit_step` 更新执行状态。
简单编辑直接生成试剪，复杂编辑可先列出步骤。每一步的完成状态必须有实际工具成功
执行作为依据。任务 revision 校验沿用现有实现，旧任务缺少步骤字段时仍可打开。
追问、取消、失败与重试分别处理运行中的步骤。

### 试剪检查

现有 `render()` 调用 `media.quality` 的结果随 `trialSummary` 返回，原生预览页
展示中文修改摘要、抽检状态和警告。抽样黑场、缺音轨与尺寸检查只覆盖对应技术项目，
未执行的检查明确显示状态。用户仍通过播放预览判断构图、字幕、抠像边缘和声音效果。

## 验收要求

- 新截图布局在模拟器实际运行，大预览、独立播放行、中央播放头与底部工具栏位置正确。
- 拖动时间线可以定位，放大可到帧，选中后能修剪和长按移动，连续缩略帧与真实音频波形可见。
- 视频、图片、音频、文字各自的常用工具可达，参数取消、重置、应用有效。
- 素材审阅验证有/无视觉模型、过期片段、叠层、倒放和曲线变速，不虚构主体和坐标。
- 计划更新、追问恢复、失败、重试和取消状态正确，工具失败时不提交作品。
- 试剪显示实际修改和抽检结果，应用/放弃仍通过现有快照和冲突校验。
- 增强后的画面保持原音频流、人声缓存和时间映射，两架构静态库均包含最终修复。
- 最终应用、JS bundle、Rust 静态库和源码归档一致，交付可供 Sideloadly 签名的 IPA。

## 移动端适配边界

OpenMontage 的架构由外部编程智能体读取技能与流水线驱动，Python 提供工具和持久化。
它的 Python、FFmpeg、GPU 和 Node 渲染运行时需要分别适配到 Swift、JS、Rust 或后端服务。
本轮工作流增强使用现有原生和 Concat 架构。AGPL 源码交付沿用用户已经接受的方式，
第三方模型、素材来源、Remotion 和云服务许可需逐项核查。

实际实现与验证结果以发布验收记录为准。
