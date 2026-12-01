# Nous Cut

准备 Node.js 22 或以上、FFmpeg 和 ffprobe。FFmpeg 需支持 libx264 和 AAC，智能 HDR 还需 libx265。进入此目录运行：

```sh
node server.mjs
```

打开 `http://127.0.0.1:8771`。手机浏览器需要和电脑连同一个局域网，可运行 `CONCAT_AI_BIND=0.0.0.0 node server.mjs`，再打开终端显示的局域网地址。草稿、素材副本和导出设置自动写入服务所在电脑。Mac 默认保存到 `~/Library/Application Support/Nous Cut/drafts/<端口>/`，可用 `CONCAT_DRAFT_ROOT` 指定其它目录。同一浏览器和地址可在服务重启后继续编辑。API Key 只保存在运行中的服务会话。

右上角输入 Chat Completions 兼容接口的基础地址和 API Key，点击「获取模型」，在下拉框中选择并保存。供应商没有提供模型列表时，也可以手动输入模型 ID。剪辑模型使用工具调用，视觉模型接收参考抽帧。分别使用「测试剪辑」和「测试视觉」检查配置。

使用 DeepSeek 官方接口时，地址填 `https://api.deepseek.com`，填写一把 DeepSeek API Key，获取列表后可将两个模型都选为 `deepseek-flash`。视觉模型可留空，参考视频仍会按检测到的切点拆镜。

首页可发送公开视频链接，也可上传 120 秒以内的参考视频。点镜头卡上的加号填入照片或视频。全部填好后可预览和设置导出。没有参考视频时，通过输入框左侧的加号导入素材，再描述想做的片。

要沿用原工程的文字、动画、特效和配乐，在桌面版 Concat 把照片或视频标记为素材槽，把配乐放在独立音轨，再保存为模板。在 AI 页面点「＋ → 使用模板」，可以手动填槽或发对话指令。服务端校验模型返回的槽位和素材，页面展示对应的槽位、文件名和缩略图，点击「应用替换」后写入工程。成片由桌面版引擎渲染，替换视频仅使用画面。公开视频的上传和链接入口用于分镜试剪。

Mac 默认使用已安装的 Concat 桌面版。也可用 `CONCAT_ENGINE` 指定支持模板和导出的 Concat 可执行文件。

当前对话工具支持选择素材组片、替换镜头、调整其顺序、起点、时长、音量和字幕，设置放大、缩放位置关键帧及画中画，删除镜头，以及选用上传的配乐。每轮有效修改可撤销。

输入框旁的「怎么说」可按效果搜索，查看前后对比和指令示例。可用于当前工程的示例可填入输入框。标为暂未接入的示例用于了解描述方式。

导出支持 480p 至 4K，以及 24、25、30、50、60 和 120 帧/秒。分辨率表示成片的短边，2K 取 1440，原画幅比例保留。帧率转换采用抽帧或重复帧。智能 HDR 使用 HEVC、10-bit、BT.2020 / HLG，根据输入信号使用相应的传递函数进行转换。

AI 超清使用本地 FSRCNN x2 网络处理视频亮度细节，可与 HDR 同用。Mac 上可用 Python 3.10 以上安装运行依赖：

```sh
python3 -m venv "$HOME/Library/Application Support/Nous Cut/enhance-runtime"
"$HOME/Library/Application Support/Nous Cut/enhance-runtime/bin/python" -m pip install numpy onnxruntime
```

可用 `NOUS_CUT_PYTHON` 指定其它 Python 环境。安装后重启服务以启用。模型由 [FSRCNN_Tensorflow](https://github.com/Saafke/FSRCNN_Tensorflow/tree/6a4812c4ef1c4f5947d79beafa32a05a6eb4a94d) 的 Apache-2.0 权重 FSRCNN_x2.pb 转为 ONNX，许可证随模型保存在 models/。
