# Concat 剪辑能力与大模型 API

基于固定版本 `22dcbdc776e4906d43a343f309c61e09bdf3c239` 的 Concat，Nous Cut
保留上游 40 个请求方法与 64 个文档命令，另补 11 个服务方法。完整机器契约位于
`ai/concat-contract.json`，由 `engine/src/bin/contract.rs` 从实际 Rust 类型生成。
Swift、JavaScript 与大模型应共同使用这份契约。

## 请求方法

### 上游 40 个方法

| 能力 | 方法 |
| --- | --- |
| 版本 | `version` |
| 工程 | `project.create`、`project.open`、`project.close`、`project.list`、`project.get`、`project.document`、`project.save`、`project.setVideo`、`project.cover` |
| 文档编辑与历史 | `edit.apply`、`edit.undo`、`edit.redo` |
| 素材与轨道缩略信息 | `media.probe`、`media.import`、`media.filmstrip`、`media.peaks` |
| 素材处理 | `clips.bounds`、`clips.freeze`、`clips.replace`、`clips.reverse`、`clips.useReversed`、`reverse.cancel` |
| 特效与形状目录 | `catalogue.list`、`shapes.list` |
| 模板 | `template.list`、`template.instantiate`、`template.save` |
| 导出任务 | `export.run`、`export.cancel`、`export.status` |
| 自动字幕 | `captions.transcribe`、`captions.place`、`captions.cancel` |
| 语音模型 | `models.list`、`models.download`、`models.delete` |
| 文字配音 | `speech.speak`、`speech.cancel` |
| 合成预览 | `preview.frame` |

### Nous Cut 补充的 11 个方法

| 方法 | 实现与结果 |
| --- | --- |
| `project.prepare` | 根据当前时间线的文档快照，生成抠像、智能画笔、防抖与人声缓存，返回任务 ID |
| `audio.isolate` | 内置 DeepFilterNet 3 将说话声与噪声分离，返回 `voice.wav` 与 `rest.wav` |
| `audio.separate` | Spleeter 将音乐人声与伴奏分离，首次下载经过校验的模型，返回两条音轨 |
| `audio.beats` | 内置 Beat This! 检测节拍、重拍、速度，返回源文件秒数 |
| `speech.clone` | 调用已安装的 Chatterbox 模型，参考用户录音生成语音 |
| `video.enhance` | Real-ESRGAN 图片或视频增强，支持视频源时间范围 |
| `video.enhancePreview` | 返回增强前后 PNG 与处理耗时估计 |
| `models.vision` | 返回视觉模型文件、大小、许可和下载状态 |
| `media.erase` | 图片在 LaMa 模型可用时使用 LaMa，否则使用 MI-GAN；视频使用 MI-GAN 固定蒙版逐帧消除。支持白色蒙版或归一化画笔，保留视频源音轨 |
| `media.cutout` | 将灰度选区蒙版应用于静态图片的原始 alpha，生成全尺寸透明 PNG；不接受视频 |
| `media.quality` | 对已导出视频抽样，检查较暗画面、音轨与可选的期望尺寸，返回警告 |

除 `models.vision` 返回列表外，补充服务均返回异步任务。任务进度与结束事件使用
`<method>.progress`、`<method>.done` 和 `<method>.failed`。事件被读取后，仍可通过
`export.status` 获取完整 `result` 与 `terminalEvent`。`export.cancel` 可取消这些任务。
`speech.cancel` 也支持补充服务的任务 ID。

## 64 个文档命令

通过 `edit.apply` 传入 `command`，命令以 `op` 区分。文档变更可撤销、重做和保存。
剪辑工具与 AI 使用相同命令入口。

| 分类 | 命令 |
| --- | --- |
| 媒体库与素材属性 | `addMedia`、`removeMedia`、`setMediaPlaceholder`、`fillSlot`、`updateMediaPath`、`setMediaColorRange`、`setMediaBeats` |
| 排列、裁剪与片段 | `addClip`、`addClipAtFirstFree`、`addClipsInSequence`、`moveClips`、`moveClipsToNewTrack`、`trimClip`、`splitClips`、`duplicateClips`、`removeClips`、`replaceClipMedia`、`mergeClips`、`consolidateClips`、`freezeFrame` |
| 画面属性与处理 | `updateClip`、`setClipTransform`、`frameClip`、`setClipEnhanced`、`setClipCutout`、`addCutoutStroke`、`setClipStabilize` |
| 时间与速度 | `setClipSpeed`、`setClipSpeedCurve` |
| 文字、形状、字幕与图层 | `addTextClip`、`addShapeClip`、`addLayerClip`、`addTransitionClip`、`styleTextRange`、`clearTextStyles`、`placeCaptions`、`setCaptionLook` |
| 画面、特效与蒙版关键帧 | `setClipKey`、`clearClipKey`、`clearClipKeys`、`setEffectKey`、`clearEffectKey`、`clearEffectKeys`、`setMaskKey`、`clearMaskKey`、`clearMaskKeys` |
| 音频分离与人声混音 | `detachAudio`、`reattachAudio`、`setClipVoice` |
| 轨道 | `addTrack`、`removeTrack`、`setTrackFlag` |
| 时间线 | `addTimeline`、`removeTimeline`、`setTimelineVideo`、`setTimelineBackground`、`setTimelineLinkage`、`renameTimeline`、`selectTimeline`、`moveTimeline` |
| 封面、字体与批处理 | `setCover`、`addFont`、`removeFont`、`batch` |

滤镜、转场、动画、蒙版、调节和音频滤镜的参数结构在契约的 `ItemPatch`、
`Effect`、`Mask`、`TitleStyle` 等定义中。特效包与可用参数从 `catalogue.list` 读取。
调用方需要依据实际目录校验 package 与参数，避免模型自行编造特效名称。

单素材模式的定格、变速等结构编辑沿用 Concat 时间线联动语义，相关操作可能移动后续素材。
单素材的画质提升限定在当前片段可见的源区间，增强预览也校验源时间。人声隔离、音乐分离与
节拍分析验证输入属于所选素材，按上游接口分析完整源文件，结果通过后续编辑工具应用。

## 文档编辑到真实预览

设置抠像、防抖或人声参数后，调用 `project.prepare` 并等待任务结束，再请求
`preview.frame` 或 `export.run`。预处理针对启动时的文档快照，只写可复用缓存。
调用方需要在预处理完成后检查项目版本，再展示对应编辑结果。

```json
{"method":"project.prepare","path":"/app/projects/example"}
```

```json
{"method":"export.status","job":"nous-1"}
```

成功任务的 `result` 返回 `ready` 与 `cutouts`、`smartStrokes`、`stabilizers`、
`voices` 数量。数量代表该快照需要的缓存集合，包含已经存在的缓存。
`project.prepare` 与独立的人声隔离任务互斥，避免同时写相同人声缓存。
取消任务或关闭引擎会向内部分析服务传递取消请求，完成前不修改工程。

字幕使用显式的 `captions.transcribe`、用户校对、`captions.place` 流程。 支持导入 SRT、ASS、WebVTT，并可按指定轨道导出 SRT 或 WebVTT；导出提示样式、位置、动画不保留。按所选片段限制范围时，跨边界字幕会跳过并提示。字幕重分段、工程格式互通及字幕动效预设尚未实现。

模型统一保存在应用根目录的 `Models`，大小写与 Swift 外壳完全一致。主 API 与补充服务
共享同一个 `AppDirs`。启动时接续旧 `models` 与已有 `Models/Models` 中缺少的缓存文件，
已存在的模型不会被覆盖，冲突的旧文件保留原位。Whisper、配音、视觉模型分别使用
`Models/whisper-models`、`Models/tts-models`、`Models/cutout-models`，MI-GAN 使用
`Models/migan_pipeline_v2.onnx`，LaMa 使用 `Models/lama_fp32.onnx`。当前适配代码没有 `Speech` 或 `WhisperModels` 目录。
原生沙盒曾在通过小写路径访问现有 `Models` 时返回 `File exists`，修复以精确路径消除别名访问。

编辑视图回传 `cutout`、`stabilize`、`voice` 与 `speedCurve`，按相应 `setClip*`
命令的参数结构输出，可原样再次提交。`sourceIn` 与 `sourceEnd` 是当前窗口
开始与结束的源秒数，`reversed` 表示源时间倒向。`timeMap` 的线性映射提供
内容零点的 `sourceIn`、有符号 `speed` 与内容秒偏移 `offset`。关键帧映射提供
片段比例 `at` 与源秒数 `source` 的 `points`，以及相邻点间的 `curves`。
平滑段同时输出 `leave` 与 `arrive` 速度，`speedCurve` 使用上游原始曲线恢复函数。

透明 PNG 预览在 `project.create` 或 `project.setVideo` 的 `video.canvas` 设置
`#00000000`，时间线背景使用 `{"kind":"none"}`。上游颜色背景会展开成 RGB
背景，单独设置透明颜色背景仍会得到实色画布。

## 抠像与画笔语义

- `setClipCutout` 支持自动与自定义模式，`subject` 支持 `auto`、`person`、`object`。
- `feather` 是额外模糊半径占源图宽度的比例，1080 像素宽的图中 `0.01` 表示约 11 像素。AI 工具要求显式传入该字段，默认使用 `0` 保留 RVM 已有的软透明边缘。需要柔化时按源图宽度换算，模型不应为“保留发丝”增加模糊。
- Apple 平台的 RVM 使用 CPU。主机对照发现 CoreML 分区执行同一模型时会保留背景并抠除部分衣物，CPU 对照恢复正确的人物主体。处理版本 `rvm-mobilenetv3-hd-v3` 会使旧人物蒙版重新生成。
- 自定义模式在自动分割底图上按顺序叠加笔画。`brush` 保留画过的区域，`eraser` 去掉画过的区域。
- `smartBrush` 与 `smartEraser` 使用 SlimSAM 读取选中的物体，并沿视频前后帧跟踪区域。必须通过 `project.prepare` 执行区域分析。
- `points` 是源图的 0 到 1 坐标，`size` 是源图宽度的直径比例，`at` 是源文件秒数。智能笔画必须带 `at`。
- 从全空或全满开始手工抠像，可在笔画列表首位放置覆盖全幅的普通 `eraser` 或 `brush`。中心取 `[0.5,0.5]`，直径取 `hypot(1,height/width)+0.01`，随后追加用户笔画。
- 上述全幅笔画仍需要自动底图缓存。改变首笔不会改写其他片段共享的自动分割结果。
- 上次运行崩溃的智能笔画会明确返回失败。重新绘制该笔画后重新处理，避免打开同一草稿反复触发崩溃。

画笔修正蒙版与内容消除蒙版使用不同约定。`media.erase.strokes.radius`
是源画面较短边的半径比例。调用方需要按各自契约换算。

新建 Concat 色度抠像的默认容差为 `0.30`，对应上游强度 `100`，使采样到的背景色完全透明。
已有工程中显式保存的容差继续沿用，旧版 Core Image 路径的默认容差仍为 `0.16`。

## 验证记录与边界

以下记录来自 2026-11-28 的主机引擎运行与 iPhone 16 Pro 模拟器验收。
Swift 原生应用与 Rust 引擎已分别构建模拟器和设备版本，设备 IPA 仍需真机安装验收。

| 能力 | 本轮验证 |
| --- | --- |
| 工程与历史 | C ABI 创建、保存、关闭重开、完整快照恢复、撤销与重做通过 |
| 画面与音轨 | 真实 PNG 预览、文字叠加、视频导出通过，导出音轨经 PCM 能量检查 |
| 语音隔离与节拍 | DeepFilterNet 3 与 Beat This! 真实推理通过，取消和事件读取后的结果查询通过 |
| 音乐分离 | Spleeter 真实人声与伴奏分离通过 |
| 增强 | Real-ESRGAN 图片增强、前后对比与视频增强通过 |
| 内容消除 | 历史 MI-GAN 图片画笔、视频蒙版、源范围与音轨保留通过；0.3.5 的 LaMa 静态图片路径通过主机和 iPhone 16 Pro 模拟器真实推理，真实设备性能与更广泛画质未验收 |
| 静态图片选区抠像 | `media.cutout` 使用真实图片与已有蒙版生成透明 PNG，验证 RGB 和 alpha；选区轮廓决定抠像质量 |
| 字幕 | 已接上游转录与放置服务，本轮未下载 Whisper 模型做真实转录 |
| 声音克隆 | 已编译 Chatterbox 服务与模型检查，本轮未执行 Chatterbox 推理 |
| 抠像模型 | RVM 人物真实图片推理与试剪通过，高清细化限制在 1920 长边与 2073600 像素内，头发仍有背景残留；IS-Net 与 SlimSAM 本轮未追加真实推理验收 |
| 缓存预处理 | 24、30000/1001、60 fps 真实短片逐帧蒙版、缓存复用、缺帧重建、PNG 预览与视频导出通过；防抖、人声与智能区域复用、文档及撤销记录保持通过 |
| 画笔与状态回传 | 横竖幅全空/全满首笔、实际透明 PNG alpha、cutout/voice/stabilize/speedCurve 往返保持文档一致通过 |
| 模型目录 | 预置 MI-GAN 后重复打开与 `models.list`、视觉目录读取通过，旧目录改名与嵌套缓存合并回归通过 |
| 原生首页与相册 | 深石墨色创作按钮、照片视频混选、重复选择 X2、序号与底部已选条通过 |
| 原生编辑与预览 | 多轨时间线、素材名称、文字编辑后实际入画、预览播放到结束、左缘返回通过；0.3.2 将全部工具替换为底部分层工具栏，两种模式素材从左侧开始显示 |
| 原生音量 | 界面设为 25.22% 后真实渲染音轨幅度比例为 0.252010，约 -11.9716 dB |
| 原生抠像交互 | 色度透明棋盘预览、取消恢复原画面、应用返回编辑页通过，黑底 PNG 与 MP4 对应像素一致；0.3.5 模拟器画笔选区、红色预览与确认按钮通过，尚未覆盖该选区经完整 AI 会话提交和消除 |
| 原生目标点选 | macOS Vision 在两张真实图片上完成分割；iOS 18.3 模拟器 Vision 返回无法创建推理上下文，自动点选未完成，界面可提示失败并改用画笔。iPhone 真机点选尚未验收 |
| 原生草稿 | 长按多选、软删除与最近删除恢复通过，测试草稿保留可恢复 |
| 原生模型入口 | Whisper 与系统 Phone voice 列表正常，缺少字幕模型时提示下载并可进入模型管理 |
| 正常路由回归 | 历史 35 项 JavaScript 与真实 C ABI 集成回归通过；0.3.5 最终 JavaScript 回归逐文件运行 57 项，全部通过、无跳过，覆盖任务去重、删除恢复、试剪和撤销等行为 |

主机通过用户配置的 DeepSeek 服务运行 12 项真实模型评测，覆盖所选片段音量、指定镜头静音、源区间裁剪、相对分割、变速、复制、组合编辑、不透明度、追问、缺少视觉信息时追问、引擎失败和人物抠像，全部通过。成功编辑均生成真实试剪视频。
0.3.3 使用同一千问兼容接口与 `deepseek-v4.1-flash-1017` 追加四项真实抠像试剪。默认、保留发丝、零羽化均使用 `feather=0`，源图 1 像素羽化按 720 像素源宽计算。新增真实权重像素回归在修复前因主体误删失败，修复后通过，并检查旧蒙版重建与合成预览。工具调用与主体像素回归通过，发丝处仍可见部分背景残留。
原生模拟器交互使用隔离草稿和受控相册、模型列表边界，未使用用户密钥。Whisper、Chatterbox、IS-Net 与 SlimSAM
模型的逐项推理与下载流程尚需验收。自动字幕入口已验证缺少模型时的引导。

0.3.5 的验收详情见 `ios/build/qa/0.3.5-release/report.md`、`ios/build/qa/native-target-2026-11-28/README.md` 和 `ios/build/qa/engine-chain-upgrade-2026-11-28/report.md`。

MI-GAN 视频消除采用固定源坐标选区逐帧修复，结果返回 `temporalConsistency=false`。
高质量运动跟踪与跨帧一致性需要专门视频修复引擎继续补齐。
本地长期后台持续剪辑尚未实现，任务执行仍受 iOS 后台时间限制。参考模板保留版式的编辑
继续使用原有路径，尚未全部迁移 Concat。VP9 alpha 编码器已编译，透明视频的实际 alpha
输出尚未逐像素验收。真机性能、相册权限与语音输入仍需在设备上验收。
Concat 当前 flattener 对嵌套时间线保留了待实现说明。完整 API 覆盖仍需与每个原生页面的入口、
交互和导出分别验收。

## 生成契约与验证

契约发布时先写临时文件并成功解析，再原子替换正式文件，避免正在运行的调用方读取空文件。

```sh
PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH" \
PKG_CONFIG_PATH=/opt/homebrew/opt/ffmpeg/lib/pkgconfig \
cargo run --manifest-path engine/Cargo.toml --bin contract > /tmp/nous-concat-contract.json
```

解析成功后发布正式契约。

```sh
python3 - <<'PY'
import json
import os
from pathlib import Path
source = Path('/tmp/nous-concat-contract.json')
json.loads(source.read_text())
target = Path('ai/concat-contract.json')
temporary = target.with_suffix('.json.tmp')
temporary.write_bytes(source.read_bytes())
os.replace(temporary, target)
PY
```

```sh
PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH" \
PKG_CONFIG_PATH=/opt/homebrew/opt/ffmpeg/lib/pkgconfig \
cargo test --manifest-path engine/Cargo.toml
```

MI-GAN 推理测试需要设置 `NOUS_MIGAN_MODEL`，指向实际的
`migan_pipeline_v2.onnx`。其余未安装模型的请求返回结构化错误或模型下载进度。
