import AVKit
import SwiftUI
import UniformTypeIdentifiers

struct StudioSheet: View {
    @ObservedObject var studio: NativeStudio
    let kind: String
    @State private var name = ""
    @State private var importedFile = false
    @State private var importingSubtitles = false
    var body: some View {
        NavigationStack {
            Group {
                if kind == "settings" {
                    ModelSettings(studio:studio).padding(20).frame(maxWidth:650).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top).ignoresSafeArea(.keyboard,edges:.bottom)
                } else if kind == "help" {
                    NativeHelp(studio:studio).frame(maxWidth:650).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
                } else {
                    ScrollView {
                        VStack(alignment:.leading,spacing:22) { content }
                            .padding(20).frame(maxWidth:650).frame(maxWidth:.infinity)
                    }.scrollDismissesKeyboard(.immediately)
                }
            }.background(StudioTheme.background)
                .navigationTitle(L(title)).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.navigationBarTrailing) {
                    Button(L(kind == "model-guide" ? "稍后" : "关闭")) {
                        studio.player.pause()
                        if kind == "model-guide" { studio.finishModelGuide(configure:false) }
                        else { studio.modelSetupReason = ""; studio.sheet = nil }
                    }
                        .font(StudioTheme.font(12)).frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                } }
        }.background(NativePageGestures())
        .alert(L("操作未完成"),isPresented:Binding(get:{ !studio.error.isEmpty },set:{ if !$0 { studio.error = "" } })) {
            Button(L("知道了"),role:.cancel) { studio.error = "" }
        } message: { Text(L(studio.error)) }
        .fileImporter(isPresented:$importedFile,allowedContentTypes:importingSubtitles ? [UTType(filenameExtension:"srt") ?? .plainText,UTType(filenameExtension:"ass") ?? .plainText,UTType(filenameExtension:"vtt") ?? .plainText] : [.audio,.movie,.image],allowsMultipleSelection:!importingSubtitles) { result in
            Task {
                do {
                    let urls = try result.get()
                    for url in urls {
                        if importingSubtitles { try await studio.importSubtitle(url) }
                        else { try await studio.importFile(url) }
                    }
                    await studio.refresh()
                } catch { studio.error = error.localizedDescription }
            }
        }
    }
    private var title: String {
        if kind.hasPrefix("tool:") { return String(kind.dropFirst(5)) }
        if kind.hasPrefix("concat:") { return studio.concatTools.first(where:{ $0.toolName == String(kind.dropFirst(7)) }).map(ConcatToolUI.title) ?? "剪辑工具" }
        if kind.hasPrefix("rename:") { return "重命名草稿" }
        if kind.hasPrefix("manage:") { return "管理草稿" }
        if kind.hasPrefix("title:") { return "编辑模板文字" }
        if kind.hasPrefix("purge:") { return "永久删除" }
        return ["model-guide":"开始使用 Nous Cut","settings":"模型设置","help":studio.selected == nil ? "怎么和 AI 说" : "这段素材怎么改","tools":"全部剪辑工具","export":"导出作品","reference":"导入参考视频","reference-analysis":"参考分析","trial":"试剪预览","project":"作品设置","conversation":"对话记录与任务","trash":"最近删除","audio":"音轨设置"][kind] ?? "Nous Cut"
    }
    @ViewBuilder private var content: some View {
        if kind == "model-guide" {
            VStack(alignment:.leading,spacing:22) {
                Image(systemName:"waveform.and.bubble").font(.system(size:36,weight:.light)).foregroundStyle(StudioTheme.silver)
                Text(L("连接你的剪辑模型")).font(StudioTheme.font(24,.semibold))
                Text(L("填入服务地址和 API Key，选择支持工具调用的剪辑模型，就能用一句话调整视频。")).font(StudioTheme.font(13)).lineSpacing(6).foregroundStyle(.secondary)
                Text(L("先选素材，再说出想改哪一段、怎么改。AI 会生成试剪预览，等你确认后应用。")).font(StudioTheme.font(12)).lineSpacing(5).foregroundStyle(.secondary)
                StudioButton(title:"配置模型",primary:true) { studio.finishModelGuide(configure:true) }
                StudioButton(title:"先体验自由剪辑") {
                    studio.finishModelGuide(configure:false)
                    Task {
                        try? await Task.sleep(nanoseconds:400_000_000)
                        await studio.beginCreation(mode:"自由剪辑")
                    }
                }
            }.accessibilityIdentifier("model.onboarding")
        }
        else if kind == "export" { NativeExport(studio:studio) }
        else if kind == "trial" { NativeTrial(studio:studio) }
        else if kind == "tools" {
            Text(studio.selected.map { "已选中 · "+text($0["label"]) } ?? "整条作品").font(StudioTheme.font(12)).foregroundStyle(.secondary)
            LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:4),spacing:10) {
                ForEach(ToolPanel.names,id:\.self) { tool in
                    Button { studio.sheet = "tool:"+tool } label: {
                        VStack(spacing:10) { Image(systemName:ToolPanel.icon(tool)).font(.system(size:20,weight:.light)); Text(tool).font(StudioTheme.font(10)).lineLimit(1) }.frame(maxWidth:.infinity,minHeight:74).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:11))
                    }.buttonStyle(.plain).disabled(studio.selected == nil || studio.processing)
                }
            }
            ConcatToolLibrary(studio:studio)
            StudioButton(title:"导入 SRT / ASS 字幕文件") { importingSubtitles = true; importedFile = true }
        } else if kind.hasPrefix("concat:") {
            if let tool = studio.concatTools.first(where:{ $0.toolName == String(kind.dropFirst(7)) }) {
                ConcatToolForm(studio:studio,tool:tool).id(kind)
            } else { ProgressView(L("正在读取工具")).task { await studio.loadConcatTools() } }
        } else if kind == "tool:抠像" {
            if studio.isTemplate { Text(L("参考模板保留原版式，可替换素材并调整裁剪。")).font(StudioTheme.font(12)).foregroundStyle(.secondary) }
            else { NativeCutoutPanel(studio:studio) }
        }
        else if kind == "tool:AI 消除" { NativeErasePanel(studio:studio) }
        else if kind.hasPrefix("tool:") { ToolPanel(studio:studio,tool:String(kind.dropFirst(5))).id(kind) }
        else if kind == "trash" {
            Text(L("已删除的作品可以恢复，永久删除后无法找回。")).font(StudioTheme.font(12)).foregroundStyle(.secondary)
            let deleted = studio.drafts.filter { $0["deletedAt"] is String }
            if deleted.isEmpty { Text(L("最近删除为空")).foregroundStyle(.secondary).padding(.vertical,70).frame(maxWidth:.infinity) }
            else { DraftGrid(studio:studio,items:deleted,deleted:true) }
        } else if kind.hasPrefix("manage:") {
            let id = String(kind.dropFirst(7))
            let item = studio.drafts.first { text($0["id"]) == id } ?? [:]
            LocalCover(url:studio.file(text(item["cover"]))).frame(height:260).clipShape(RoundedRectangle(cornerRadius:12))
            Text(text(item["name"])).font(StudioTheme.font(20,.semibold))
            if item["deletedAt"] is String {
                StudioButton(title:"恢复草稿",primary:true) { Task { if await studio.request("draft/restore",["id":id]) != nil { await studio.refresh(); studio.sheet = "trash" } } }
                StudioButton(title:"永久删除") { studio.sheet = "purge:"+id }
            } else {
                StudioButton(title:"继续编辑",primary:true) { studio.sheet = nil; Task { await studio.open(id) } }
                StudioButton(title:"重命名") { studio.sheet = "rename:"+id }
                StudioButton(title:"删除草稿") { Task { if await studio.request("draft/delete",["id":id]) != nil { await studio.refresh(); studio.sheet = nil } } }
            }
        } else if kind.hasPrefix("title:") {
            let id = String(kind.dropFirst(6))
            TextField(L("输入文字，可保留换行"),text:$name,axis:.vertical).textFieldStyle(StudioFieldStyle()).lineLimit(3...10)
                .onAppear { name = text(jsonItems(studio.project["titles"]).first { text($0["id"]) == id }?["text"]) }
            StudioButton(title:"保存文字",primary:true) { Task { if await studio.request("template/text",["id":id,"text":name]) != nil { studio.edited(); studio.sheet = nil } } }
        } else if kind.hasPrefix("rename:") {
            TextField(L("作品名称"),text:$name).textFieldStyle(StudioFieldStyle())
                .onAppear { name = text(studio.drafts.first { text($0["id"]) == String(kind.dropFirst(7)) }?["name"]) }
            StudioButton(title:"保存名称",primary:true) { Task { if await studio.request("draft/name",["id":String(kind.dropFirst(7)),"name":name]) != nil { await studio.refresh(); studio.sheet = nil } } }
        } else if kind.hasPrefix("purge:") {
            Text(L("这份草稿及其素材将从本机永久删除。")).font(StudioTheme.font(13))
            StudioButton(title:"永久删除") { Task { if await studio.request("draft/purge",["id":String(kind.dropFirst(6))]) != nil { await studio.refresh(); studio.sheet = "trash" } } }
        } else if kind == "reference" {
            Text(L("参考视频会保留原片声音，并识别镜头、画面文字、口播、节拍和可替换区域。")).font(StudioTheme.font(12)).foregroundStyle(.secondary)
            TextField(L("粘贴视频地址或完整分享文字"),text:$studio.referenceInput,axis:.vertical).textFieldStyle(StudioFieldStyle()).lineLimit(2...5).textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("reference.input")
            StudioButton(title:"打开并解析链接",primary:true) { Task { await studio.referenceLink(studio.referenceInput) } }.accessibilityIdentifier("reference.submit")
            StudioButton(title:"从相册选参考视频") { Task { studio.sheet = nil; await studio.referenceAlbum() } }.accessibilityIdentifier("reference.album")
            Text(L("第三方原帖将在授权后打开。登录完成后，由你点击解析视频。")).font(StudioTheme.font(11)).foregroundStyle(.secondary)
        } else if kind == "reference-analysis",let analysis = studio.project["referenceAnalysis"] as? JSON {
            ReferenceAnalysisView(studio:studio,analysis:analysis)
        } else if kind == "project" {
            Text(text((studio.state["draft"] as? JSON)?["name"])).font(StudioTheme.font(22,.semibold))
            ForEach(jsonItems(studio.project["titles"]),id:\.selfID) { title in
                StudioButton(title:"编辑文字 · "+text(title["text"]).prefix(18)) { studio.sheet = "title:"+text(title["id"]) }
            }
            StudioButton(title:"重命名作品") { studio.sheet = "rename:"+studio.draftID }
            StudioButton(title:"添加照片和视频") { studio.sheet = nil; Task { await studio.photos() } }
            StudioButton(title:"导入参考视频") { studio.sheet = "reference" }
            StudioButton(title:"从文件添加素材或配乐") { importingSubtitles = false; importedFile = true }
            StudioButton(title:"导入 SRT / ASS 字幕") { importingSubtitles = true; importedFile = true }
            StudioButton(title:"对话记录与任务") { studio.sheet = "conversation" }
            if !studio.busy.isEmpty { ProgressView(studio.busy) }
        } else if kind == "audio" {
            ForEach(jsonItems(studio.project["audioClips"]),id:\.selfID) { audio in
                NativeAudioTrack(studio:studio,audio:audio)
            }
            Text(L("镜头原声可在选中素材后，通过音量和音频分离工具调整。")).font(StudioTheme.font(12)).foregroundStyle(.secondary)
            StudioButton(title:"导入配乐") { importingSubtitles = false; importedFile = true }
            ForEach(studio.assets.filter { text($0["kind"]) == "audio" },id:\.selfID) { asset in
                StudioButton(title:"使用「"+text(asset["name"])+"」") { Task { _ = await studio.manual("set_music",["asset":text(asset["id"]),"volume":25]) } }
            }
            if studio.project["music"] is JSON { StudioButton(title:"移除配乐") { Task { _ = await studio.manual("set_music",["asset":""]) } } }
        } else if kind == "conversation" {
            let activeJobs = studio.jobs.filter { ["queued","running","question"].contains(text($0["status"])) }
            if jsonItems(studio.state["history"]).isEmpty && activeJobs.isEmpty {
                Text(L("还没有对话记录或进行中的任务。")).font(StudioTheme.font(12)).foregroundStyle(.secondary)
            }
            ForEach(Array(jsonItems(studio.state["history"]).enumerated()),id:\.offset) { _,item in
                VStack(alignment:.leading,spacing:4) {
                    Text(text(item["content"])).font(StudioTheme.font(12))
                    if let attachment = item["attachment"] as? JSON, !text(attachment["url"]).isEmpty {
                        NativeSubtitleAttachment(studio:studio,attachment:attachment)
                    }
                    ForEach(Array(jsonItems(item["attachments"]).enumerated()),id:\.offset) { _,attachment in
                        if !text(attachment["url"]).isEmpty {
                            NativeSubtitleAttachment(studio:studio,attachment:attachment)
                        }
                    }
                }.padding(14).frame(maxWidth:.infinity,alignment:text(item["role"]) == "user" ? .trailing : .leading).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:12))
            }
            ForEach(activeJobs,id:\.selfID) { job in
                VStack(alignment:.leading,spacing:12) {
                    Text(text(job["text"])).font(StudioTheme.font(12))
                    Text(taskLabel(text(job["status"]))).font(StudioTheme.font(10)).foregroundStyle(.secondary)
                    HStack {
                        if text(job["status"]) == "queued" { StudioButton(title:"优先处理") { Task { await studio.updateJob(job,action:"next") } } }
                        StudioButton(title:"取消指令") { Task { await studio.updateJob(job,action:"cancel") } }
                    }
                }.padding(14).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:12))
            }
        }
    }
}

private struct ReferenceAnalysisView: View {
    @ObservedObject var studio: NativeStudio
    let analysis: JSON

    var body: some View {
        let scenes = jsonItems(analysis["scenes"])
        let transcript = jsonItems(analysis["transcript"])
        let beats = jsonItems(analysis["beats"])
        let downbeats = beats.filter { $0["downbeat"] as? Bool == true }
        let titles = jsonItems(studio.project["titles"])
        VStack(alignment:.leading,spacing:20) {
            if let guidance = analysis["modelGuidance"] as? JSON {
                Text(L("AI 剪辑建议")).font(StudioTheme.font(14,.semibold))
                Text(text(guidance["summary"])).font(StudioTheme.font(12)).foregroundStyle(.secondary)
                ForEach(Array(jsonItems(guidance["scenes"]).enumerated()),id:\.offset) { _,item in
                    Text("镜头 \(Int(number(item["index"]))) · "+text(item["guidance"]))
                        .font(StudioTheme.font(12)).foregroundStyle(.secondary)
                }
            } else if text(analysis["modelGuidanceStatus"]) == "unavailable" {
                Text(L("AI 建议未生成，可继续使用本地分析结果。"))
                    .font(StudioTheme.font(12)).foregroundStyle(.secondary)
            }
            Text("镜头 · \(scenes.count)").font(StudioTheme.font(14,.semibold))
            LazyVStack(alignment:.leading,spacing:8) {
                ForEach(scenes.indices,id:\.self) { index in
                    let scene = scenes[index]
                    let start = number(scene["start"])
                    let end = number(scene["end"])
                    let labels = (scene["labels"] as? [String] ?? []).joined(separator:" · ")
                    analysisRow("镜头 \(index+1) · "+timecode(start)+" – "+timecode(end),
                        detail:labels,at:number(scene["keyframe"],start),cover:studio.file(text(scene["cover"])))
                }
            }
            if !titles.isEmpty {
                Text("画面文字 · \(titles.count)").font(StudioTheme.font(14,.semibold))
                LazyVStack(alignment:.leading,spacing:8) {
                    ForEach(titles,id:\.selfID) { title in
                        let start = number(title["start"])
                        analysisRow(timecode(start),detail:text(title["text"]),at:start)
                    }
                }
            }
            Text(L("口播文案")).font(StudioTheme.font(14,.semibold))
            if transcript.isEmpty {
                Text(status(text(analysis["transcriptStatus"]),empty:"未识别到口播",failure:"口播识别未完成"))
                    .font(StudioTheme.font(12)).foregroundStyle(.secondary)
            } else {
                LazyVStack(alignment:.leading,spacing:8) {
                    ForEach(transcript.indices,id:\.self) { index in
                        let segment = transcript[index]
                        let start = number(segment["start"])
                        analysisRow(timecode(start)+" – "+timecode(number(segment["end"])),detail:text(segment["text"]),at:start)
                    }
                }
            }
            Text(L("音乐节拍")).font(StudioTheme.font(14,.semibold))
            if beats.isEmpty {
                Text(status(text(analysis["beatStatus"]),empty:"未检测到节拍",failure:"音乐节拍分析未完成"))
                    .font(StudioTheme.font(12)).foregroundStyle(.secondary)
            } else {
                let bpm = number(analysis["bpm"])
                Text("\(beats.count) 个节拍 · \(downbeats.count) 个重拍"+(bpm > 0 ? " · \(Int(bpm.rounded())) BPM" : ""))
                    .font(StudioTheme.font(12)).foregroundStyle(.secondary)
                LazyVStack(alignment:.leading,spacing:8) {
                    ForEach(downbeats.indices,id:\.self) { index in
                        let time = number(downbeats[index]["time"])
                        analysisRow("重拍 \(index+1) · "+timecode(time),detail:"",at:time)
                    }
                }
            }
        }
    }

    private func status(_ value: String, empty: String, failure: String) -> String {
        switch value {
        case "noAudio": return "参考视频没有音轨"
        case "unavailable": return "缺少内置语音识别模型"
        case "done": return empty
        default: return failure
        }
    }

    private func analysisRow(_ label: String, detail: String, at time: Double, cover: URL? = nil) -> some View {
        Button {
            studio.sheet = nil
            studio.seek(time)
        } label: {
            HStack(alignment:.top,spacing:10) {
                if let cover {
                    LocalCover(url:cover).frame(width:54,height:36).clipped()
                        .clipShape(RoundedRectangle(cornerRadius:4)).accessibilityHidden(true)
                } else {
                    Image(systemName:"play.circle").font(.system(size:16))
                }
                VStack(alignment:.leading,spacing:4) {
                    Text(L(label)).font(StudioTheme.font(11,.semibold))
                    if !detail.isEmpty {
                        Text(detail).font(StudioTheme.font(12)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength:0)
            }.padding(10).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:8))
        }.buttonStyle(.plain)
    }
}
extension NativeStudio {
    func importSubtitle(_ url: URL) async throws {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let input = try String(contentsOf:url)
        guard let reply = await request("subtitle/import",["draftId":draftID,"version":version,"fileName":url.lastPathComponent,"input":input],progress:"正在导入字幕") else { return }
        edited()
        let warnings = ((reply["result"] as? JSON)?["warnings"] as? [String] ?? []).joined(separator:"\n")
        if warnings.isEmpty { toast = "字幕已添加到独立轨道" }
        else { error = "字幕已添加到独立轨道。\n" + warnings }
    }
    @discardableResult func importFile(_ url: URL) async throws -> String {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard !draftID.isEmpty else { throw LocalError("请先创建或打开草稿。") }
        let bytes = try Data(contentsOf:url)
        guard bytes.count <= 160*1024*1024 else { throw LocalError("单个文件最多 160 MB。") }
        let id = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
        _ = try await library.handle(["operation":"beginUpload","draftId":draftID,"fileId":id,"name":url.lastPathComponent])
        do {
            for offset in stride(from:0,to:bytes.count,by:512*1024) {
                _ = try await library.handle(["operation":"appendUpload","fileId":id,"bytes":bytes.subdata(in:offset..<min(offset+512*1024,bytes.count)).base64EncodedString()])
            }
            let asset = try await library.handle(["operation":"finishUpload","fileId":id]) as? JSON ?? [:]
            guard await request("assets/import",["assets":[asset]]) != nil else {
                library.discardPhotos(draft:draftID,names:[text(asset["file"])])
                throw LocalError(error.nilIfEmpty ?? "导入素材失败。")
            }
            toast = asset["imageAdapted"] as? Bool == true ? "图片已自动适配后导入。" : "素材已添加，可用于替换、画中画或配乐"
            return text(asset["id"])
        } catch {
            _ = try? await library.handle(["operation":"cancelUpload","fileId":id]); throw error
        }
    }
}
struct StudioFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration.font(StudioTheme.font(13)).padding(14).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:10)).overlay(RoundedRectangle(cornerRadius:10).stroke(StudioTheme.line,lineWidth:0.5))
    }
}
struct ModelSettings: View {
    private enum Field: Hashable { case endpoint, key, edit, vision }
    private struct FieldFrames: PreferenceKey {
        static var defaultValue: [Field:CGRect] = [:]
        static func reduce(value: inout [Field:CGRect],nextValue: () -> [Field:CGRect]) {
            value.merge(nextValue(),uniquingKeysWith:{ _,next in next })
        }
    }
    @ObservedObject var studio: NativeStudio
    @State private var endpoint = ""
    @State private var key = ""
    @State private var edit = ""
    @State private var vision = ""
    @State private var models: [String] = []
    @State private var message = ""
    @State private var modelMessage = ""
    @State private var savedEndpoint = ""
    @State private var savedKey = false
    @State private var keyVisible = false
    @State private var revealingKey = false
    @State private var loadingModels = false
    @State private var testing = false
    @State private var saving = false
    @State private var visible = false
    @State private var dropdown: Field?
    @State private var modelRevision = 0
    @State private var modelTask: Task<Void,Never>?
    @State private var fieldFrames: [Field:CGRect] = [:]
    @State private var manualField = Field.edit
    @State private var manualID = ""
    @State private var manualInput = false
    @FocusState private var focus: Field?
    private var bodyData: JSON { ["endpoint":endpoint,"key":key,"edit":edit,"vision":vision] }
    private var canUseSavedKey: Bool { savedKey && normalized(endpoint) == normalized(savedEndpoint) }
    private var canLoadModels: Bool { !endpoint.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && (!key.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || canUseSavedKey) }
    var body: some View {
        GeometryReader { geometry in settingsForm(compact:geometry.size.height < 640,availableHeight:geometry.size.height) }
    }
    private func settingsForm(compact: Bool,availableHeight: CGFloat) -> some View {
        VStack(alignment:.leading,spacing:compact ? 6 : 14) {
            if !studio.modelSetupReason.isEmpty || !compact {
                Text(L(studio.modelSetupReason.isEmpty ? "连接支持工具调用的 Chat Completions 模型。" : studio.modelSetupReason))
                    .font(StudioTheme.font(compact ? 10 : 12)).foregroundStyle(.secondary)
            }
            VStack(alignment:.leading,spacing:6) {
                Text(L("服务地址")).font(StudioTheme.font(11)).foregroundStyle(.secondary)
                TextField("https://api.example.com/v1",text:$endpoint).focused($focus,equals:.endpoint)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .font(StudioTheme.font(12)).padding(.horizontal,12).frame(height:44).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:10))
                    .overlay(RoundedRectangle(cornerRadius:10).stroke(StudioTheme.line,lineWidth:0.5))
                    .accessibilityIdentifier("settings.endpoint")
            }
            VStack(alignment:.leading,spacing:6) {
                Text("API Key").font(StudioTheme.font(11)).foregroundStyle(.secondary)
                HStack(spacing:0) {
                    Group {
                        if keyVisible { TextField(L(canUseSavedKey ? "已保存，留空沿用" : "输入 API Key"),text:$key) }
                        else { SecureField(L(canUseSavedKey ? "已保存，留空沿用" : "输入 API Key"),text:$key) }
                    }.focused($focus,equals:.key).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(StudioTheme.font(12)).padding(.leading,12).accessibilityIdentifier("settings.key")
                    Button { Task { await toggleKey() } } label: {
                        Group {
                            if revealingKey { ProgressView().scaleEffect(0.75) }
                            else { Image(systemName:keyVisible ? "eye.slash" : "eye").font(.system(size:16)) }
                        }.frame(width:44,height:44).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(revealingKey).accessibilityLabel(L(keyVisible ? "隐藏 API Key" : "显示 API Key"))
                }.background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:10))
                    .overlay(RoundedRectangle(cornerRadius:10).stroke(StudioTheme.line,lineWidth:0.5))
            }
            HStack(alignment:.top,spacing:8) {
                if loadingModels { ProgressView().scaleEffect(0.7).frame(width:16,height:16) }
                Text(L(modelMessage.isEmpty ? "填好地址和 API Key 后自动获取模型，也可手动填写 ID。" : modelMessage))
                    .font(StudioTheme.font(10)).foregroundStyle(.secondary).lineLimit(2).frame(maxWidth:.infinity,alignment:.leading)
                if canLoadModels {
                    Button(L(models.isEmpty ? "重试" : "刷新")) { refreshModels(immediate:true) }
                        .font(StudioTheme.font(11)).frame(minWidth:44,minHeight:28).buttonStyle(.plain).disabled(loadingModels)
                }
            }.frame(height:32,alignment:.top)
            modelField("剪辑模型 ID",value:$edit,field:.edit,placeholder:"选择或输入模型 ID",availableHeight:availableHeight)
                .zIndex(dropdown == .edit ? 2 : 0)
            modelField("视觉模型 ID（可选）",value:$vision,field:.vision,placeholder:"选择或输入，可留空",availableHeight:availableHeight)
                .zIndex(dropdown == .vision ? 2 : 0)
            StudioButton(title:testing ? "正在测试剪辑能力…" : "测试剪辑能力") { Task { await testModel() } }
                .disabled(testing || saving || edit.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            Text(message).font(StudioTheme.font(11)).foregroundStyle(.secondary).lineLimit(3)
                .frame(maxWidth:.infinity,minHeight:compact ? 24 : 38,alignment:.topLeading)
            Spacer(minLength:0)
            StudioButton(title:saving ? "正在保存…" : "保存配置",primary:true) { Task { await save() } }
                .disabled(saving || endpoint.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || (edit.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && vision.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty))
        }.coordinateSpace(name:"settings.form")
            .onPreferenceChange(FieldFrames.self) { fieldFrames = $0 }
            .alert(L(manualField == .vision ? "手动输入视觉模型 ID" : "手动输入剪辑模型 ID"),isPresented:$manualInput) {
                TextField(L("模型 ID"),text:$manualID).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("settings.model.manual")
                Button(L("取消"),role:.cancel) { }
                Button(L("使用")) {
                    let value = manualID.trimmingCharacters(in:.whitespacesAndNewlines)
                    if manualField == .edit { edit = value } else { vision = value }
                }
            }
            .disabled(saving).submitLabel(.done).onSubmit { focus = nil; dropdown = nil }.onAppear {
            visible = true
            let config = studio.state["config"] as? JSON ?? [:]
            endpoint = text(config["endpoint"]); savedEndpoint = endpoint
            savedKey = config["keySaved"] as? Bool == true
            edit = text(config["edit"]); vision = text(config["vision"])
            refreshModels()
        }.onDisappear {
            visible = false; modelRevision += 1; modelTask?.cancel()
        }.onChange(of:endpoint) { _ in refreshModels() }
            .onChange(of:key) { _ in refreshModels() }
            .onChange(of:edit) { _ in message = "" }
            .onChange(of:vision) { _ in message = "" }
            .onChange(of:focus) { field in
                if field != nil { dropdown = nil }
            }
    }
    private func modelField(_ label: String,value: Binding<String>,field: Field,placeholder: String,availableHeight: CGFloat) -> some View {
        let desiredHeight = CGFloat(max(1,min(5,models.count)))*44
        let frame = fieldFrames[field] ?? .zero
        let below = max(0,availableHeight-frame.maxY-4)
        let above = max(0,frame.minY-4)
        let opensUp = below < desiredHeight+44 && above > below
        let listHeight = min(desiredHeight,max(44,(opensUp ? above : below)-45))
        return VStack(alignment:.leading,spacing:6) {
            Text(L(label)).font(StudioTheme.font(11)).foregroundStyle(.secondary)
            Button {
                let opening = dropdown != field
                focus = nil
                dropdown = opening ? field : nil
            } label: {
                HStack(spacing:0) {
                    Text(value.wrappedValue.isEmpty ? L(placeholder) : value.wrappedValue)
                        .font(StudioTheme.font(12)).foregroundStyle(value.wrappedValue.isEmpty ? Color.secondary : Color.primary)
                        .lineLimit(1).truncationMode(.middle).padding(.leading,12)
                    Spacer(minLength:0)
                    Image(systemName:dropdown == field ? "chevron.up" : "chevron.down").font(.system(size:12)).frame(width:44,height:44)
                }.contentShape(Rectangle())
            }.frame(height:44).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:10))
                .buttonStyle(.plain).accessibilityLabel(L(field == .edit ? "选择剪辑模型" : "选择视觉模型"))
                .accessibilityValue(value.wrappedValue).accessibilityIdentifier(field == .edit ? "settings.edit" : "settings.vision")
                .overlay(RoundedRectangle(cornerRadius:10).stroke(StudioTheme.line,lineWidth:0.5))
                .background(GeometryReader { proxy in
                    Color.clear.preference(key:FieldFrames.self,value:[field:proxy.frame(in:.named("settings.form"))])
                })
                .overlay(alignment:opensUp ? .bottom : .top) {
                    if dropdown == field {
                        VStack(spacing:0) {
                            ScrollView(.vertical,showsIndicators:true) {
                                LazyVStack(spacing:0) {
                                    if models.isEmpty {
                                        Text(L(loadingModels ? "正在获取模型…" : "可手动输入模型 ID")).font(StudioTheme.font(11)).foregroundStyle(.secondary).frame(maxWidth:.infinity,minHeight:44)
                                    }
                                    ForEach(models,id:\.self) { model in
                                        Button {
                                            value.wrappedValue = model; dropdown = nil; focus = nil
                                        } label: {
                                            HStack(spacing:8) {
                                                Text(model).lineLimit(1).truncationMode(.middle)
                                                Spacer(minLength:0)
                                                if value.wrappedValue == model { Image(systemName:"checkmark") }
                                            }.font(StudioTheme.font(11)).padding(.horizontal,12).frame(height:44).frame(maxWidth:.infinity).contentShape(Rectangle())
                                        }.buttonStyle(.plain)
                                    }
                                }
                            }.frame(height:listHeight)
                            Rectangle().fill(StudioTheme.line).frame(height:0.5)
                            Button {
                                focus = nil; dropdown = nil
                                manualField = field; manualID = value.wrappedValue; manualInput = true
                            } label: {
                                Label(L("手动输入模型 ID"),systemImage:"keyboard").font(StudioTheme.font(11))
                                    .frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier(field == .edit ? "settings.edit.manual" : "settings.vision.manual")
                        }
                            .background(StudioTheme.raised,in:RoundedRectangle(cornerRadius:10))
                            .overlay(RoundedRectangle(cornerRadius:10).stroke(StudioTheme.line,lineWidth:0.5))
                            .clipShape(RoundedRectangle(cornerRadius:10)).offset(y:opensUp ? -48 : 48)
                    }
                }
        }
    }
    private func normalized(_ address: String) -> String {
        var value = address.trimmingCharacters(in:.whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        if value.hasSuffix("/chat/completions") { value.removeLast("/chat/completions".count) }
        return value
    }
    private func refreshModels(immediate: Bool = false) {
        modelTask?.cancel(); modelRevision += 1
        let revision = modelRevision
        models = []; modelMessage = ""; message = ""; dropdown = nil
        guard visible && canLoadModels else { loadingModels = false; return }
        let data = bodyData
        loadingModels = true; modelMessage = "正在获取模型列表…"
        modelTask = Task {
            do {
                if !immediate { try await Task.sleep(nanoseconds:550_000_000) }
                let result = try await studio.engine.call("models",data)
                guard !Task.isCancelled,visible,revision == modelRevision else { return }
                models = result["models"] as? [String] ?? []
                modelMessage = models.isEmpty ? "没有返回模型，可手动填写模型 ID。" : L("已获取 %d 个模型", models.count)
                loadingModels = false
            } catch {
                guard !Task.isCancelled,visible,revision == modelRevision else { return }
                loadingModels = false; modelMessage = error.localizedDescription
            }
        }
    }
    private func toggleKey() async {
        guard !keyVisible,key.isEmpty,canUseSavedKey else { keyVisible.toggle(); return }
        let revision = modelRevision
        revealingKey = true
        defer { revealingKey = false }
        do {
            let result = try await studio.engine.call("config/key")
            guard visible,revision == modelRevision,key.isEmpty else { return }
            key = text(result["key"])
            keyVisible = true
        } catch { if visible,revision == modelRevision { message = error.localizedDescription } }
    }
    private func testModel() async {
        focus = nil; dropdown = nil; testing = true; message = ""
        let revision = modelRevision,selected = edit
        var data = bodyData; data["kind"] = "edit"
        defer { testing = false }
        do {
            let result = try await studio.engine.call("test",data)
            guard visible,revision == modelRevision,selected == edit else { return }
            message = text(result["message"])
        } catch { if visible,revision == modelRevision,selected == edit { message = error.localizedDescription } }
    }
    private func save() async {
        focus = nil; dropdown = nil; saving = true; message = ""
        defer { saving = false }
        do {
            let result = try await studio.engine.call("config",bodyData)
            if let state = result["state"] as? JSON { studio.accept(state) }
            studio.modelSetupReason = ""
            studio.toast = "模型配置已保存"
            if visible,studio.sheet == "settings" { studio.sheet = nil }
        } catch { if visible { message = error.localizedDescription } }
    }
}
struct NativeHelp: View {
    @ObservedObject var studio: NativeStudio
    @State private var entries: [JSON] = []
    @State private var query = ""
    @State private var group = "全部"
    @State private var loading = false
    @State private var loadError = ""
    private var categories: [String] { ["全部"]+Array(Set(entries.map { text($0["group"]) }.filter { !$0.isEmpty })).sorted() }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            VStack(alignment:.leading,spacing:12) {
                Text(L(studio.selected == nil ? "说清楚哪一段、怎么改、想要什么效果。" : "当前选中的素材会作为 AI 的编辑范围。")).font(StudioTheme.font(12)).foregroundStyle(.secondary)
                TextField(L("搜索变速、裁剪、音量…"),text:$query).textFieldStyle(StudioFieldStyle())
                    .accessibilityIdentifier("help.search")
                ScrollViewReader { proxy in
                    ScrollView(.horizontal,showsIndicators:false) {
                        HStack(spacing:8) {
                            ForEach(categories,id:\.self) { category in
                                Button { withAnimation(.easeInOut(duration:0.2)) { group = category } } label: {
                                    Text(L(category)).font(StudioTheme.font(11)).padding(.horizontal,16).frame(minHeight:44)
                                        .background(group == category ? StudioTheme.raised : StudioTheme.surface,in:Capsule()).contentShape(Capsule())
                                }.buttonStyle(.plain).id(category).accessibilityIdentifier("help.category."+category)
                            }
                        }
                    }.onChange(of:group) { category in withAnimation(.easeInOut(duration:0.2)) { proxy.scrollTo(category,anchor:.center) } }
                }.frame(height:44)
            }.padding(.horizontal,20).padding(.top,16).padding(.bottom,12)
            if loading { ProgressView(L("正在读取示例…")).font(StudioTheme.font(12)).frame(maxWidth:.infinity,maxHeight:.infinity) }
            else if !loadError.isEmpty {
                VStack(spacing:14) {
                    Text(L(loadError)).font(StudioTheme.font(12)).foregroundStyle(.secondary)
                    Button(L("重试")) { Task { await load() } }.font(StudioTheme.font(12)).frame(minWidth:70,minHeight:44)
                }.padding(20).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                TabView(selection:$group) {
                    ForEach(categories,id:\.self) { category in
                        ScrollView(.vertical,showsIndicators:true) {
                            LazyVStack(alignment:.leading,spacing:14) {
                                let items = filtered(category)
                                if items.isEmpty { Text(L("没有符合条件的示例")).font(StudioTheme.font(12)).foregroundStyle(.secondary).frame(maxWidth:.infinity).padding(.vertical,48) }
                                ForEach(Array(items.enumerated()),id:\.offset) { _,item in helpCard(item) }
                            }.padding(.horizontal,20).padding(.bottom,20)
                        }.scrollDismissesKeyboard(.interactively).tag(category)
                    }
                }.tabViewStyle(.page(indexDisplayMode:.never))
            }
        }.task { await load() }
    }
    private func filtered(_ category: String) -> [JSON] {
        entries.filter { item in
            (category == "全部" || text(item["group"]) == category) &&
            (query.isEmpty || (L(text(item["title"]))+" "+L(text(item["prompt"]))).localizedCaseInsensitiveContains(query))
        }
    }
    private func load() async {
        loading = true; loadError = ""
        defer { loading = false }
        do {
            let result = try await studio.engine.call("help",["targetId":studio.selectedID])
            guard !Task.isCancelled else { return }
            entries = jsonItems(result["entries"])
            if !categories.contains(group) { group = "全部" }
            if let item = entries.first(where:{ text($0["title"]) == studio.helpTopic }) { group = text(item["group"]) }
        } catch { if !Task.isCancelled { loadError = error.localizedDescription } }
    }
    private func helpCard(_ item: JSON) -> some View {
        VStack(alignment:.leading,spacing:12) {
            Text(L(text(item["title"]))).font(StudioTheme.font(14,.semibold))
            if let gesture = item["gesture"] as? String { Text(L(gesture)).font(StudioTheme.font(11)).foregroundStyle(.secondary) }
            HStack(spacing:8) {
                helpFrame(text(item["before"]),"当前状态")
                Image(systemName:"arrow.right").font(.system(size:12)).foregroundStyle(.secondary)
                helpFrame(text(item["after"]),"目标效果")
            }
            Text(L(text(item["prompt"]))).font(StudioTheme.font(12)).lineSpacing(4)
            if item["available"] as? Bool == true {
                StudioButton(title:studio.path.isEmpty ? "选素材，试着剪" : "用这句话",primary:true) {
                    let prompt = L(text(item["prompt"]))
                    let fromHome = studio.path.isEmpty
                    studio.input = prompt; studio.mode = "对话剪辑"; studio.sheet = nil
                    if fromHome {
                        Task {
                            // Let the help sheet finish dismissing before presenting the album.
                            try? await Task.sleep(nanoseconds:400_000_000)
                            await studio.beginCreation(prompt:prompt)
                        }
                    }
                }
            } else { Text(L(text(item["reason"]).nilIfEmpty ?? "效果教学 · 当前剪辑引擎尚未接入")).font(StudioTheme.font(10)).foregroundStyle(.secondary) }
        }.padding(15).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:14))
    }
    private func helpFrame(_ caption: String,_ label: String) -> some View {
        VStack(alignment:.leading,spacing:7) {
            LocalCover(url:studio.file(studio.cover(studio.selected ?? studio.shots.first))).frame(height:80).clipShape(RoundedRectangle(cornerRadius:6))
                .overlay(alignment:.bottom) { Text(L(caption)).font(StudioTheme.font(9)).padding(5).frame(maxWidth:.infinity).background(.black.opacity(0.65)) }
            Text(L(label)).font(StudioTheme.font(9)).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity)
    }
}
struct NativeTrial: View {
    @ObservedObject var studio: NativeStudio
    @State private var revision = ""
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            NativePlayer(player:studio.player).aspectRatio(9/16,contentMode:.fit).frame(maxHeight:430).background(.black).clipShape(RoundedRectangle(cornerRadius:10))
            StudioButton(title:studio.playing ? "暂停" : "播放") { studio.togglePlay() }
            if let trial = studio.trial {
                let changes = trial["changes"] as? [String] ?? []
                if !changes.isEmpty { Text(L("本次修改：%@", changes.map { L($0) }.joined(separator:L("、")))).font(StudioTheme.font(12)) }
                let status = text(trial["qualityStatus"])
                let warnings = jsonItems(trial["qualityWarnings"])
                if status == "checked" && warnings.isEmpty { Text(L("成片抽样检查未发现提示。") ).font(StudioTheme.font(11)).foregroundStyle(.secondary) }
                ForEach(Array(warnings.enumerated()),id:\.offset) { _,warning in
                    if let seconds = ((warning["actualTime"] ?? warning["requestedTime"]) as? NSNumber)?.doubleValue, seconds.isFinite, seconds >= 0 {
                        Button {
                            studio.player.seek(to:CMTime(seconds:seconds,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero)
                        } label: {
                            Label(String(format:"%.2f 秒  %@",seconds,text(warning["message"])),systemImage:"play.circle")
                                .font(StudioTheme.font(11)).foregroundStyle(.orange)
                        }.buttonStyle(.plain)
                    } else {
                        Text(text(warning["message"])).font(StudioTheme.font(11)).foregroundStyle(.orange)
                    }
                }
            }
            HStack {
                StudioButton(title:"放弃试剪") { Task { await studio.decide("discard"); studio.sheet = nil } }
                StudioButton(title:"应用到作品",primary:true) { Task { await studio.decide("apply"); if studio.trial == nil { studio.sheet = nil } } }
            }
            TextField(L("继续修改，例如再快一点…"),text:$revision,axis:.vertical).textFieldStyle(StudioFieldStyle())
            StudioButton(title:"发送修改") { Task { await studio.decide("revise",text:revision); if studio.trial == nil { studio.sheet = nil } } }.disabled(revision.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }.onDisappear { studio.player.pause(); studio.showOriginal = false; studio.trialOnly = false; studio.syncPlayer() }
    }
}
struct NativeAudioTrack: View {
    @ObservedObject var studio: NativeStudio
    let audio: JSON
    @State private var volume = 100.0
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Text(text(audio["label"])).font(StudioTheme.font(12,.semibold))
            Text("起点 \(timecode(number(audio["start"])/1000)) · 时长 \(timecode(number(audio["duration"])/1000))").font(StudioTheme.font(10)).foregroundStyle(.secondary)
            HStack { Text(L("音量")); Spacer(); Text("\(Int(volume))%").monospacedDigit() }.font(StudioTheme.font(11))
            Slider(value:$volume,in:0...100,onEditingChanged:{ editing in
                if !editing { Task { _ = await studio.manual("edit_audio",["audio_id":text(audio["id"]),"volume":volume]) } }
            }).accessibilityLabel(L("独立音轨音量"))
            StudioButton(title:"删除音轨") { Task { _ = await studio.manual("edit_audio",["audio_id":text(audio["id"]),"remove":true]) } }
        }.padding(14).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:12))
            .onAppear { volume = number(audio["volume"],100) }
    }
}
