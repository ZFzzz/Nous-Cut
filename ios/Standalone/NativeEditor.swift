import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct NativeEditor: View {
    @ObservedObject var studio: NativeStudio
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var inputFocused: Bool
    @State private var dragging = ""
    @State private var answer = ""
    @State private var trimDelta: CGFloat = 0
    @State private var targetSelection: NativeTargetRequest?
    @State private var targetSubmitting = false
    @State private var fullscreen = false
    @State private var inspectorOpen = false
    private var ai: Bool { studio.mode == "对话剪辑" }
    var body: some View {
        VStack(spacing:0) {
            header
            preview.frame(maxWidth:.infinity,minHeight:120,maxHeight:.infinity).padding(.horizontal,10).accessibilityIdentifier("editor.preview")
            transport
            timeline
            if ai {
                HStack {
                    if let selected = studio.selected {
                        Text(L("当前范围 · ")+text(selected["label"])).font(StudioTheme.font(10)).foregroundStyle(.secondary).lineLimit(1)
                        Button(L("取消选择")) { studio.selectedID = "" }.font(StudioTheme.font(10))
                    }
                    Spacer()
                    Button { studio.showHelp() } label: { HStack(spacing:4) { Text(L("怎么和 AI 说")); Image(systemName:"questionmark.circle") } }.font(StudioTheme.font(11))
                }.frame(height:37).padding(.horizontal,15)
                composer
            } else { NativeToolDock(studio:studio,inspectorOpen:$inspectorOpen) }
        }
        .background(StudioTheme.background)
        .fullScreenCover(isPresented:$fullscreen) {
            ZStack(alignment:.topTrailing) {
                Color.black.ignoresSafeArea()
                NativePlayer(player:studio.player).ignoresSafeArea()
                Button { fullscreen = false } label: {
                    Image(systemName:"arrow.down.right.and.arrow.up.left").font(.system(size:20)).foregroundStyle(.white).frame(width:48,height:48).background(.black.opacity(0.5),in:Circle())
                }.padding()
            }.preferredColorScheme(.dark)
        }
        .sheet(item:$targetSelection) { target in
            NavigationStack {
                ScrollView {
                    NativeTargetSelection(url:target.url,video:target.video,seconds:target.seconds,purpose:target.purpose,selectRegion:{ image,points in
                        try await selectTargetRegion(target,image:image,points:points)
                    }) { data,strokes in
                        Task { await submitTarget(target,data:data,strokes:strokes) }
                    }.padding(18).disabled(targetSubmitting)
                    if targetSubmitting { ProgressView(L("正在保存选区")).padding() }
                }.background(StudioTheme.background).foregroundStyle(.white)
                    .navigationTitle(L(target.purpose == "erase" ? "选择消除目标" : target.purpose == "refine" ? "画笔精修" : "选择抠像目标"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement:.cancellationAction) { Button(L("取消")) { targetSelection = nil } } }
            }.preferredColorScheme(.dark).interactiveDismissDisabled()
        }
        .background(NativePageGestures(enabled:studio.sheet == nil,
            dismissKeyboard:{ inputFocused = false },onBack:{ studio.player.pause(); dismiss() }))
        .toolbar(.hidden,for:.navigationBar)
        .onDisappear { studio.cancelDictation(clearResumeIntent:true); studio.player.pause() }
        .onChange(of:studio.mode) { _ in
            inputFocused = false; studio.cancelDictation()
            if ai { studio.requireEditModel() }
        }
        .onChange(of:studio.path) { _ in inputFocused = false; studio.cancelDictation(clearResumeIntent:true) }
        .onChange(of:studio.sheet) { value in if value != nil { inputFocused = false; studio.cancelDictation() } }
        .onChange(of:scenePhase) { value in
            if value == .background { studio.cancelDictation(clearResumeIntent:true) }
            else if value == .active { studio.resumePendingDictationPlayback() }
        }
        .task {
            await studio.loadConcatTools()
            if ai { studio.requireEditModel() }
        }
    }
    private var header: some View {
        HStack(spacing:8) {
            StudioIcon(name:"chevron.left",label:"返回") { studio.player.pause(); dismiss() }
            HStack(spacing:2) {
                ForEach(["自由剪辑","对话剪辑"],id:\.self) { mode in
                    Button { studio.mode = mode } label: {
                        Text(L(mode)).font(StudioTheme.font(11,.semibold)).padding(.horizontal,11).frame(height:29)
                            .foregroundStyle(studio.mode == mode ? .white : .secondary)
                            .background(studio.mode == mode ? StudioTheme.raised : .clear,in:Capsule())
                    }.buttonStyle(.plain).accessibilityAddTraits(studio.mode == mode ? .isSelected : [])
                }
            }.padding(3).background(StudioTheme.surface,in:Capsule()).overlay(Capsule().stroke(StudioTheme.line,lineWidth:0.5))
            Spacer(minLength:0)
            if studio.project["referenceAnalysis"] is JSON {
                StudioIcon(name:"list.bullet.rectangle",label:"参考分析") {
                    inputFocused = false
                    studio.player.pause()
                    studio.sheet = "reference-analysis"
                }
            }
            Button { inputFocused = false; studio.sheet = "export" } label: {
                Text(L("导出")).font(StudioTheme.font(11,.semibold)).padding(.horizontal,13).frame(height:34)
                    .background(Color(red:1,green:0.15,blue:0.28),in:RoundedRectangle(cornerRadius:8))
            }.buttonStyle(.plain).accessibilityIdentifier("editor.export")
        }.padding(.trailing,12).frame(height:48)
    }
    private var preview: some View {
        GeometryReader { geometry in
            ZStack(alignment:.bottom) {
                Color.black
                if studio.player.currentItem != nil && !studio.processing {
                    NativePlayer(player:studio.player).accessibilityLabel(L("成片预览"))
                } else {
                    LocalCover(url:studio.file(studio.cover(studio.selected ?? studio.shots.first)),fit:true)
                        .aspectRatio(number(studio.project["canvas"].flatMap { ($0 as? JSON)?["width"] },720)/number((studio.project["canvas"] as? JSON)?["height"],1280),contentMode:.fit)
                }
                if studio.processing {
                    ProcessingScene(studio:studio)
                } else {
                    if !studio.busy.isEmpty {
                        HStack { ProgressView().scaleEffect(0.7); Text(L(studio.busy)).font(StudioTheme.font(10)) }
                            .padding(8).background(.black.opacity(0.6),in:Capsule()).padding(8)
                    }
                    if let job = studio.job,text(job["status"]) == "question" {
                        ScrollView { question(job) }
                            .frame(height:max(0,geometry.size.height-68)).padding(12).padding(.bottom,44)
                    } else if let trial = studio.trial {
                        trialControls(trial).padding(12).padding(.bottom,44)
                    } else if let job = studio.job,text(job["status"]) == "failed" {
                        VStack(alignment:.leading,spacing:12) {
                            Text(L(text(job["error"]))).font(StudioTheme.font(12))
                            HStack { StudioButton(title:"重试",primary:true) { Task { await studio.updateJob(job,action:"retry") } }; StudioButton(title:"取消") { Task { await studio.updateJob(job,action:"cancel") } } }
                        }.padding(14).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:14)).padding(12).padding(.bottom,44)
                    }
                }
            }.frame(width:geometry.size.width,height:geometry.size.height).clipShape(RoundedRectangle(cornerRadius:5))
        }
    }
    private var transport: some View {
        ZStack {
            HStack(spacing:0) {
                Text(timecode(studio.playhead)+" / "+timecode(studio.total)).font(StudioTheme.font(11)).monospacedDigit().foregroundStyle(.secondary)
                Spacer(minLength:0)
                StudioIcon(name:"arrow.uturn.backward",label:"撤销") { Task { if await studio.request("undo") != nil { studio.edited() } } }.disabled(studio.state["undo"] as? Bool != true)
                StudioIcon(name:"arrow.uturn.forward",label:"重做") { Task { if await studio.request("redo") != nil { studio.edited() } } }.disabled(studio.state["redo"] as? Bool != true)
                StudioIcon(name:"arrow.up.left.and.arrow.down.right",label:"全屏预览") { fullscreen = true }
            }.padding(.leading,12).padding(.trailing,2)
            StudioIcon(name:studio.playing ? "pause.fill" : "play.fill",label:studio.playing ? "暂停预览" : "播放预览") { studio.togglePlay() }
        }.frame(height:44)
    }
    @ViewBuilder private var timeline: some View {
        if studio.usesConcat {
            NativeConcatTimeline(studio:studio,compact:ai)
                .frame(maxHeight:inspectorOpen && !ai ? 125 : nil)
                .padding(.bottom,4)
        }
        else { legacyTimeline }
    }
    private var legacyTimeline: some View {
        VStack(spacing:6) {
            HStack {
                ForEach(0..<4) { i in Text(timecode(studio.total*Double(i)/3)).font(StudioTheme.font(9)).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:i == 3 ? .trailing : .leading) }
            }.padding(.horizontal,12)
            TimelineScrubber(value:Binding(get:{ studio.playhead },set:{ studio.seek($0) }),duration:studio.total).padding(.horizontal,11).frame(height:15).accessibilityLabel(L("播放位置"))
            if let analysis = studio.project["referenceAnalysis"] as? JSON {
                let downbeats = jsonItems(analysis["beats"]).filter { $0["downbeat"] as? Bool == true }
                if !downbeats.isEmpty {
                    GeometryReader { geometry in
                        Path { path in
                            for beat in downbeats {
                                let x = CGFloat(number(beat["time"])/studio.total)*geometry.size.width
                                path.move(to:CGPoint(x:x,y:0))
                                path.addLine(to:CGPoint(x:x,y:geometry.size.height))
                            }
                        }.stroke(StudioTheme.silver.opacity(0.65),lineWidth:1)
                    }.padding(.horizontal,12).frame(height:5).accessibilityHidden(true)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:5) {
                        ForEach(Array(studio.shots.enumerated()),id:\.element.selfID) { index,shot in
                            clip(shot,index:index)
                        }
                        Button { inputFocused = false; Task { await studio.photos() } } label: { Image(systemName:"plus").frame(width:44,height:52).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:5)) }.buttonStyle(.plain).accessibilityLabel(L("添加素材"))
                    }.padding(.horizontal,12)
                }.frame(height:54)
                .onChange(of:studio.selectedID) { id in withAnimation(.easeOut(duration:0.2)) { proxy.scrollTo(id,anchor:.center) } }
            }
            if studio.shots.contains(where:{ number($0["volume"],100)>0 && studio.asset(for:$0)?["hasAudio"] as? Bool == true }) || !jsonItems(studio.project["audioClips"]).isEmpty {
                HStack(spacing:7) {
                    Image(systemName:"music.note").font(.system(size:10)); Text(L("原声")).font(StudioTheme.font(9)); Rectangle().fill(.white.opacity(0.18)).frame(height:1)
                    let beats = studio.selected?["beats"] as? [Double] ?? []
                    if !beats.isEmpty { Text(L("%d 个节拍", beats.count)).font(StudioTheme.font(9)) }
                    Button { studio.sheet = "audio" } label: { Image(systemName:"slider.horizontal.3").font(.system(size:11)).frame(width:35,height:24) }.buttonStyle(.plain).accessibilityLabel(L("音轨设置"))
                }.foregroundStyle(.secondary).padding(.horizontal,12).frame(height:25).background(StudioTheme.surface).padding(.horizontal,12)
            }
        }.padding(.bottom,4)
    }
    private func clip(_ shot: JSON,index: Int) -> some View {
        let id = text(shot["id"])
        let chosen = studio.selectedID == id
        let width = CGFloat(max(74,min(190,number(shot["duration"])/1000*29)))
        return Button {
            studio.selectedID = chosen && ai ? "" : id
            studio.seek(studio.shotStart(id))
        } label: {
            LocalCover(url:studio.file(studio.cover(shot))).frame(width:max(35,width+(chosen ? trimDelta : 0)),height:48)
                .overlay(alignment:.bottomLeading) { Text(String(format:"%02d",index+1)).font(StudioTheme.font(9,.semibold)).padding(4).background(.black.opacity(0.55),in:RoundedRectangle(cornerRadius:3)) }
                .overlay(alignment:.bottomTrailing) { Text(String(format:"%.1fs",number(shot["duration"])/1000)).font(StudioTheme.font(8)).padding(3).background(.black.opacity(0.45)) }
                .overlay {
                    if chosen {
                        RoundedRectangle(cornerRadius:3).stroke(.white,lineWidth:2)
                        HStack {
                            trimHandle(shot,leading:true)
                            Spacer()
                            trimHandle(shot,leading:false)
                        }
                    }
                }.clipShape(RoundedRectangle(cornerRadius:3)).padding(2)
        }.buttonStyle(.plain).id(id).accessibilityLabel("第 \(index+1) 段，\(String(format:"%.1f",number(shot["duration"])/1000)) 秒")
            .onDrag { dragging = id; return NSItemProvider(object:id as NSString) }
            .onDrop(of:[UTType.text],isTargeted:nil) { providers in
                guard let first = providers.first else { return false }
                first.loadObject(ofClass:NSString.self) { value,_ in
                    guard let source = value as? String else { return }
                    Task { @MainActor in await studio.swap(source,id) }
                }; return true
            }
    }
    private func trimHandle(_ shot: JSON,leading: Bool) -> some View {
        RoundedRectangle(cornerRadius:1).fill(.white).frame(width:5,height:24).padding(.horizontal,3).frame(width:20,height:48).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:5).onChanged { trimDelta = leading ? -$0.translation.width : $0.translation.width }.onEnded { value in
                let delta = Double(value.translation.width)/29
                trimDelta = 0
                guard !studio.isTemplate else { studio.sheet = "tool:时长"; return }
                var args: JSON = ["duration":max(0.2,number(shot["duration"])/1000+(leading ? -delta : delta))]
                if leading,studio.asset(for:shot).map({ text($0["kind"]) == "video" }) == true { args["offset"] = max(0,number(shot["offset"])/1000+delta) }
                Task { _ = await studio.edit(args) }
            }).accessibilityLabel(leading ? "拖动片段起点" : "拖动片段终点")
    }
    private var composer: some View {
        HStack(alignment:.bottom,spacing:5) {
            NativeHoldToTalk(active:studio.recording,processing:studio.dictationProcessing,
                begin:{ inputFocused = false; studio.beginDictation() },
                finish:{ studio.finishDictation() },cancel:{ studio.cancelDictation() },
                updateCancellation:{ studio.updateDictationCancellation($0) })
                .frame(width:44,height:44)
            TextField(L(studio.selected == nil ? "告诉 AI，你想怎么剪…" : "这段素材，想怎么改？"),text:$studio.input,axis:.vertical)
                .font(StudioTheme.font(12)).lineLimit(1...3).focused($inputFocused).padding(.vertical,12).accessibilityIdentifier("editor.composer")
            StudioIcon(name:"arrow.up.circle.fill",label:"发送剪辑指令") { inputFocused = false; Task { await studio.send() } }
                .disabled(studio.recording || studio.dictationProcessing || studio.input.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }.padding(.horizontal,5).padding(.vertical,2).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:23))
            .overlay(RoundedRectangle(cornerRadius:23).stroke(StudioTheme.line,lineWidth:0.5)).padding(.horizontal,12).padding(.vertical,9).background(StudioTheme.background)
            .overlay(alignment:.bottom) {
                if studio.recording || studio.dictationProcessing {
                    NativeRecordingBubble(studio:studio).padding(.horizontal,28).padding(.bottom,78).allowsHitTesting(false)
                }
            }
    }
    private func question(_ job: JSON) -> some View {
        let data = job["question"] as? JSON ?? [:]
        return VStack(alignment:.leading,spacing:11) {
            HStack { Text(L("AI 需要你确认")).font(StudioTheme.font(10)).foregroundStyle(.secondary); Spacer(); Button(L("改写")) { studio.input = text(job["text"]); Task { await studio.updateJob(job,action:"cancel") }; inputFocused = true }.font(StudioTheme.font(10)) }
            Text(L(text(data["title"]))).font(StudioTheme.font(13,.semibold)).fixedSize(horizontal:false,vertical:true)
            if let target = data["visualTarget"] as? JSON {
                StudioButton(title:"在画面中选择目标",primary:true) { openTarget(job,target:target) }
            }
            ForEach(jsonItems(data["options"]),id:\.selfID) { option in
                Button {
                    Task { await studio.updateJob(job,action:"answer",option:text(option["id"])) }
                } label: {
                    HStack(spacing:9) {
                        if let url = studio.file(text(option["cover"])) { LocalCover(url:url).frame(width:43,height:43).clipShape(RoundedRectangle(cornerRadius:5)) }
                        Text(text(option["id"])).font(StudioTheme.font(10)).foregroundStyle(.secondary)
                        VStack(alignment:.leading,spacing:3) {
                            Text(L(text(option["label"]))).font(StudioTheme.font(11))
                            if let id = option["shotId"] as? String,let shot = studio.shots.first(where:{ text($0["id"]) == id }) { Text(timecode(studio.shotStart(id))+" – "+timecode(studio.shotStart(id)+number(shot["duration"])/1000)).font(StudioTheme.font(9)).foregroundStyle(.secondary) }
                        }
                        Spacer(); Image(systemName:"chevron.right").font(.system(size:10))
                    }.padding(8).background(.white.opacity(0.07),in:RoundedRectangle(cornerRadius:8))
                }.buttonStyle(.plain)
            }
            if data["visualTarget"] == nil && data["scopeTarget"] == nil {
                HStack {
                    TextField(L("也可以输入你的回答"),text:$answer).font(StudioTheme.font(11))
                    Button { Task { await studio.updateJob(job,action:"answer",answer:answer); answer = "" } } label: { Image(systemName:"arrow.up.circle.fill").frame(width:36,height:36) }.disabled(answer.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            }
        }.padding(14).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:14)).overlay(RoundedRectangle(cornerRadius:14).stroke(StudioTheme.line,lineWidth:0.5))
    }
    private func targetSource(_ clipID: String,sourceAssetID: String = "") -> (JSON, JSON)? {
        let requested = sourceAssetID.isEmpty ? nil : studio.assets.first { text($0["id"]) == sourceAssetID }
        if !sourceAssetID.isEmpty && requested == nil { return nil }
        if let shot = studio.shots.first(where:{ text($0["id"]) == clipID }),let asset = requested ?? studio.asset(for:shot) { return (shot,asset) }
        guard let clip = studio.concatClips.first(where:{ text($0["id"]) == clipID }),
              let media = studio.concatMedia.first(where:{ text($0["id"]) == text(clip["mediaId"]) }),
              let mapping = jsonItems((studio.project["concat"] as? JSON)?["mediaPaths"]).first(where:{ text($0["path"]) == text(media["path"]) }),
              let asset = studio.assets.first(where:{ text($0["id"]) == text(mapping["id"]) }) else { return nil }
        return (clip,requested ?? asset)
    }
    private func targetFingerprint(_ shot: JSON,_ asset: JSON) -> String {
        let values: JSON = ["id":text(shot["id"]),"asset":text(asset["id"]),"file":text(asset["file"]),
            "shotAsset":text(shot["asset"]),"mediaId":text(shot["mediaId"]),
            "offset":number(shot["offset"]),"sourceStart":number(shot["sourceStart"]),"duration":number(shot["duration"]),
            "speed":number(shot["speed"],1),"freezeAt":number(shot["freezeAt"],-1)]
        return String(decoding:(try? JSONSerialization.data(withJSONObject:values,options:.sortedKeys)) ?? Data(),as:UTF8.self)
    }
    private func openTarget(_ job: JSON,target: JSON) {
        let clipID = text(target["clipId"]),purpose = text(target["purpose"])
        guard ["cutout","erase","refine"].contains(purpose),let (shot,asset) = targetSource(clipID,sourceAssetID:text(target["sourceAssetId"])),
              let url = try? studio.library.assetURL(draft:studio.draftID,filename:text(asset["file"])) else {
            studio.error = "无法找到目标素材，请重新发起指令。"; return
        }
        let isConcat = studio.concatClips.contains { text($0["id"]) == clipID }
        let start = studio.shotStart(clipID)
        let duration = isConcat ? number(shot["duration"]) : number(shot["duration"])/1000
        let elapsed = max(0,min(max(0,duration-0.001),studio.playhead-start))
        let offset = isConcat ? number(shot["sourceStart"]) : number(shot["offset"])/1000
        let seconds = number(shot["freezeAt"],offset+elapsed*number(shot["speed"],1))
        targetSelection = NativeTargetRequest(id:UUID(),draft:studio.draftID,jobID:text(job["id"]),revision:Int(number(job["revision"])),
            clipID:clipID,purpose:purpose,sourceAssetID:text(asset["id"]),url:url,video:text(asset["kind"]) == "video",seconds:seconds,fingerprint:targetFingerprint(shot,asset))
    }
    private func validTarget(_ target: NativeTargetRequest) -> JSON? {
        guard targetSelection?.id == target.id,studio.draftID == target.draft,
              let job = studio.jobs.first(where:{ text($0["id"]) == target.jobID }),text(job["status"]) == "question",
              Int(number(job["revision"])) == target.revision,
              let (shot,asset) = targetSource(target.clipID,sourceAssetID:target.sourceAssetID),text(asset["id"]) == target.sourceAssetID,
              targetFingerprint(shot,asset) == target.fingerprint else { return nil }
        return job
    }
    private func selectTargetRegion(_ target: NativeTargetRequest,image: CGImage,points: [[Double]]) async throws -> CGImage {
        guard !target.video,validTarget(target) != nil else { throw LocalError("素材或任务已发生变化，请重新选择目标。") }
        guard let last = points.last,last.count == 2 else { throw LocalError("请先点选目标。") }
        let folder = try studio.library.draftFolder(target.draft)
        let input = folder.appendingPathComponent(target.id.uuidString.lowercased()+"-selection-input.png")
        guard let data = UIImage(cgImage:image).pngData() else { throw LocalError("无法读取素材画面。") }
        try data.write(to:input,options:.atomic)
        defer { try? FileManager.default.removeItem(at:input) }
        let opened = try await studio.library.handle(["operation":"concat.open","draftId":target.draft,
            "project":["canvas":["width":720,"height":1280]],"assets":[]]) as? JSON ?? [:]
        let session = text(opened["session"])
        guard !session.isEmpty else { throw LocalError("无法启动目标识别。") }
        do {
            let started = try await studio.library.handle(["operation":"concat.call","draftId":target.draft,"session":session,
                "request":["method":"media.selectRegion","file":input.path,"x":last[0],"y":last[1],"points":points]]) as? JSON ?? [:]
            let job = text(started["job"])
            guard !job.isEmpty else { throw LocalError("无法启动目标识别。") }
            var result: JSON = [:]
            while true {
                try Task.checkCancellation()
                guard validTarget(target) != nil else { throw LocalError("素材或任务已发生变化，请重新选择目标。") }
                let status = try await studio.library.handle(["operation":"concat.job","draftId":target.draft,"session":session,"job":job]) as? JSON ?? [:]
                if text(status["state"]) == "done" { result = status["result"] as? JSON ?? [:]; break }
                if ["failed","cancelled"].contains(text(status["state"])) {
                    throw LocalError(text((status["error"] as? JSON)?["message"]).nilIfEmpty ?? "目标识别未完成。")
                }
                try await Task.sleep(nanoseconds:250_000_000)
            }
            let output = URL(fileURLWithPath:text(result["file"]))
            guard let data = try? Data(contentsOf:output),let image = UIImage(data:data)?.cgImage else { throw LocalError("无法读取主体选区。") }
            try? FileManager.default.removeItem(at:output)
            _ = try await studio.library.handle(["operation":"concat.close","draftId":target.draft,"session":session])
            return image
        } catch {
            _ = try? await studio.library.handle(["operation":"concat.close","draftId":target.draft,"session":session])
            throw error
        }
    }
    private func submitTarget(_ target: NativeTargetRequest,data: Data,strokes: [JSON]) async {
        guard !targetSubmitting else { return }
        targetSubmitting = true
        defer { targetSubmitting = false }
        guard validTarget(target) != nil else {
            targetSelection = nil; studio.error = "素材或任务已发生变化，请重新选择目标。"; return
        }
        do {
            let mask = try await studio.library.registerSelectionMask(data,draft:target.draft,sourceAssetID:target.sourceAssetID,clipID:target.clipID,jobID:target.jobID,revision:target.revision)
            guard validTarget(target) != nil else { throw LocalError("素材或任务已发生变化，请重新选择目标。") }
            let imported = try await studio.engine.call("assets/import",["draftId":target.draft,"assets":[mask]])
            guard validTarget(target) != nil else { throw LocalError("素材或任务已发生变化，请重新选择目标。") }
            if let state = imported["state"] as? JSON { studio.accept(state) }
            guard validTarget(target) != nil,studio.requireEditModel() else { throw LocalError("素材或任务已发生变化，请重新选择目标。") }
            var selection: JSON = ["clipId":target.clipID,"purpose":target.purpose,
                                   "sourceAssetId":target.sourceAssetID,"maskAssetId":text(mask["id"])]
            if ["refine", "cutout"].contains(target.purpose), !strokes.isEmpty { selection["strokes"] = strokes }
            let reply = try await studio.engine.call("chat/queue",["draftId":target.draft,"id":target.jobID,
                "revision":target.revision,"action":"answer","text":"","optionId":"","visualSelection":selection])
            if validTarget(target) != nil,let state = reply["state"] as? JSON { studio.accept(state) }
            if targetSelection?.id == target.id { targetSelection = nil }
        } catch { studio.error = error.localizedDescription }
    }
    private func trialControls(_ trial: JSON) -> some View {
        let hasPreview = !text(trial["url"]).isEmpty
        let isRendering = trial["rendering"] as? Bool == true || (text(trial["error"]).isEmpty && !hasPreview)
        return VStack(alignment:.leading,spacing:11) {
            HStack {
                Text(L(hasPreview ? "试剪完成" : (isRendering
                    ? text(studio.job?["engineProgress"]).nilIfEmpty ?? "正在生成试剪预览"
                    : "试剪预览生成失败")))
                    .font(StudioTheme.font(13,.semibold))
                Spacer()
                if hasPreview { Text(L("先预览，再应用")).font(StudioTheme.font(10)).foregroundStyle(.secondary) }
                else if isRendering { ProgressView().scaleEffect(0.7) }
            }
            if !hasPreview && !isRendering && !text(trial["error"]).isEmpty {
                Text(L(text(trial["error"]))).font(StudioTheme.font(10)).foregroundStyle(.secondary)
            }
            HStack(spacing:7) {
                StudioButton(title:"预览试剪") { studio.sheet = "trial" }.disabled(!hasPreview)
                StudioButton(title:"放弃") { Task { await studio.decide("discard") } }
                StudioButton(title:"应用",primary:true) { Task { await studio.decide("apply") } }.disabled(!hasPreview)
            }
        }.padding(13).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:14)).overlay(RoundedRectangle(cornerRadius:14).stroke(StudioTheme.line,lineWidth:0.5))
    }
}
struct ProcessingScene: View {
    @ObservedObject var studio: NativeStudio
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    private func stepIcon(_ status: String) -> String {
        ["completed":"checkmark.circle.fill","running":"arrow.triangle.2.circlepath","failed":"xmark.circle.fill","paused":"pause.circle.fill"][status] ?? "circle"
    }
    var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation(minimumInterval:reducedMotion ? 1 : 1/30)) { timeline in
                let phase = reducedMotion ? 0.5 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy:5)/5
                ZStack {
                    Color.black.opacity(0.88)
                    Canvas { context,size in
                        for index in 0..<26 {
                            let x = CGFloat((index*79)%101)/100*size.width
                            let y = (CGFloat((index*43)%97)/100*size.height+CGFloat(phase)*18).truncatingRemainder(dividingBy:size.height)
                            context.fill(Path(ellipseIn:CGRect(x:x,y:y,width:1.3,height:1.3)),with:.color(.white.opacity(0.16)))
                        }
                    }.allowsHitTesting(false)
                    ForEach(0..<4) { layer in
                        RoundedRectangle(cornerRadius:3).stroke(.white.opacity(0.15-Double(layer)*0.025),lineWidth:0.7)
                            .frame(width:geometry.size.width*0.62,height:geometry.size.height*0.66)
                            .rotationEffect(.degrees(-9+Double(layer)*2))
                            .offset(x:CGFloat(layer)*6,y:CGFloat(layer)*(-7))
                    }
                    LocalCover(url:studio.file(studio.cover(studio.selected ?? studio.shots.first)),fit:true)
                        .frame(width:geometry.size.width*0.62,height:geometry.size.height*0.66)
                        .overlay {
                            GeometryReader { box in
                                Rectangle().fill(LinearGradient(colors:[.clear,.white.opacity(0.75),.clear],startPoint:.leading,endPoint:.trailing)).frame(height:1).offset(y:box.size.height*phase)
                                RoundedRectangle(cornerRadius:2).stroke(.white.opacity(0.55),style:StrokeStyle(lineWidth:0.7,dash:[12,5])).padding(10)
                            }
                        }.rotation3DEffect(.degrees(-9),axis:(x:0.15,y:1,z:0)).rotationEffect(.degrees(-6)).shadow(color:.white.opacity(0.08),radius:20)
                    VStack {
                        HStack {
                            HStack(spacing:6) { Circle().fill(.white).frame(width:4,height:4); Text(L("AI 剪辑中")).font(StudioTheme.font(10)) }
                            Spacer()
                            Button(L("稍后再来")) { studio.leave(); studio.tab = "剪辑中" }.font(StudioTheme.font(10))
                            Button(L("打断")) { if let job = studio.job { Task { await studio.updateJob(job,action:"cancel") } } }.font(StudioTheme.font(10)).padding(.leading,8)
                        }
                        Spacer()
                        VStack(alignment:.leading,spacing:8) {
                            Text(L(text(studio.job?["engineProgress"]).nilIfEmpty ?? taskLabel(text(studio.job?["status"])))).font(StudioTheme.font(13,.semibold)).lineLimit(2)
                            ScrollView {
                                VStack(alignment:.leading,spacing:8) {
                                    ForEach(Array(jsonItems(studio.job?["steps"]).prefix(6).enumerated()),id:\.offset) { _, step in
                                        HStack(spacing:6) {
                                            Image(systemName:stepIcon(text(step["status"]))).frame(width:13)
                                            Text(L(text(step["title"]))).lineLimit(1)
                                        }.font(StudioTheme.font(10)).foregroundStyle(text(step["status"]) == "running" ? .white : .secondary)
                                    }
                                }.frame(maxWidth:.infinity,alignment:.leading)
                            }.frame(maxHeight:max(0,min(120,geometry.size.height-115)))
                            ProgressView().scaleEffect(0.6).frame(width:12,height:12)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.padding(17)
                }
            }
        }.accessibilityElement(children:.contain)
    }
}

private struct NativeTargetRequest: Identifiable {
    let id: UUID
    let draft: String
    let jobID: String
    let revision: Int
    let clipID: String
    let purpose: String
    let sourceAssetID: String
    let url: URL
    let video: Bool
    let seconds: Double
    let fingerprint: String
}
