import SwiftUI

enum ConcatToolUI {
    static let names: [String:String] = [
        "addMedia":"添加媒体","removeMedia":"移除媒体","setMediaPlaceholder":"素材占位","fillSlot":"填充素材","batch":"组合编辑",
        "addClip":"添加片段","addClipAtFirstFree":"添加到空闲轨道","addClipsInSequence":"顺序添加素材","addTextClip":"添加文字","addShapeClip":"添加图形",
        "placeCaptions":"导入字幕","setCaptionLook":"字幕样式","addLayerClip":"添加特效层","addTransitionClip":"添加转场","setClipSpeedCurve":"曲线变速",
        "setClipKey":"添加关键帧","clearClipKey":"删除关键帧","clearClipKeys":"清除属性动画","setEffectKey":"特效关键帧","clearEffectKey":"删除特效关键帧","clearEffectKeys":"清除特效动画",
        "setMaskKey":"蒙版关键帧","clearMaskKey":"删除蒙版关键帧","clearMaskKeys":"清除蒙版动画","setClipCutout":"智能抠像","setClipStabilize":"视频防抖","setClipVoice":"人声处理","addCutoutStroke":"画笔精修",
        "moveClips":"移动片段","moveClipsToNewTrack":"移到新轨道","trimClip":"调整片段边缘","splitClips":"分割片段","duplicateClips":"复制片段","replaceClipMedia":"替换媒体",
        "setClipEnhanced":"画质增强","freezeFrame":"定格画面","mergeClips":"合并片段","consolidateClips":"整合片段","removeClips":"删除片段","updateClip":"片段详细属性",
        "styleTextRange":"局部文字样式","clearTextStyles":"清除文字样式","setClipSpeed":"匀速变速","setClipTransform":"位置与变换","frameClip":"画面适配","detachAudio":"分离原声","reattachAudio":"还原原声",
        "addTrack":"添加轨道","removeTrack":"删除轨道","setTrackFlag":"轨道状态","addTimeline":"添加时间线","removeTimeline":"删除时间线","setTimelineVideo":"画幅与帧率","setTimelineBackground":"画布背景",
        "setTimelineLinkage":"片段联动","renameTimeline":"重命名时间线","selectTimeline":"切换时间线","moveTimeline":"时间线排序","setCover":"作品封面","addFont":"添加字体","removeFont":"移除字体",
        "updateMediaPath":"重新链接媒体","setMediaColorRange":"媒体色彩范围","setMediaBeats":"音乐节拍",
        "captions.transcribe":"识别自动字幕","captions.place":"应用识别字幕","speech.speak":"文字配音","clips.reverse":"生成倒放","clips.useReversed":"应用倒放","clips.freeze":"生成定格","clips.replace":"替换源素材",
        "models.list":"查看已安装模型","models.download":"下载能力模型","models.delete":"移除能力模型","shapes.list":"图形素材库","catalogue.list":"效果素材库","template.save":"保存为模板"
        ,"media.erase":"画笔消除","audio.isolate":"人声降噪","audio.separate":"人声与伴奏分离","audio.beats":"识别音乐节拍","speech.clone":"声音克隆","video.enhance":"画质修复","video.enhancePreview":"画质修复预览","models.vision":"视觉模型"
    ]
    static let fields: [String:String] = [
        "clipId":"片段","clipIds":"片段列表","trackId":"轨道","timelineId":"时间线","mediaId":"素材","mediaIds":"素材列表","start":"开始时间（秒）","duration":"时长（秒）","sourceStart":"源素材起点（秒）",
        "name":"名称","style":"样式","content":"文字内容","text":"文字","patch":"修改属性","effectId":"特效","transitionId":"转场","videoEffects":"画面特效","filters":"声音效果","params":"效果参数","effects":"效果",
        "at":"时间位置（秒）","time":"时间位置（秒）","value":"数值","property":"动画属性","ease":"缓动曲线","curve":"速度曲线","speed":"速度倍数","slope":"曲线斜率","delta":"移动距离（秒）","edge":"片段边缘","ripple":"后续片段联动",
        "offsetX":"横向位置","offsetY":"纵向位置","rotation":"旋转角度","scale":"缩放","stretchX":"横向拉伸","stretchY":"纵向拉伸","volume":"音量（0—1）","opacity":"不透明度（0—1）","fadeIn":"淡入时长（秒）","fadeOut":"淡出时长（秒）",
        "fontFamily":"字体","fontSize":"字号比例","fontWeight":"字重","italic":"斜体","underline":"下划线","strikethrough":"删除线","align":"对齐方式","color":"颜色","background":"背景","backgroundPaddingX":"背景横向留白","backgroundPaddingY":"背景纵向留白","backgroundRadius":"背景圆角",
        "lineHeight":"行高","tracking":"字间距","textCase":"字母格式","strokeColor":"描边颜色","strokeWidth":"描边宽度","shadow":"阴影","maxWidth":"最大宽度","maxHeight":"最大高度","runs":"局部样式",
        "bottom":"添加到底层","above":"添加到上层","sound":"音频特效层","on":"启用","flag":"状态","visible":"可见","muted":"静音","preservePitch":"保留原音调","audioStream":"音频流","blend":"混合模式","flipH":"水平翻转","flipV":"垂直翻转",
        "cutout":"抠像设置","stabilize":"防抖设置","voice":"人声设置","stroke":"画笔笔画","points":"控制点","tool":"画笔工具","size":"笔刷大小","masks":"蒙版","maskId":"蒙版","number":"蒙版属性","entry":"效果序号",
        "crop":"裁剪","motion":"动画","shape":"图形","kind":"类型","width":"宽度","height":"高度","x":"横坐标","y":"纵坐标","z":"深度","fill":"填充颜色","cornerRadius":"圆角","innerRadius":"内半径","sides":"边数","dash":"线条样式","strokeAlign":"描边位置",
        "gradient":"渐变","angle":"角度","radial":"径向渐变","blur":"模糊","distance":"距离","startHead":"起点箭头","endHead":"终点箭头","trimStart":"起点比例","trimEnd":"终点比例","framing":"适配方式","moves":"片段位置","index":"顺序",
        "video":"视频规格","rateNum":"帧率分子","rateDen":"帧率分母","canvas":"画布","colorSpace":"色彩空间","range":"色彩范围","marks":"节拍标记","look":"字幕样式","cues":"字幕条目","end":"结束位置","transitionIn":"入场转场",
        "model":"识别模型","modelId":"模型","language":"语言","textFile":"字幕文件","file":"素材文件","path":"文件","output":"输出名称","family":"字体名称","item":"媒体信息","still":"定格图片","enhanced":"使用增强版","offset":"时间偏移","cover":"封面设置",
        "commands":"编辑步骤","placeholder":"作为占位","newPath":"替换文件","key":"参数名称","strength":"强度","threshold":"阈值","feather":"羽化","inverted":"反转","mode":"方式","enabled":"启用"
    ]
    static let values: [String:String] = ["true":"是","false":"否","head":"起点","tail":"终点","start":"起点","end":"终点","left":"左对齐","center":"居中","right":"右对齐","top":"上方","bottom":"下方","square":"矩形","circle":"圆形","triangle":"三角形","line":"直线","arrow":"箭头","polygon":"多边形","star":"星形","heart":"心形","solid":"实线","dashed":"虚线","dotted":"点线","none":"无","fit":"完整显示","fill":"填满画布","cover":"填满画布","contain":"完整显示","visible":"可见","muted":"静音","scale":"缩放","offsetX":"横向位置","offsetY":"纵向位置","rotation":"旋转","opacity":"不透明度","volume":"音量","stretchX":"横向拉伸","stretchY":"纵向拉伸","normal":"正常","person":"人物","keep":"保留","remove":"去除"]
    static func title(_ tool: JSON) -> String {
        let key = text(tool["op"]).nilIfEmpty ?? text(tool["method"])
        return L(names[key] ?? text(tool["label"]).nilIfEmpty ?? key)
    }
    static func field(_ key: String) -> String { L(fields[key] ?? names[key] ?? key) }
    static func display(_ value: Any) -> String {
        let string = text(value)
        return L(values[string] ?? string)
    }
    static func group(_ tool: JSON) -> String {
        let key = text(tool["op"]).nilIfEmpty ?? text(tool["method"])
        if key.contains("Key") || key.contains("SpeedCurve") { return "动画" }
        if key.lowercased().contains("text") || key.lowercased().contains("caption") || key.contains("Font") { return "文字" }
        if key.lowercased().contains("audio") || key.contains("Voice") || key.contains("Beats") || key.hasPrefix("speech") { return "声音" }
        if key.contains("Layer") || key.contains("Transition") || key.contains("Shape") || key.contains("Mask") || key.contains("Cutout") || key.contains("Stabilize") || key.contains("Enhanced") || ["setClipTransform","frameClip","catalogue.list","shapes.list","media.erase","video.enhance","video.enhancePreview"].contains(key) { return "画面" }
        if key.contains("Timeline") || key.contains("Track") || key.contains("Media") || key.contains("Cover") || key.hasPrefix("project") || key.hasPrefix("models") || key.hasPrefix("template") { return "工程" }
        return "剪辑"
    }
    static func isVisible(_ tool: JSON) -> Bool {
        tool["op"] != nil || ["captions.transcribe","captions.place","speech.speak","clips.reverse","clips.freeze","clips.replace","models.list","models.download","models.delete","shapes.list","catalogue.list","template.save","audio.isolate","audio.separate","audio.beats","speech.clone","video.enhance","video.enhancePreview","models.vision"].contains(text(tool["method"]))
    }
}

struct ConcatToolLibrary: View {
    @ObservedObject var studio: NativeStudio
    @State private var query = ""
    @State private var category = "全部"
    private var tools: [JSON] {
        studio.concatTools.filter { tool in
            ConcatToolUI.isVisible(tool) && (category == "全部" || ConcatToolUI.group(tool) == category) && (query.isEmpty || (ConcatToolUI.title(tool)+" "+text(tool["label"])).localizedCaseInsensitiveContains(query))
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack { Image(systemName:"magnifyingglass").foregroundStyle(.secondary); TextField(L("搜索剪辑能力"),text:$query).font(StudioTheme.font(12)) }.padding(12).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:10))
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:8) {
                    ForEach(["全部","剪辑","文字","声音","画面","动画","工程"],id:\.self) { item in
                        Button { category = item } label: {
                            Text(L(item)).font(StudioTheme.font(11)).padding(.horizontal,14).padding(.vertical,9).foregroundStyle(category == item ? .black : .white).background(category == item ? StudioTheme.silver : StudioTheme.surface,in:Capsule())
                        }.buttonStyle(.plain)
                    }
                }
            }
            if studio.concatTools.isEmpty { ProgressView(L("正在读取工具")).font(StudioTheme.font(12)).frame(maxWidth:.infinity).padding(.vertical,30) }
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:9) {
                ForEach(tools,id:\.toolName) { tool in
                    NavigationLink {
                        ScrollView { ConcatToolForm(studio:studio,tool:tool).padding(20) }.background(StudioTheme.background).navigationTitle(ConcatToolUI.title(tool)).navigationBarTitleDisplayMode(.inline)
                    } label: {
                        HStack(spacing:9) {
                            Image(systemName:icon(ConcatToolUI.group(tool))).font(.system(size:15,weight:.light)).frame(width:22)
                            Text(ConcatToolUI.title(tool)).font(StudioTheme.font(11)).lineLimit(2)
                            Spacer(minLength:0)
                        }.padding(12).frame(maxWidth:.infinity,minHeight:62,alignment:.leading).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:11))
                    }.buttonStyle(.plain)
                }
            }
        }.task { await studio.loadConcatTools() }
    }
    private func icon(_ category: String) -> String {
        ["文字":"textformat","声音":"waveform","画面":"square.3.layers.3d","动画":"diamond","工程":"slider.horizontal.3"][category] ?? "scissors"
    }
}

struct ConcatToolForm: View {
    @ObservedObject var studio: NativeStudio
    let tool: JSON
    var embedded = false
    var onComplete: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var arguments: Any? = nil
    @State private var applying = false
    @State private var result = ""
    @State private var captionSegments: [JSON] = []
    @State private var captionClipID = ""
    private var schema: JSON {
        var result = (tool["function"] as? JSON)?["parameters"] as? JSON ?? [:]
        if text(tool["method"]) == "video.enhance",var properties = result["properties"] as? JSON {
            properties.removeValue(forKey:"start")
            properties.removeValue(forKey:"duration")
            result["properties"] = properties
        }
        return result
    }
    var body: some View {
        VStack(alignment:.leading,spacing:embedded ? 0 : 18) {
            if embedded {
                HStack {
                    Button(L("取消")) { finish() }.frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                    Spacer()
                    Text(ConcatToolUI.title(tool)).font(StudioTheme.font(12,.semibold)).lineLimit(1)
                    Spacer()
                    Button(L("重置")) { reset() }.frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                    Button(L(applying ? "处理中" : captionSegments.isEmpty ? "应用" : "添加")) { Task { await apply() } }
                        .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                        .font(StudioTheme.font(12,.semibold)).disabled(applying || studio.processing)
                }.font(StudioTheme.font(12)).frame(height:44).padding(.horizontal,16)
                ScrollView { formContent.padding(.horizontal,16).padding(.bottom,10) }
                    .scrollDismissesKeyboard(.immediately).frame(height:120)
            } else {
                formContent
                if text(tool["method"]) != "models.list" {
                    StudioButton(title:applying ? "正在处理" : captionSegments.isEmpty ? "应用" : "添加字幕到时间线",primary:true) { Task { await apply() } }.disabled(applying || studio.processing)
                }
            }
        }.onAppear { if arguments == nil { reset() } }
        .task {
            if ["captions.transcribe","speech.speak","speech.clone","models.download","models.delete"].contains(text(tool["method"])) { await studio.loadConcatModels() }
        }
    }
    private var formContent: some View {
        VStack(alignment:.leading,spacing:18) {
            if !embedded,let selected = studio.selected {
                HStack(spacing:10) {
                    LocalCover(url:studio.file(studio.cover(selected))).frame(width:42,height:42).clipShape(RoundedRectangle(cornerRadius:6))
                    VStack(alignment:.leading,spacing:3) { Text(text(selected["label"])).font(StudioTheme.font(12,.semibold)); Text(L("已选中 · ")+timecode(studio.shotStart(studio.selectedID))).font(StudioTheme.font(10)).foregroundStyle(.secondary) }
                }
            }
            if text(tool["method"]) == "models.list" { ConcatModelLibrary(studio:studio) }
            else if captionSegments.isEmpty { ConcatParameterField(studio:studio,key:"",schema:schema,root:schema,value:$arguments,required:true,depth:0) }
            else {
                ForEach(captionSegments.indices,id:\.self) { index in
                    VStack(alignment:.leading,spacing:5) {
                        Text(timecode(number(captionSegments[index]["start"]))+" – "+timecode(number(captionSegments[index]["end"]))).font(StudioTheme.font(10)).foregroundStyle(.secondary)
                        TextField(L("字幕文字"),text:Binding(get:{ text(captionSegments[index]["text"]) },set:{ captionSegments[index]["text"] = $0 }),axis:.vertical).textFieldStyle(StudioFieldStyle()).font(StudioTheme.font(12))
                    }
                }
            }
            if !result.isEmpty { Text(result).font(StudioTheme.font(12)).textSelection(.enabled).padding(12).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:10)) }
            if studio.processing { Text(L("AI 正在剪辑，打断当前任务后可继续手动操作。")).font(StudioTheme.font(11)).foregroundStyle(.secondary) }
        }
    }
    private func reset() {
        var initial = ConcatParameterField.initial(schema,key:"",studio:studio,root:schema) as? JSON ?? [:]
        if text(tool["op"]) == "addTextClip" { initial["style"] = ["fontFamily":"PingFang SC","content":""] }
        if text(tool["method"]) == "video.enhance",let shot = studio.selected {
            initial["still"] = text(studio.asset(for:shot)?["kind"]) != "video"
        }
        arguments = initial
        captionSegments = []
        result = ""
    }
    private func apply() async {
        applying = true
        defer { applying = false }
        let name = tool.toolName
        guard let args = arguments as? JSON else { return }
        let method = text(tool["method"])
        let targetClip = studio.selectedID
        let insertionTime = studio.playhead
        if !captionSegments.isEmpty {
            if await studio.concatManual("concat_captions_place",["clipId":captionClipID,"segments":captionSegments]) { finish() }
            return
        }
        let readOnly = ["models.vision","shapes.list","catalogue.list"].contains(method)
        if readOnly {
            guard let reply = await studio.concatRequest(name,args) else { return }
            let payload = reply["result"] as? JSON ?? [:]
            let items = jsonItems(reply["result"]) + jsonItems(payload["models"]) + jsonItems(payload["items"]) + jsonItems(payload["packages"])
            result = items.map { text($0["label"]).nilIfEmpty ?? text($0["name"]).nilIfEmpty ?? text($0["id"]) }.joined(separator:"\n").nilIfEmpty ?? "读取完成"
        } else if method == "captions.transcribe" {
            guard let reply = await studio.concatRequest(name,args),let payload = reply["result"] as? JSON else { return }
            captionSegments = jsonItems(payload["segments"])
            captionClipID = text(args["clipId"])
            result = captionSegments.isEmpty ? "这段素材未识别到语音。" : "识别完成，可修正文字后添加到时间线。"
        } else if method == "clips.reverse" {
            guard let reply = await studio.concatRequest(name,args),let payload = reply["result"] as? JSON else { return }
            if await studio.concatManual("concat_clips_useReversed",["clipId":text(args["clipId"]),"file":text(payload["file"]),"sourceStart":number(payload["sourceStart"]),"covered":number(payload["covered"])]) { finish() }
        } else if method == "video.enhance",!targetClip.isEmpty {
            guard let reply = await studio.concatRequest(name,args),let payload = reply["result"] as? JSON else { return }
            if await studio.concatManual("concat_clips_replace",["clipId":targetClip,"file":text(payload["file"])]) { finish() }
        } else if ["speech.speak","speech.clone"].contains(method) {
            guard let reply = await studio.concatRequest(name,args),let payload = reply["result"] as? JSON,
                  let imported = await studio.concatRequest("concat_media_import",["file":text(payload["file"])]) else { return }
            let project = studio.concatMedia
            let importedResult = imported["result"] as? JSON ?? [:]
            let media = project.first { text($0["path"]) == text(payload["file"]) } ?? project.first { text($0["id"]) == text(importedResult["createdId"]) }
            guard let media else { studio.error = "配音已生成，未能添加到媒体库。"; return }
            if await studio.concatManual("concat_edit_addClipAtFirstFree",["mediaId":text(media["id"]),"start":insertionTime]) { finish() }
        } else if await studio.concatManual(name,args) { finish() }
    }
    private func finish() {
        if let onComplete { onComplete() } else { dismiss() }
    }
}

struct ConcatModelLibrary: View {
    @ObservedObject var studio: NativeStudio
    @State private var updating = ""
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            ForEach([("语音识别","transcribers","transcriber"),("文字配音","speech","speech")],id:\.0) { title,key,kind in
                Text(L(title)).font(StudioTheme.font(13,.semibold))
                ForEach(jsonItems(studio.concatModels[key]),id:\.selfID) { model in
                    HStack(spacing:10) {
                        VStack(alignment:.leading,spacing:5) {
                            Text(text(model["label"])).font(StudioTheme.font(12,.semibold))
                            Text(model["downloaded"] as? Bool == true ? L("已安装") : ByteCountFormatter.string(fromByteCount:Int64(number(model["sizeBytes"])),countStyle:.file)).font(StudioTheme.font(10)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if updating == text(model["id"]) { ProgressView() }
                        else if model["bundled"] as? Bool == true {
                            Text(L("随 App 内置")).font(StudioTheme.font(11)).foregroundStyle(.secondary)
                        }
                        else if model["downloaded"] as? Bool == true && number(model["sizeBytes"]) == 0 {
                            Text(L("系统内置")).font(StudioTheme.font(11)).foregroundStyle(.secondary)
                        } else {
                            Button(L(model["downloaded"] as? Bool == true ? "移除" : "下载")) {
                                Task {
                                    updating = text(model["id"])
                                    let method = model["downloaded"] as? Bool == true ? "concat_models_delete" : "concat_models_download"
                                    _ = await studio.concatManual(method,["id":text(model["id"]),"kind":kind])
                                    await studio.loadConcatModels()
                                    updating = ""
                                }
                            }.font(StudioTheme.font(11)).disabled(!updating.isEmpty)
                        }
                    }.padding(12).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:10))
                }
            }
        }.task { await studio.loadConcatModels() }
    }
}

struct ConcatParameterField: View {
    @ObservedObject var studio: NativeStudio
    let key: String
    let schema: JSON
    let root: JSON
    @Binding var value: Any?
    let required: Bool
    let depth: Int
    @State private var numberInput = ""
    @State private var parameterName = ""
    private var spec: JSON { Self.resolve(schema,root:root) }
    private var title: String { ConcatToolUI.field(key) }
    private var choices: [JSON] { jsonItems(spec["oneOf"]).isEmpty ? jsonItems(spec["anyOf"]) : jsonItems(spec["oneOf"]) }
    private var enums: [String] {
        if let items = spec["enum"] as? [String] { return items }
        let constants = choices.compactMap { $0["const"] as? String }
        return constants.count == choices.count ? constants : []
    }
    private var kind: String {
        if let type = spec["type"] as? String { return type }
        if let types = spec["type"] as? [String] { return types.first { $0 != "null" } ?? "null" }
        if spec["properties"] != nil { return "object" }
        if !enums.isEmpty { return "string" }
        if choices.isEmpty && spec.isEmpty {
            if value is JSON { return "object" }
            if value is [Any] { return "array" }
            if value is NSNumber { return "number" }
            return "string"
        }
        return "union"
    }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            if !required && !key.isEmpty {
                Toggle(title,isOn:Binding(get:{ value != nil && !(value is NSNull) },set:{ value = $0 ? Self.initial(spec,key:key,studio:studio,root:root) : nil })).font(StudioTheme.font(12))
            }
            if required || value != nil && !(value is NSNull) { editor }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    @ViewBuilder private var editor: some View {
        if depth > 14 { Text(L("编辑步骤层级过深，请减少嵌套。")).font(StudioTheme.font(11)) }
        else if !enums.isEmpty {
            Picker(title,selection:Binding(get:{ text(value).nilIfEmpty ?? enums.first ?? "" },set:{ value = $0 })) {
                ForEach(enums,id:\.self) { item in Text(ConcatToolUI.display(item)).tag(item) }
            }.font(StudioTheme.font(12)).tint(.white)
        } else if spec["const"] != nil {
            HStack { Text(title); Spacer(); Text(ConcatToolUI.display(spec["const"]!)).foregroundStyle(.secondary) }.font(StudioTheme.font(12))
        } else if kind == "object" {
            objectEditor
        } else if kind == "array" {
            arrayEditor
        } else if kind == "union" {
            unionEditor
        } else if kind == "boolean" {
            Toggle(title,isOn:Binding(get:{ value as? Bool ?? false },set:{ value = $0 })).font(StudioTheme.font(12))
        } else if key == "voice",!jsonItems(studio.concatModels["voices"]).isEmpty {
            Picker(title,selection:Binding(get:{ Int(number(value)) },set:{ value = $0 })) {
                ForEach(jsonItems(studio.concatModels["voices"]),id:\.numericID) { voice in Text(text(voice["name"])).tag(Int(number(voice["id"]))) }
            }.font(StudioTheme.font(12))
        } else if kind == "number" || kind == "integer" {
            VStack(alignment:.leading,spacing:7) {
                if required { Text(title).font(StudioTheme.font(11)).foregroundStyle(.secondary) }
                TextField(title,text:$numberInput).keyboardType(.numbersAndPunctuation).textFieldStyle(StudioFieldStyle()).font(StudioTheme.font(13)).accessibilityLabel(title)
                    .onAppear { numberInput = numberString(value) }
                    .onChange(of:numberInput) { input in
                        if kind == "integer",let parsed = Int(input) { value = parsed }
                        else if kind == "number",let parsed = Double(input.replacingOccurrences(of:",",with:".")),parsed.isFinite { value = parsed }
                        else { value = input }
                    }
            }
        } else {
            stringEditor
        }
    }
    private var objectEditor: some View {
        let properties = spec["properties"] as? JSON ?? [:]
        let requiredKeys = spec["required"] as? [String] ?? []
        let dynamic = spec["additionalProperties"] as? JSON
        let existing = (value as? JSON ?? [:]).keys.filter { properties[$0] == nil }
        let keys = (Array(properties.keys)+existing).sorted { a,b in
            if requiredKeys.contains(a) != requiredKeys.contains(b) { return requiredKeys.contains(a) }
            return a < b
        }
        return VStack(alignment:.leading,spacing:14) {
            if !key.isEmpty && required { Text(title).font(StudioTheme.font(12,.semibold)) }
            ForEach(keys,id:\.self) { child in
                AnyView(ConcatParameterField(studio:studio,key:child,schema:properties[child] as? JSON ?? dynamic ?? [:],root:root,value:Binding(get:{ (value as? JSON)?[child] },set:{ new in
                    var object = value as? JSON ?? [:]
                    object[child] = new
                    value = object
                }),required:requiredKeys.contains(child) || properties[child] == nil,depth:depth+1))
            }
            if let dynamic {
                HStack {
                    TextField(L("参数名称"),text:$parameterName).font(StudioTheme.font(12)).textInputAutocapitalization(.never)
                    Button(L("添加")) {
                        let name = parameterName.trimmingCharacters(in:.whitespacesAndNewlines)
                        guard !name.isEmpty else { return }
                        var object = value as? JSON ?? [:]
                        object[name] = Self.initial(dynamic,key:name,studio:studio,root:root)
                        value = object
                        parameterName = ""
                    }.font(StudioTheme.font(11)).disabled(parameterName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }.padding(.vertical,5)
            }
        }.padding(key.isEmpty ? 0 : 12).background(key.isEmpty ? Color.clear : StudioTheme.surface,in:RoundedRectangle(cornerRadius:10))
    }
    private var arrayEditor: some View {
        let items = value as? [Any] ?? []
        let itemSchema = spec["items"] as? JSON ?? [:]
        let minimum = Int(number(spec["minItems"]))
        let maximum = Int(number(spec["maxItems"],100))
        return VStack(alignment:.leading,spacing:10) {
            HStack { Text(title).font(StudioTheme.font(12,.semibold)); Spacer(); Text("\(items.count) 项").font(StudioTheme.font(10)).foregroundStyle(.secondary) }
            ForEach(items.indices,id:\.self) { index in
                HStack(alignment:.top,spacing:8) {
                    AnyView(ConcatParameterField(studio:studio,key:arrayKey,schema:itemSchema,root:root,value:Binding(get:{ (value as? [Any])?.element(at:index) },set:{ new in
                        var list = value as? [Any] ?? []
                        guard list.indices.contains(index) else { return }
                        list[index] = new ?? NSNull()
                        value = list
                    }),required:true,depth:depth+1))
                    if items.count > minimum {
                        Button { var list = value as? [Any] ?? []; list.remove(at:index); value = list } label: { Image(systemName:"minus.circle").frame(width:32,height:38).foregroundStyle(.secondary) }.buttonStyle(.plain).accessibilityLabel("移除第 \(index+1) 项")
                    }
                }
            }
            if items.count < maximum {
                Button { var list = value as? [Any] ?? []; list.append(Self.initial(itemSchema,key:arrayKey,studio:studio,root:root)); value = list } label: { Label(L("添加一项"),systemImage:"plus").font(StudioTheme.font(11)).frame(minHeight:38) }.buttonStyle(.plain)
            }
        }.padding(12).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:10))
    }
    private var arrayKey: String { ["clipIds":"clipId","mediaIds":"mediaId"][key] ?? "" }
    private var unionEditor: some View {
        let alternatives = choices.filter { text($0["type"]) != "null" }
        let selected = alternatives.firstIndex(where:{ Self.matches(value,schema:Self.resolve($0,root:root)) }) ?? 0
        return VStack(alignment:.leading,spacing:10) {
            if alternatives.count > 1 {
                Picker(title,selection:Binding(get:{ selected },set:{ index in value = Self.initial(alternatives[index],key:key,studio:studio,root:root) })) {
                    ForEach(alternatives.indices,id:\.self) { index in
                        Text(variantTitle(alternatives[index],index:index)).tag(index)
                    }
                }.font(StudioTheme.font(12))
            }
            if alternatives.indices.contains(selected) {
                AnyView(ConcatParameterField(studio:studio,key:key,schema:alternatives[selected],root:root,value:$value,required:true,depth:depth+1))
            }
        }
    }
    private var stringEditor: some View {
        let options = selectionOptions
        return VStack(alignment:.leading,spacing:7) {
            if !options.isEmpty {
                Picker(title,selection:Binding(get:{ text(value) },set:{ value = $0 })) {
                    Text(L("请选择")).tag("")
                    ForEach(options,id:\.0) { id,label in Text(label).tag(id) }
                }.font(StudioTheme.font(12)).tint(.white)
            } else if key == "model" {
                Text(L("先下载可用的语音模型")).font(StudioTheme.font(11)).foregroundStyle(.secondary)
                NavigationLink("管理语音模型") {
                    ScrollView { ConcatModelLibrary(studio:studio).padding(20) }.background(StudioTheme.background).navigationTitle(L("语音模型")).navigationBarTitleDisplayMode(.inline)
                }.font(StudioTheme.font(12))
            } else {
                if required { Text(title).font(StudioTheme.font(11)).foregroundStyle(.secondary) }
                TextField(title,text:Binding(get:{ text(value) },set:{ value = $0 }),axis:.vertical).font(StudioTheme.font(12)).textFieldStyle(StudioFieldStyle()).lineLimit(1...5).textInputAutocapitalization(.never)
            }
        }
    }
    private var selectionOptions: [(String,String)] {
        switch key {
        case "clipId": return studio.concatClips.map { (text($0["id"]),studio.displayName($0)) }
        case "trackId": return studio.concatTracks.enumerated().map { (text($0.element["id"]),"轨道 \($0.offset+1)") }
        case "timelineId": return studio.concatTimelines.enumerated().map { (text($0.element["id"]),text($0.element["name"]).nilIfEmpty ?? "时间线 \($0.offset+1)") }
        case "mediaId": return studio.concatMedia.enumerated().map { (text($0.element["id"]),studio.displayName($0.element,index:$0.offset)) }
        case "model":
            let speech = (root["properties"] as? JSON)?["text"] != nil
            return jsonItems(studio.concatModels[speech ? "speech" : "transcribers"]).filter { $0["downloaded"] as? Bool == true }.map { (text($0["id"]),text($0["label"])) }
        case "id": return (jsonItems(studio.concatModels["transcribers"])+jsonItems(studio.concatModels["speech"])).map { (text($0["id"]),text($0["label"])) }
        case "file","path","newPath": return studio.assets.filter { text($0["role"]) != "selection-mask" }.enumerated().map { ("$asset:"+text($0.element["id"]),studio.displayName($0.element,index:$0.offset)) }
        case "effectId","transitionId": return studio.concatEffects.filter { key != "transitionId" || text($0["kind"]).lowercased().contains("transition") }.map { (text($0["id"]),text($0["name"]).nilIfEmpty ?? text($0["id"])) }
        default: return []
        }
    }
    private func variantTitle(_ schema: JSON,index: Int) -> String {
        let properties = schema["properties"] as? JSON ?? [:]
        for key in ["op","kind","type","mode"] {
            if let constant = (properties[key] as? JSON)?["const"] { return ConcatToolUI.names[text(constant)] ?? ConcatToolUI.display(constant) }
        }
        return ["string":"文字","number":"数值","object":"详细设置","array":"列表","boolean":"开关"][text(schema["type"])] ?? "方式 \(index+1)"
    }
    private func numberString(_ value: Any?) -> String {
        guard let value else { return "" }
        return (value as? NSNumber)?.stringValue ?? text(value)
    }
    static func resolve(_ schema: JSON,root: JSON) -> JSON {
        guard let reference = schema["$ref"] as? String,reference.hasPrefix("#/$defs/"),
              let definition = (root["$defs"] as? JSON)?[String(reference.dropFirst(8))] as? JSON else { return schema }
        return definition.merging(schema.filter { $0.key != "$ref" }) { _,new in new }
    }
    static func initial(_ schema: JSON,key: String,studio: NativeStudio,root: JSON) -> Any {
        let spec = resolve(schema,root:root)
        if let value = spec["const"] { return value }
        if key == "fontFamily" { return "PingFang SC" }
        if key == "content" { return "" }
        if let value = spec["default"],!(value is NSNull) { return value }
        if key == "clipId" { return studio.selectedID.nilIfEmpty ?? text(studio.concatClips.first?["id"]) }
        if key == "trackId" { return text(studio.selectedClip?["trackId"]).nilIfEmpty ?? text(studio.concatTracks.first?["id"]) }
        if key == "timelineId" { return text(studio.concatTimeline["id"]) }
        if key == "mediaId" { return text(studio.selectedClip?["mediaId"]).nilIfEmpty ?? text(studio.concatMedia.first?["id"]) }
        if ["file","path"].contains(key),let asset = studio.asset(for:studio.selected ?? [:]) { return "$asset:"+text(asset["id"]) }
        if ["start","time"].contains(key) { return studio.playhead }
        if key == "duration" { return 3.0 }
        let choices = jsonItems(spec["oneOf"]) + jsonItems(spec["anyOf"])
        if let choice = choices.first(where:{ text($0["type"]) != "null" }) { return initial(choice,key:key,studio:studio,root:root) }
        if let values = spec["enum"] as? [Any],let first = values.first { return first }
        let kind = spec["type"] as? String ?? (spec["type"] as? [String])?.first(where:{ $0 != "null" }) ?? "object"
        switch kind {
        case "object":
            let properties = spec["properties"] as? JSON ?? [:]
            return Dictionary(uniqueKeysWithValues:(spec["required"] as? [String] ?? []).map { child in (child,initial(properties[child] as? JSON ?? [:],key:child,studio:studio,root:root)) })
        case "array": return (0..<Int(number(spec["minItems"]))).map { _ in initial(spec["items"] as? JSON ?? [:],key:"",studio:studio,root:root) }
        case "boolean": return false
        case "number","integer": return max(number(spec["minimum"]),["scale","speed","opacity","volume","value"].contains(key) ? 1 : 0)
        default: return ""
        }
    }
    static func matches(_ value: Any?,schema: JSON) -> Bool {
        guard let value else { return false }
        if let constant = schema["const"] { return text(value) == text(constant) }
        switch text(schema["type"]) {
        case "object":
            guard let object = value as? JSON else { return false }
            return (schema["properties"] as? JSON ?? [:]).allSatisfy { key,spec in
                guard let constant = (spec as? JSON)?["const"] else { return true }
                return text(object[key]) == text(constant)
            }
        case "array": return value is [Any]
        case "string": return value is String
        case "boolean": return value is Bool
        case "number","integer": return value is NSNumber
        default: return false
        }
    }
}

extension Dictionary where Key == String,Value == Any {
    var toolName: String { text((self["function"] as? JSON)?["name"]) }
    var numericID: Int { Int(number(self["id"])) }
}
private extension Array {
    func element(at index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
