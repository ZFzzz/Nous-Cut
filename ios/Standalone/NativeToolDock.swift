import SwiftUI
import UniformTypeIdentifiers

struct NativeToolDock: View {
    @ObservedObject var studio: NativeStudio
    @Binding var inspectorOpen: Bool
    @State private var category = ""
    @State private var activeTool = ""
    @State private var importing = false
    @State private var subtitles = false
    @State private var browsingCategories = false
    @State private var pendingCategory = ""

    private let categories = ["剪辑","音频","文字","画中画","特效","画面","动画","作品"]
    private var selectionKind: String {
        guard let selected = studio.selected else { return "" }
        let kind = text(studio.selectedClip?["kind"]).nilIfEmpty ?? text(studio.asset(for:selected)?["kind"])
        return kind == "soundLayer" ? "audio" : kind == "photo" ? "image" : kind
    }
    private var quickTools: [String] {
        switch selectionKind {
        case "video": return ["分割","时长","音量","变速","裁剪","替换","复制","删除"]
        case "image": return ["时长","裁剪","替换","分割","复制","删除"]
        case "audio": return ["分割","时长","音量","变速","淡入淡出","音频降噪","节拍","复制","删除"]
        case "text": return ["编辑文字","样式","时长","动画","复制","删除"]
        default: return []
        }
    }
    private var commonTools: [String] {
        switch category {
        case "剪辑": return selectionKind == "video" ? ["替换","复制","删除","倒放","定格"] : selectionKind == "image" ? ["替换","复制","删除"] : ["复制","删除"]
        case "文字": return selectionKind == "video" || selectionKind == "image" ? ["字幕"] : []
        case "音频": return selectionKind == "video" ? ["音频分离","音频降噪","节拍"] : []
        case "画中画": return ["video","image"].contains(selectionKind) ? ["切画中画"] : []
        case "画面": return ["video","image"].contains(selectionKind) ? ["调节","滤镜","抠像","AI 消除","蒙版","不透明度","基础属性","填充画幅"] + (selectionKind == "video" ? ["防抖"] : []) : []
        case "动画": return ["video","image","text"].contains(selectionKind) ? ["动画"] : []
        default: return []
        }
    }
    private var engineTools: [JSON] {
        let allowed: Set<String> = ["addTextClip","addShapeClip","addTransitionClip","setCaptionLook","styleTextRange",
            "setClipSpeedCurve","setClipKey",
            "setMaskKey","reattachAudio","setClipVoice","captions.transcribe","speech.speak","audio.isolate","audio.separate"]
        return studio.concatTools.filter { tool in
            let key = text(tool["op"]).nilIfEmpty ?? text(tool["method"])
            let originalGroup = key == "setClipSpeedCurve" ? "剪辑" : ConcatToolUI.group(tool)
            let group = originalGroup == "声音" ? "音频" : originalGroup
            guard allowed.contains(key),group == category else { return false }
            if ["setClipSpeedCurve","setClipVoice","audio.isolate","audio.separate","captions.transcribe"].contains(key) { return ["video","audio"].contains(selectionKind) }
            if ["setCaptionLook","styleTextRange"].contains(key) { return selectionKind == "text" }
            if key == "reattachAudio" {
                let videoID = text(studio.selectedClip?["soundOf"]).nilIfEmpty ?? studio.selectedID
                return !videoID.isEmpty && studio.concatClips.contains { text($0["soundOf"]) == videoID }
            }
            if key == "setMaskKey" { return ["video","image"].contains(selectionKind) }
            if key.contains("Key") { return !selectionKind.isEmpty }
            return true
        }
    }
    var body: some View {
        VStack(spacing:0) {
            if (activeTool.hasPrefix("tool:") && !["tool:抠像","tool:AI 消除"].contains(activeTool)) || activeTool.hasPrefix("concat:") || ["effects","exportSubtitles","enhance"].contains(activeTool) {
                inspector.id(activeTool+studio.selectedID)
            } else if !activeTool.isEmpty {
                HStack {
                    Text(L(inspectorTitle)).font(StudioTheme.font(12,.semibold))
                    Spacer()
                    if let selected = studio.selected {
                        Text(text(selected["label"])).font(StudioTheme.font(10)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.padding(.horizontal,16).padding(.top,12).padding(.bottom,8)
                ScrollView {
                    inspector.padding(.horizontal,16).padding(.bottom,12)
                }.scrollDismissesKeyboard(.immediately)
                    .frame(minHeight:140,idealHeight:190,maxHeight:240)
                    .id(activeTool+studio.selectedID)
                    .accessibilityIdentifier("editor.toolInspector")
            }
            HStack(spacing:0) {
                Button {
                    if !activeTool.isEmpty { activeTool = "" }
                    else if !category.isEmpty { category = ""; browsingCategories = studio.selected != nil }
                    else if browsingCategories { browsingCategories = false }
                    else { studio.selectedID = "" }
                } label: {
                    Image(systemName:"chevron.left").font(.system(size:17,weight:.medium))
                        .frame(width:46,height:76).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(category.isEmpty && activeTool.isEmpty && studio.selected == nil)
                    .accessibilityLabel(L("返回上一级工具")).accessibilityIdentifier("editor.tools.back")
                Rectangle().fill(StudioTheme.line).frame(width:0.5,height:35)
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:0) {
                        if category.isEmpty {
                            if studio.selected != nil && !browsingCategories {
                                ForEach(quickTools,id:\.self) { name in
                                    dockButton(name,icon:ToolPanel.icon(name),id:"tool:"+name,requiresSelection:true) { open(name) }
                                }
                                dockButton("更多",icon:"ellipsis",id:"categories") { browsingCategories = true }
                            } else {
                                ForEach(categories,id:\.self) { item in
                                    dockButton(item,icon:categoryIcon(item),id:"category."+item) { openCategory(item) }
                                }
                            }
                        } else {
                            if category == "作品" {
                                dockButton("作品设置",icon:"gearshape",id:"project") { studio.sheet = "project" }
                                dockButton("导出",icon:"square.and.arrow.up",id:"export") { studio.sheet = "export" }
                            }
                            if category == "剪辑" {
                                dockButton("添加素材",icon:"plus",id:"addMedia") { Task { await studio.photos() } }
                                dockButton("导入文件",icon:"folder",id:"importMedia") { subtitles = false; importing = true }
                            }
                            if category == "文字" {
                                dockButton("导入字幕",icon:"doc.text",id:"importSubtitles") { subtitles = true; importing = true }
                                dockButton("导出字幕",icon:"square.and.arrow.up",id:"exportSubtitles") { activeTool = "exportSubtitles" }
                            }
                            if category == "特效" && ["video","image"].contains(selectionKind) {
                                dockButton("效果",icon:"sparkles",id:"effects") { activeTool = "effects" }
                                }
                            if category == "画面" && selectionKind == "video" {
                                dockButton("画质提升",icon:"sparkle.magnifyingglass",id:"enhance") { activeTool = "enhance" }
                            }
                            if category == "音频" {
                                if ["video","audio"].contains(selectionKind) { dockButton("声音效果",icon:"waveform",id:"effects") { activeTool = "effects" } }
                                dockButton("音轨设置",icon:"waveform",id:"audio") { activeTool = "audio" }
                                dockButton("导入音频",icon:"music.note",id:"importAudio") { subtitles = false; importing = true }
                            }
                            if studio.selected == nil && ["画面","特效","动画","画中画"].contains(category) {
                                Text(L("请先选择时间线中的画面片段")).font(StudioTheme.font(11)).foregroundStyle(.secondary).padding(.horizontal,12)
                            }
                            ForEach(commonTools,id:\.self) { name in
                                dockButton(name,icon:ToolPanel.icon(name),id:"tool:"+name,requiresSelection:true) { open(name) }
                            }
                            ForEach(engineTools,id:\.toolName) { tool in
                                dockButton(ConcatToolUI.title(tool),icon:categoryIcon(category),id:"concat:"+tool.toolName) { activeTool = "concat:"+tool.toolName }
                            }
                        }
                    }.padding(.horizontal,5)
                }.id(category).accessibilityIdentifier("editor.tools.scroll")
            }.frame(height:80)
        }.background(StudioTheme.background)
            .overlay(alignment:.top) { Rectangle().fill(StudioTheme.line).frame(height:0.5) }
            .fileImporter(isPresented:$importing,allowedContentTypes:subtitles ? [UTType(filenameExtension:"srt") ?? .plainText,UTType(filenameExtension:"ass") ?? .plainText,UTType(filenameExtension:"vtt") ?? .plainText] : [.audio,.movie,.image],allowsMultipleSelection:!subtitles) { result in
                Task {
                    do {
                        for url in try result.get() {
                            if subtitles { try await studio.importSubtitle(url) }
                            else { try await studio.importFile(url) }
                        }
                        await studio.refresh()
                    } catch { studio.error = error.localizedDescription }
                }
            }
            .task { await studio.loadConcatTools() }
            .onChange(of:studio.selectedID) { _ in
                activeTool = ""; category = pendingCategory; pendingCategory = ""; browsingCategories = false
            }
            .onChange(of:activeTool) { inspectorOpen = !$0.isEmpty }
            .onDisappear { inspectorOpen = false }
    }
    private func dockButton(_ title: String,icon: String,id: String,requiresSelection: Bool = false,action: @escaping () -> Void) -> some View {
        Button(action:action) {
            VStack(spacing:8) {
                if id == "category.文字" {
                    Text("T").font(.system(size:20,weight:.light))
                } else {
                    Image(systemName:icon).font(.system(size:18,weight:.light))
                }
                Text(L(title)).font(StudioTheme.font(11)).lineLimit(2).multilineTextAlignment(.center)
            }.frame(width:68,height:72).contentShape(Rectangle())
                .background(activeTool == id ? StudioTheme.raised : .clear,in:RoundedRectangle(cornerRadius:10))
        }.buttonStyle(.plain).disabled(studio.processing || requiresSelection && studio.selected == nil)
            .accessibilityLabel(L(title)).accessibilityIdentifier("editor.tools."+id)
    }
    private func categoryIcon(_ name: String) -> String {
        ["剪辑":"scissors","音频":"music.note","文字":"textformat","画中画":"rectangle.on.rectangle","特效":"sparkles","画面":"square.3.layers.3d","动画":"diamond","作品":"slider.horizontal.3"][name] ?? "slider.horizontal.3"
    }
    private var inspectorTitle: String {
        if activeTool == "audio" { return "音轨设置" }
        if activeTool.hasPrefix("tool:") { return String(activeTool.dropFirst(5)) }
        return studio.concatTools.first { "concat:"+$0.toolName == activeTool }.map(ConcatToolUI.title) ?? "剪辑工具"
    }
    @ViewBuilder private var inspector: some View {
        if activeTool == "enhance" {
            NativeEnhancePanel(studio:studio,onComplete:{ activeTool = "" })
        } else if activeTool == "effects" {
            NativeEffectPanel(studio:studio,onComplete:{ activeTool = "" })
        } else if activeTool == "exportSubtitles" {
            NativeInterchangeUI(studio:studio,onComplete:{ activeTool = "" })
        } else if activeTool == "audio" {
            VStack(alignment:.leading,spacing:14) {
                ForEach(jsonItems(studio.project["audioClips"]),id:\.selfID) { audio in NativeAudioTrack(studio:studio,audio:audio) }
                ForEach(studio.assets.filter { text($0["kind"]) == "audio" },id:\.selfID) { asset in
                    StudioButton(title:"使用「"+text(asset["name"])+"」") { Task { _ = await studio.manual("set_music",["asset":text(asset["id"]),"volume":25]) } }
                }
                if studio.project["music"] is JSON { StudioButton(title:"移除配乐") { Task { _ = await studio.manual("set_music",["asset":""]) } } }
                if jsonItems(studio.project["audioClips"]).isEmpty && studio.assets.filter({ text($0["kind"]) == "audio" }).isEmpty {
                    Text(L("选中视频可调整原声音量，也可以导入配乐。")).font(StudioTheme.font(12)).foregroundStyle(.secondary)
                }
            }
        } else if activeTool == "tool:抠像" {
            if studio.isTemplate { Text(L("参考模板保留原版式，可替换素材并调整裁剪。")).font(StudioTheme.font(12)).foregroundStyle(.secondary) }
            else { NativeCutoutPanel(studio:studio,embedded:true,onComplete:{ activeTool = "" }) }
        } else if activeTool == "tool:AI 消除" {
            NativeErasePanel(studio:studio,embedded:true,onComplete:{ activeTool = "" })
        } else if activeTool.hasPrefix("tool:") {
            ToolPanel(studio:studio,tool:String(activeTool.dropFirst(5)),embedded:true,onComplete:{ activeTool = "" })
        } else if let tool = studio.concatTools.first(where:{ "concat:"+$0.toolName == activeTool }) {
            if NativeAdvancedToolPanel.supports(tool) {
                NativeAdvancedToolPanel(studio:studio,tool:tool,onComplete:{ activeTool = "" })
            } else {
                ConcatToolForm(studio:studio,tool:tool,embedded:true,onComplete:{ activeTool = "" })
            }
        }
    }
    private func openCategory(_ item: String) {
        guard studio.selected == nil,["剪辑","画面","特效","动画","画中画"].contains(item) else { category = item; return }
        let candidates = studio.concatClips.filter { clip in
            let start = number(clip["start"]), end = start+number(clip["duration"])
            return ["video","image"].contains(text(clip["kind"])) && studio.playhead >= start && studio.playhead < end
        }
        if candidates.count == 1 {
            pendingCategory = item
            studio.selectedID = text(candidates[0]["id"])
        } else if candidates.count > 1 {
            studio.toast = "当前位置有多个画面，请先选择要编辑的片段。"
        } else {
            category = item
        }
    }
    private func open(_ name: String) {
        activeTool = ""
        switch name {
        case "分割":
            let at = studio.playhead-studio.shotStart(studio.selectedID)
            let duration = number(studio.selected?["duration"])/1000
            let rate = number((studio.concatTimeline["video"] as? JSON)?["rateNum"],30)/max(1,number((studio.concatTimeline["video"] as? JSON)?["rateDen"],1))
            guard at >= 1/rate && at <= duration-1/rate else { studio.error = "请将播放位置移到片段内部后分割。"; return }
            Task { _ = await studio.manual("split_shot",["shot_id":studio.selectedID,"at":at]) }
        case "基础属性":
            if let tool = studio.concatTools.first(where:{ text($0["op"]) == "setClipTransform" }) { activeTool = "concat:"+tool.toolName }
            else { activeTool = "tool:基础属性" }
        case "切画中画":
            guard let clip = studio.selectedClip else { activeTool = "tool:切画中画"; return }
            Task {
                if await studio.concatManual("concat_edit_moveClipsToNewTrack",["moves":[["clipId":studio.selectedID,"start":number(clip["start"])]],"bottom":false]) {
                    studio.toast = "已移至画中画轨道，可调整位置和大小。"
                }
            }
        case "淡入淡出": activeTool = "tool:动画"
        case "编辑文字": activeTool = "tool:字幕"
        case "样式":
            if let tool = studio.concatTools.first(where:{ text($0["op"]) == "styleTextRange" }) { activeTool = "concat:"+tool.toolName }
        case "音频分离": Task { _ = await studio.manual("detach_audio",["shot_id":studio.selectedID]) }
        case "替换": Task { await studio.photos(replace:true) }
        case "复制": Task { _ = await studio.manual("duplicate_shot",["shot_id":studio.selectedID]) }
        case "删除": Task { _ = await studio.manual("remove_shot",["shot_id":studio.selectedID]) }
        default: activeTool = "tool:"+name
        }
    }
}
