# Nous Cut × OpenMontage 整合方案

2026 年 11 月 30 日。以 OpenMontage 源码和 Nous Cut 移动端工程为基线。本轮为源码盘点和方案比较。各服务的账户可用性、实际输出效果和真机表现仍待逐项验证。

OpenMontage 的主要资产包括 Python 工具、制作流程 YAML、供智能体阅读的阶段指引、结构化产物、检查点和 Backlot。上游由外部智能体驱动流程。接入 App 时，需要把适合移动端的流程做成能响应追问、继续运行和恢复的应用任务。Nous Cut 已有原生时间线、Concat 剪辑引擎和对话试剪，适合继续承担可编辑作品的保存与提交。

## 可选路线

| 路线 | 做法 | 主要收益 | 代价与适用场景 |
| --- | --- | --- | --- |
| A. 端内移植 | 把参考分析、转写、静音检测、卡点等适用算法移到 Swift/Rust，走 Concat 工程 | 本地操作延迟低，可编辑、可撤销，已有端内模型可复用 | 逐项移植成本高，GPU 生成、素材搜索、动态网页合成仍需要其他执行环境。适合优先做离线剪辑 |
| B. 独立制作后端 | 运行 OpenMontage 及依赖，提供提交任务、事件、取消、恢复、结果下载接口。App 用成片或素材接收结果 | 较快复用完整生产链和更多供应商，后台任务可持续运行 | 需要服务部署、素材传输和运行成本。若只接成片，用户只能对整段再剪。适合快速验证完整生产流程 |
| C. 混合接入，共享 Concat 工程 | 端内处理常用剪辑与可本地完成的分析，服务端运行重任务。用统一的素材清单、转写、镜头范围和编辑计划回写试剪 | 能逐步覆盖完整能力范围，也保留手机端逐项修改、撤销和导出 | 需要实现时间坐标、轨道、素材 ID、工程版本和结果映射。复杂网页动画、3D 等可先作为渲染素材接回 |
| D. 独立桌面工作站 | 在用户的 Mac 或工作站运行 OpenMontage，iPhone 配对后提交任务、查看结果和导入工程素材 | 可复用本地 GPU 和桌面录屏能力，素材可留在自有设备 | 电脑要在线，配对、重连与跨设备文件交付需要维护。适合希望自托管的重度用户 |

推荐 C。B 可作为重任务的首个验证路径，D 可作为相同接口的自托管部署方式。A 中适合手机的工具直接进入 C。以 OpenMontage 全量替换手机编辑器会同时重做时间线交互和工程兼容，且仍需要解决桌面运行时和云模型依赖。

## 能力对照

「已有」表示在当前源码中有对应入口或引擎实现。「部分」表示基础存在，完整工作流仍需接入。「待接」表示本次核查未确认同等能力。引擎方法是否开放给当前模型、是否有手动入口、端上是否已跑通，分别验收。

| 功能 | OpenMontage 源码 | Nous Cut 当前 | 建议接法 |
| --- | --- | --- | --- |
| 素材、草稿和工程 | 项目工作区、素材清单、检查点 | 已有相册和文件导入、素材替换、草稿、多轨工程和编辑历史 | 用 Concat 工程作为编辑主数据，工作流产物通过素材 ID 关联 |
| 参考视频导入 | 本地文件和通用 yt-dlp 下载，含 YouTube 字幕流程 | 部分。原生支持部分抖音和小红书链接的授权、登录、解析流程，整段分享文案提链和真实平台成功率待核实 | 国内链接独立适配，保留授权、登录和用户点解析。分析层统一接收已导入视频 |
| 参考文案和字幕 | YouTube 字幕、Whisper 和其他 ASR 适配器，带时间戳 | 部分。参考路径有画面 OCR，普通编辑有 Whisper | 本地参考视频先抽音再转写，合并画面文字和口播两类结果 |
| 切镜、关键帧、动作和场景 | 场景边界、代表帧、光流粗分类，另有视觉理解和审阅工具 | 部分。参考路径已切镜、抽帧，普通试剪可做多时点视觉检查 | 将真实时间码和帧交给视觉模型做场景标注，记录描述依据。运镜曲线单独估算 |
| 节奏和音乐卡点 | 镜头时长、音频能量，另有卡点蒙太奇工具 | 部分。参考路径有镜头时长，普通编辑有 Beat This! 节拍检测 | 联合分析切点、重拍和口播段落，输出可调整的卡点和叙事段落 |
| 风格、模板与替换 | 参考分析报告、风格描述、制作提案、不同渲染路径 | 部分。原生能推测部分文字样式与照片槽，保留原音并替换素材 | 把有证据的版式、时长、文字和简单转场映射为可编辑模板。复杂动效标注可近似范围 |
| 剪切、拼接、排序、裁剪 | FFmpeg 裁切、拼接、布局、画中画、交叉淡化 | 已有裁剪、分割、排序、替换、复制、删除、画中画、多轨、撤销和重做 | 使用现有文档命令执行 |
| 变速、定格、倒放、关键帧 | 制作流程里的后期处理与编程合成 | 已有常速与曲线变速、定格、倒放、属性和特效关键帧 | 保留原生控制和 AI 共用命令 |
| 构图与跟随 | 人脸跟踪、横转竖、动态裁切，相关工具标为实验性 | 部分。已有适配、填充、变换、构图观察和防抖 | 先适配人物跟随裁切，输出可调整的变换关键帧 |
| 色彩、特效、蒙版和动态排版 | LUT、绿幕处理、Remotion、HyperFrames、FFmpeg | 部分。已有滤镜、调节、转场、调节层、图层、蒙版、文字样式、字幕和自定义字体 | 常用样式用 Concat 参数表达。高级动效输出视频或透明素材，按支持范围拆成可编辑图层 |
| 抠像与内容消除 | 背景移除、绿幕合成 | 已有智能抠像、画笔修正、色度抠像、图片修复及固定选区逐帧视频消除 | 继续用现有引擎。移动目标跟踪、跨帧一致性和发丝边缘由专项样片验收 |
| 超分与人像修复 | Real-ESRGAN、人脸增强、眼部增强、CodeFormer / GFPGAN | 部分。已有图片或视频增强及前后预览，人脸专项修复待接 | 复用端内超分。人像修复先走服务端，回传对比预览 |
| 音频处理 | 多轨混音、音量标准化、自动压低背景音乐、淡入淡出、静音检测 | 部分。已有音轨拆分和波形、人声隔离、降噪、歌声与伴奏分离、节拍、音量和淡入淡出 | 增加自动闪避、响度目标和去停顿，按源时间与变速映射写回 |
| 字幕、翻译、配音与音色 | 多 ASR/TTS、字级字幕、音色转换、多语字幕和配音流程 | 部分。已有自动字幕、字幕样式、SRT/ASS/VTT 导入、SRT/VTT 导出、配音和英文音色克隆接口 | 优先补校对、词级字幕和翻译配音，按语言显示可用音色 |
| 曲库、音效和生成音乐 | 曲库检索、音乐生成、音效生成、配乐匹配 | 部分。已有素材库和音频处理，生成音乐与音效待接 | 接素材搜索、AI 配乐和音效服务，保留来源，支持试听和替换 |
| 长视频转短片、口播、播客 | 精彩片段排名、横转竖、字幕、批量输出、播客重制 | 部分。已有剪辑、字幕和项目导出基础 | 用转写与视觉分析提候选，输出多个独立可编辑草稿 |
| 纪录片、影视预告、脚本、分镜、补空镜 | 选制作流程、研究、脚本、分镜、语义检索、真实素材与生成素材混剪 | 部分。已有计划、素材审阅、试剪和编辑工具，完整制作链和语义索引待接 | 使用结构化分镜与剪辑计划，按镜头把生成或检索的素材接回手机 |
| 图片与视频生成 | 多供应商文生图、图像编辑、文生视频、图生视频、参考视频和本地 GPU 工作流 | 待接 | 统一服务端模型接口，返回可替换素材。配置了对应模型或 GPU 后开放入口 |
| 数字人和口型同步 | 本地和云端数字人、语音驱动、选脸口型同步 | 待接 | 作为独立制作任务，返回可编辑片段和独立音轨 |
| 角色动画、3D、图表和代码动画 | SVG 骨骼和角色动作、Blender、Three.js 场景、Manim、图解、代码渲染 | 待接。已有静态文字与形状等基础 | 服务端或工作站渲染，产物导回。需要逐层编辑的效果另做 Concat 参数映射 |
| 录屏与产品演示 | 桌面录屏、裁剪、软件演示工作流、网页合成 | 待接 | 桌面录屏走工作站。手机方案从导入录屏素材和自动高亮演示步骤做起 |
| 任务进度、追问、成本与质量 | Backlot、事件、检查点、决策记录、供应商选择、费用估计和技术/视觉质检 | 部分。已有追问、选目标、步骤、试剪、取消、应用/放弃、技术抽检 | 在现有「剪辑中」接入真实事件、后台继续、产物版本和恢复。费用和素材上传在对应任务中显示 |
| 导出和交付 | 平台输出配置、导出包和发布记录 | 部分。已有常规视频、GIF、实况和字幕分享相关入口 | 扩展多平台多版本输出、素材清单和导出包，逐格式验证 |

参考分析的具体边界。上游参考分析器有切镜、抽帧和音频能量分析，本地文件分支需要补抽音才能进入它的转写条件。部分字体、转场和音乐风格字段只初始化默认值，视觉模型需要补充证据。短链接适配、字形动效、遮挡层与关键帧反推需独立实现。产品可验收的是可观察结构的匹配、替换素材后的成片和逐项预览。

## 推荐落地顺序

1. **参考分析到可编辑试剪。** 先跑通相册视频，再补国内分享文本导入。统一产出画面文字、口播、切点、重拍、场景、代表帧和替换槽。用户换素材后可预览和应用，在自由剪辑继续修改。
2. **把常用剪辑做成一句话能完成。** 优先做口播去停顿、人物跟随裁切、自动卡点、字幕和长视频切短片。用真实画面、源时间和当前选中范围约束调度，只有结果有明显歧义时才追问。
3. **接完整制作流程。** 先接可生成样片的脚本、分镜、素材搜索、配乐、翻译配音。保留实际调用日志、素材来源、交付预览和逐项应用能力。
4. **扩充重型能力。** 通过同一任务接口接图像视频生成、数字人、3D、动态图形、录屏演示和批量交付。未配置凭证、显存或渲染运行时的功能显示缺少的条件。OpenMontage 源码、权重和第三方服务分别记录许可和分发条件。

### 工程与交互契约

- 简单编辑直接在 Concat 草稿副本上试剪。需要重处理时，任务只接收所需素材和草稿版本。AI 通过结构化参数调用工具。结果包含实际素材 ID、源时间、工程时间、工具状态和产物引用。
- 后端结果先进入试剪。若手动编辑后版本已变化，校验涉及的片段与轨道，再预览可应用部分。用户应用时写入当前工程历史，可撤销。用户取消时保存已完成的中间产物供重试或继续，原工程数据不受试剪任务影响。
- 「剪辑中」据实际任务报告展示分析、出样片、等待用户选择、渲染和完成。已支持持久化恢复的服务端任务在 App 退到后台后继续跑。原生端内任务按 iOS 实际运行约束标明状态。
- 验收使用带已知切点、口播、字幕、节拍、主体和转场的参考视频。分别核对识别时间误差、真实工具调用、编辑差异、声音保留、试剪回放、手动接力、取消与恢复。各云服务用真实账户按功能验收一次，已有通过记录的功能沿用证据。

## 源码索引

- OpenMontage 工作流与智能体契约见上游 `AGENT_GUIDE.md`
- 工具注册与运行状态见上游 `tools/tool_registry.py`
- 参考视频分析器见上游 `tools/analysis/video_analyzer.py`
- 参考分析结构见上游 `schemas/artifacts/video_analysis_brief.schema.json`
- Backlot 任务看板见上游 `backlot/README.md`
- [Nous Cut 引擎能力和验收记录](concat-capabilities.md)
- [Nous Cut 引擎机器契约](../ai/concat-contract.json)
- [Nous Cut 对话剪辑工具](../ai/concat-edit.mjs)
- [Nous Cut 原生参考扫描](../ios/Standalone/LocalRender.swift)
- [Nous Cut 原生参考工程入口](../ios/Standalone/LocalApp.swift)

## 完整清单

### OpenMontage

按指定源码静态盘点，包含 164 个具名工具、17 个素材来源适配器、12 个制作流程，以及 1 个框架冒烟测试流程。工具数包含供应商、模型选择器和不同执行方式。运行时的可用项由依赖、密钥与工具状态决定。

**12 个制作流程**　`animated-explainer`、`animation`、`avatar-spokesperson`、`character-animation`、`cinematic`、`clip-factory`、`documentary-montage`、`hybrid`、`localization-dub`、`podcast-repurpose`、`screen-demo`、`talking-head`。

**17 个素材来源**　`archive_org`、`coverr`、`dareful`、`esa`、`jaxa`、`loc`、`mixkit`、`nara`、`nasa`、`noaa`、`openverse`、`pexels`、`pixabay_video`、`pond5_pd`、`unsplash`、`videvo`、`wikimedia`。

| 源码类别 | 工具数 | 工具名 |
| --- | ---: | --- |
| 分析 | 15 | `audio_energy`、`audio_probe`、`azure_stt`、`composition_validator`、`dashscope_asr`、`face_tracker`、`frame_sampler`、`mistral_stt`、`scene_detect`、`transcriber`、`transcript_fetcher`、`video_analyzer`、`video_downloader`、`video_understand`、`visual_qa` |
| 音频 | 36 | `audio_enhance`、`audio_mixer`、`azure_tts`、`cartesia_tts`、`comfyui_music`、`dashscope_tts`、`doubao_tts`、`elevenlabs_soundtrack`、`elevenlabs_tts`、`fal_elevenlabs_music`、`fal_elevenlabs_tts`、`fish_audio_tts`、`freesound_music`、`gemini_tts`、`google_music`、`google_tts`、`grok_tts`、`heygen_catalog_tts`、`heygen_tts`、`heygen_voice_convert`、`inworld_tts`、`kling_tts`、`mai_tts`、`minicut_music`、`minicut_music_fit`、`minicut_sfx`、`minicut_tts`、`mistral_tts`、`music_gen`、`music_library`、`openai_tts`、`piper_tts`、`pixabay_music`、`realtime_audio`、`suno_music`、`tts_selector` |
| 数字人 | 5 | `heygen_avatar`、`kling_avatar`、`kling_lip_sync`、`lip_sync`、`talking_head` |
| 录屏 | 3 | `cap_recorder`、`screen_capture_selector`、`screen_recorder` |
| 角色动画 | 6 | `character_spec_generator`、`svg_rig_builder`、`pose_library_builder`、`action_timeline_compiler`、`character_rig_renderer`、`character_animation_reviewer` |
| 画质增强 | 7 | `bg_remove`、`color_grade`、`eye_enhance`、`face_enhance`、`face_restore`、`minicut_upscale`、`upscale` |
| 图像、图形和 3D | 40 | `atlas_3d`、`atlas_image`、`atlas_refresh_image`、`bfl_image`、`blender_world`、`bria_fal_image`、`bria_image`、`code_snippet`、`comfyui_image`、`dashscope_image`、`diagram_gen`、`fal_3d`、`flux3_fal_image`、`flux3_replicate_image`、`flux_image`、`gemini_fal_image`、`gemini_replicate_image`、`google_imagen`、`grok_image`、`hunyuan_image`、`ideogram_fal_image`、`ideogram_image`、`image_gen`、`image_selector`、`kling_o3_fal_image`、`kling_official_image`、`local_diffusion`、`mai_image`、`math_animate`、`minicut_image`、`minimax_image`、`openai_fal_image`、`openai_image`、`pexels_image`、`pixabay_image`、`qwen_image_21`、`recraft_image`、`seedream_image`、`threejs_asset_catalog`、`threejs_world` |
| 交付 | 1 | `export_bundle` |
| 字幕 | 1 | `subtitle_gen` |
| 视频 | 50 | `atlas_video`、`auto_reframe`、`bgm_montage_lite`、`clip_search`、`cogvideo_video`、`comfyui_video`、`corpus_builder`、`direct_clip_search`、`flux3_video`、`gemini_omni_fal`、`gemini_omni_video`、`green_screen_composite`、`green_screen_processor`、`grok_video`、`h3_max_video`、`heygen_video`、`higgsfield_video`、`hunyuan_cloud_video`、`hunyuan_video`、`hyperframes_compose`、`jimeng_video`、`kling_o3_fal_video`、`kling_official_video`、`kling_video`、`ltx_api_video`、`ltx_video_local`、`ltx_video_modal`、`minimax_fal_video`、`minimax_video`、`pexels_video`、`pika_video`、`pixabay_video`、`remotion_caption_burn`、`runway_video`、`seedance_ark`、`seedance_replicate`、`seedance_video`、`showcase_card`、`silence_cutter`、`sora_video`、`veo_video`、`video_compose`、`video_selector`、`video_stitch`、`video_trimmer`、`vidu_video`、`wan_atlas_video`、`wan_fal_video`、`wan_replicate_video`、`wan_video` |

### Nous Cut

从引擎契约读取 51 个请求方法和 64 个文档命令。文档命令由 `edit.apply` 执行。AI 桥接层还提供 9 个通用辅助工具，并根据所选素材和任务范围筛选引擎入口。

**51 个请求方法**　`version`、`project.create`、`project.open`、`project.close`、`project.list`、`project.get`、`project.document`、`project.save`、`project.setVideo`、`edit.apply`、`edit.undo`、`edit.redo`、`media.probe`、`media.import`、`catalogue.list`、`template.list`、`template.instantiate`、`template.save`、`export.run`、`export.cancel`、`export.status`、`captions.transcribe`、`captions.place`、`captions.cancel`、`media.filmstrip`、`media.peaks`、`project.cover`、`clips.bounds`、`shapes.list`、`models.list`、`models.download`、`models.delete`、`speech.speak`、`speech.cancel`、`clips.freeze`、`clips.replace`、`clips.reverse`、`clips.useReversed`、`reverse.cancel`、`preview.frame`、`project.prepare`、`media.quality`、`audio.isolate`、`audio.separate`、`audio.beats`、`speech.clone`、`video.enhance`、`video.enhancePreview`、`models.vision`、`media.erase`、`media.cutout`。

**64 个文档命令**　`addMedia`、`removeMedia`、`setMediaPlaceholder`、`fillSlot`、`batch`、`addClip`、`addClipAtFirstFree`、`addClipsInSequence`、`addTextClip`、`addShapeClip`、`placeCaptions`、`setCaptionLook`、`addLayerClip`、`addTransitionClip`、`setClipSpeedCurve`、`setClipKey`、`clearClipKey`、`clearClipKeys`、`setEffectKey`、`clearEffectKey`、`clearEffectKeys`、`setMaskKey`、`clearMaskKey`、`clearMaskKeys`、`setClipCutout`、`setClipStabilize`、`setClipVoice`、`addCutoutStroke`、`moveClips`、`moveClipsToNewTrack`、`trimClip`、`splitClips`、`duplicateClips`、`replaceClipMedia`、`setClipEnhanced`、`freezeFrame`、`mergeClips`、`consolidateClips`、`removeClips`、`updateClip`、`styleTextRange`、`clearTextStyles`、`setClipSpeed`、`setClipTransform`、`frameClip`、`detachAudio`、`reattachAudio`、`addTrack`、`removeTrack`、`setTrackFlag`、`addTimeline`、`removeTimeline`、`setTimelineVideo`、`setTimelineBackground`、`setTimelineLinkage`、`renameTimeline`、`selectTimeline`、`moveTimeline`、`setCover`、`addFont`、`removeFont`、`updateMediaPath`、`setMediaColorRange`、`setMediaBeats`。

**9 个对话辅助工具**　`concat_tools`、`ask_user`、`analyze_visual_target`、`select_visual_target`、`inspect_clip`、`set_edit_plan`、`update_edit_step`、`concat_subtitles_export`、`deliver_generated_files`。
