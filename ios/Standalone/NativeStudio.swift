import AVKit
import Combine
import JavaScriptCore
import Photos
import SwiftUI
import UIKit

@MainActor
final class EditEngine {
    let context: JSContext
    let library: LocalLibrary
    weak var controller: StudioController?
    let speech = NativeSpeech()
    private var requests: [Int: CheckedContinuation<JSON,Error>] = [:]
    private var sequence = 0
    private(set) var ready = false
    private(set) var failure: String?

    init(library: LocalLibrary, controller: StudioController) throws {
        self.library = library
        self.controller = controller
        guard let context = JSContext() else { throw LocalError("剪辑引擎无法启动。") }
        self.context = context
        context.exceptionHandler = { [weak self] _, exception in
            self?.failure = exception?.toString() ?? "剪辑引擎异常。"
            NSLog("Nous Cut engine %@",exception?.toString() ?? "")
        }
        let random: @convention(block) (Int) -> [Int] = { count in
            var bytes = [UInt8](repeating:0,count:max(0,min(count,65536)))
            _ = SecRandomCopyBytes(kSecRandomDefault,bytes.count,&bytes)
            return bytes.map(Int.init)
        }
        let url: @convention(block) (String) -> Any = { value in
            guard let url = URLComponents(string:value), let scheme = url.scheme, let host = url.host else { return NSNull() }
            return ["href":url.string ?? value,"protocol":scheme+":","hostname":host,
                    "username":url.user ?? "","password":url.password ?? "",
                    "search":url.query.map { "?"+$0 } ?? "","hash":url.fragment.map { "#"+$0 } ?? ""]
        }
        let base64: @convention(block) (String,Bool) -> String = { value, encode in
            if encode { return (value.data(using:.isoLatin1) ?? Data()).base64EncodedString() }
            return Data(base64Encoded:value).flatMap { String(data:$0,encoding:.isoLatin1) } ?? ""
        }
        let log: @convention(block) (String) -> Void = { NSLog("Nous Cut %@",$0) }
        let send: @convention(block) (String,Int) -> Void = { [weak self] payload,id in
            Task { @MainActor in
                guard let self else { return }
                do {
                    let body = try JSONSerialization.jsonObject(with:Data(payload.utf8)) as? JSON ?? [:]
                    let value = try await self.perform(body)
                    let data = try JSONSerialization.data(withJSONObject:value,options:.fragmentsAllowed)
                    self.context.objectForKeyedSubscript("__nativeReply")?.call(withArguments:[id,String(decoding:data,as:UTF8.self),""])
                } catch {
                    self.context.objectForKeyedSubscript("__nativeReply")?.call(withArguments:[id,"null",error.localizedDescription])
                }
            }
        }
        let timer: @convention(block) (Int,Double) -> Void = { [weak self] id,delay in
            DispatchQueue.main.asyncAfter(deadline:.now()+min(90,max(0,delay/1000))) { [weak self] in
                self?.context.objectForKeyedSubscript("__fireTimer")?.call(withArguments:[id])
            }
        }
        let result: @convention(block) (Int,String,String) -> Void = { [weak self] id,body,error in
            guard let continuation = self?.requests.removeValue(forKey:id) else { return }
            if !error.isEmpty { continuation.resume(throwing:LocalError(error)); return }
            do { continuation.resume(returning:try JSONSerialization.jsonObject(with:Data(body.utf8)) as? JSON ?? [:]) }
            catch { continuation.resume(throwing:error) }
        }
        let loaded: @convention(block) () -> Void = { [weak self] in self?.ready = true }
        for (name,block) in [("__random",random as Any),("__url",url),("__base64",base64),("__log",log),
                             ("__send",send),("__timer",timer),("__result",result),("__ready",loaded)] {
            context.setObject(block,forKeyedSubscript:name as NSString)
        }
        let file = Bundle.main.url(forResource:"engine",withExtension:"js")!
        context.evaluateScript(try String(contentsOf:file),withSourceURL:file)
        if let failure { throw LocalError(failure) }
    }

    func call(_ route: String, _ body: JSON = [:]) async throws -> JSON {
        for _ in 0..<100 where !ready {
            if let failure { throw LocalError(failure) }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        guard ready else { throw LocalError("剪辑引擎启动超时。") }
        let payload = String(decoding:try JSONSerialization.data(withJSONObject:body),as:UTF8.self)
        sequence += 1
        let id = sequence
        return try await withCheckedThrowingContinuation { continuation in
            requests[id] = continuation
            context.objectForKeyedSubscript("__api")?.call(withArguments:[id,route,payload])
        }
    }

    func waitForSheet() async {
        for _ in 0..<40 where controller?.presentedViewController != nil { try? await Task.sleep(nanoseconds:50_000_000) }
    }
    func perform(_ body: JSON) async throws -> Any {
        switch text(body["operation"]) {
        case "selectPhotos":
            guard let controller else { throw LocalError("相册暂不可用。") }
            let draft = text(body["draftId"])
            await waitForSheet()
            let selection = try await controller.pickPhotos(limit:min(60,max(1,Int(number(body["limit"],60)))),durationLimit:body["durationLimit"] as? Double)
            var assets: [JSON] = [], ids: [String] = [], failed = 0
            var failureMessage = ""
            var imported: [String:String] = [:]
            switch selection {
            case .album(let selected):
                for asset in selected {
                    if let id = imported[asset.localIdentifier] { ids.append(id); continue }
                    do {
                        let item = try await library.importPhoto(asset,draft:draft)
                        let id = text(item["id"])
                        assets.append(item); ids.append(id); imported[asset.localIdentifier] = id
                    } catch { failed += 1; if failureMessage.isEmpty { failureMessage = (error as? LocalError)?.errorDescription ?? "无法读取图片或视频，请重试。" } }
                }
            case .system(let selected):
                for asset in selected {
                    do {
                        let item = try await library.importPhoto(asset.itemProvider,draft:draft)
                        assets.append(item); ids.append(text(item["id"]))
                    } catch { failed += 1; if failureMessage.isEmpty { failureMessage = (error as? LocalError)?.errorDescription ?? "无法读取图片或视频，请重试。" } }
                }
            }
            return ["assets":assets,"assetIds":ids,"failed":failed,"failureMessage":failureMessage,"confirmed":true]
        case "discardPhotos":
            library.discardPhotos(draft:text(body["draftId"]),names:body["files"] as? [String] ?? [])
            return NSNull()
        case "dictate": return try await speech.dictate()
        case "stopDictation": speech.stop(); return NSNull()
        default: return try await library.handle(body)
        }
    }
}

@MainActor
final class NativeStudio: ObservableObject {
    let library: LocalLibrary
    let engine: EditEngine
    weak var controller: StudioController?
    @Published var state: JSON = [:]
    @Published var drafts: [JSON] = []
    @Published var templates: [JSON] = []
    @Published var path: [String] = []
    @Published var tab = "创作"
    @Published var mode = "对话剪辑"
    @Published var languagePreference = UserDefaults.standard.string(forKey: NativeLocalization.preferenceKey) ?? "" {
        didSet {
            UserDefaults.standard.set(languagePreference, forKey: NativeLocalization.preferenceKey)
        }
    }
    @Published var selectedID = ""
    @Published var input = ""
    @Published var error = ""
    @Published var busy = ""
    @Published var sheet: String?
    @Published var referenceInput = ""
    @Published var helpTopic = ""
    @Published var modelSetupReason = ""
    @Published var recording = false
    @Published var dictationAuthorizing = false
    @Published var dictationProcessing = false
    @Published var dictationTranscript = ""
    @Published var dictationLevel: Double = 0
    @Published var dictationCancelPending = false
    private var dictationToken: UUID?
    private var dictationResumePlayback = false
    private weak var dictationPlayerItem: AVPlayerItem?
    @Published var player = AVPlayer()
    @Published var playhead: Double = 0
    @Published var playing = false
    @Published var showOriginal = false
    @Published var trialOnly = false
    @Published var toast = ""
    @Published var concatTools: [JSON] = []
    @Published var concatEffects: [JSON] = []
    @Published var concatModels: JSON = [:]
    private var loadedURL = ""
    private var observer: Any?
    private var poll: Task<Void,Never>?
    private var rendering = false
    private var nativePreview = ""
    private var previewTask: Task<Void,Never>?
    private weak var failedPlayerItem: AVPlayerItem?

    init(library: LocalLibrary, controller: StudioController) throws {
        self.library = library
        self.controller = controller
        engine = try EditEngine(library:library,controller:controller)
        observer = player.addPeriodicTimeObserver(forInterval:CMTime(seconds:0.1,preferredTimescale:600),queue:.main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                if time.seconds.isFinite { self.playhead = time.seconds }
                self.playing = self.player.rate > 0
                if let item = self.player.currentItem,item.status == .failed,self.failedPlayerItem !== item {
                    self.failedPlayerItem = item
                    let underlying = (item.error as NSError?)?.userInfo[NSUnderlyingErrorKey] as? Error
                    self.error = underlying?.localizedDescription ?? item.error?.localizedDescription ?? "预览处理失败，请检查素材后重试。"
                }
                if self.trialOnly, let trial = self.state["trial"] as? JSON,
                   time.seconds >= number(trial["start"])+number(trial["duration"]) { self.player.pause() }
            }
        }
    }
    var project: JSON { state["project"] as? JSON ?? [:] }
    var shots: [JSON] {
        jsonItems(project["shots"]).enumerated().map { index,shot in
            var result = shot
            result["label"] = displayName(shot,index:index)
            return result
        }
    }
    var assets: [JSON] { jsonItems(state["assets"]) }
    var jobs: [JSON] { jsonItems(state["jobs"]) }
    var draftID: String { text((state["draft"] as? JSON)?["id"]) }
    var concatView: JSON { (project["concat"] as? JSON)?["view"] as? JSON ?? [:] }
    var concatTimelines: [JSON] { jsonItems(concatView["timelines"]) }
    var concatTimeline: JSON {
        concatTimelines.first { text($0["id"]) == text(concatView["activeTimelineId"]) } ?? concatTimelines.first ?? [:]
    }
    var concatTracks: [JSON] { jsonItems(concatTimeline["tracks"]) }
    var concatClips: [JSON] { jsonItems(concatTimeline["clips"]) }
    var concatMedia: [JSON] { jsonItems(concatView["media"]) }
    var usesConcat: Bool { !concatTimeline.isEmpty }
    var selectedClip: JSON? { concatClips.first { text($0["id"]) == selectedID } }
    var selected: JSON? {
        if let shot = shots.first(where:{ text($0["id"]) == selectedID }) { return shot }
        guard let clip = selectedClip else { return nil }
        var result = clip
        result["label"] = displayName(clip)
        result["duration"] = number(clip["duration"])*1000
        result["start"] = number(clip["start"])*1000
        result["offset"] = number(clip["sourceStart"])*1000
        result["volume"] = number(clip["volume"],1)*100
        result["opacity"] = number(clip["opacity"],1)*100
        if let media = concatMedia.first(where:{ text($0["id"]) == text(clip["mediaId"]) }),
           let mapping = jsonItems((project["concat"] as? JSON)?["mediaPaths"]).first(where:{ text($0["path"]) == text(media["path"]) }) {
            result["asset"] = mapping["id"]
        }
        return result
    }
    var job: JSON? {
        jobs.first { ["running","preview"].contains(text($0["status"])) }
            ?? jobs.first { ["question","ready","confirming"].contains(text($0["status"])) }
            ?? jobs.first { text($0["status"]) == "queued" }
            ?? jobs.first
    }
    var processing: Bool {
        jobs.contains { ["running","preview"].contains(text($0["status"])) } ||
            (jobs.contains { text($0["status"]) == "queued" } && !jobs.contains { ["question","ready","confirming"].contains(text($0["status"])) })
    }
    var trial: JSON? { state["trial"] as? JSON }
    var total: Double { max(0.2,number(project["sourceDuration"],shots.reduce(0) { $0+number($1["duration"])/1000 })) }
    var version: Int { Int(number(state["version"])) }
    var isTemplate: Bool { project["template"] is JSON || project["reference"] as? Bool == true }
    func displayName(_ item: JSON,index: Int? = nil) -> String {
        let name = (text(item["label"]).nilIfEmpty ?? text(item["name"])).trimmingCharacters(in:.whitespacesAndNewlines)
        if !name.isEmpty && name.range(of:"^[0-9a-fA-F]{24,}(\\.[a-zA-Z0-9]{2,5})?$",options:.regularExpression) == nil { return name }
        let clipIndex = index ?? concatClips.firstIndex { text($0["id"]) == text(item["id"]) } ?? concatMedia.firstIndex { text($0["id"]) == text(item["id"]) } ?? 0
        let kind = text(item["kind"]).nilIfEmpty ?? text(asset(for:item)?["kind"])
        let type = ["image":"照片","photo":"照片","video":"视频","audio":"音频","soundLayer":"音频","text":"文字","shape":"图形","layer":"特效","transition":"转场"][kind] ?? "素材"
        return L(type)+" \(clipIndex+1)"
    }
    func asset(for shot: JSON) -> JSON? { assets.first { text($0["id"]) == text(shot["asset"]) } }
    func cover(_ shot: JSON?) -> String { guard let shot else { return "" }; return text(asset(for:shot)?["cover"]).nilIfEmpty ?? text(shot["cover"]) }
    func file(_ address: String) -> URL? { URL(string:address).flatMap { try? library.fileURL($0) } }
    func shotStart(_ id: String) -> Double {
        if let clip = concatClips.first(where:{ text($0["id"]) == id }) { return number(clip["start"]) }
        if let shot = shots.first(where:{ text($0["id"]) == id }),shot["start"] != nil { return number(shot["start"])/1000 }
        return shots.prefix { text($0["id"]) != id }.reduce(0) { $0+number($1["duration"])/1000 }
    }
    func start() async {
        await refresh()
        if error.isEmpty && !hasEditModel && !UserDefaults.standard.bool(forKey:"NousCut.modelGuideSeen.v1") {
            sheet = "model-guide"
        }
        // Opening the app returns to the workspace. Drafts resume through their explicit entry.
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds:900_000_000)
                guard !Task.isCancelled else { break }
                await self?.refresh(lists:false)
            }
        }
    }
    func refresh(lists: Bool = true) async {
        do {
            let next = try await engine.call("state")
            accept(next,followActiveDraft:!lists)
            if lists {
                drafts = jsonItems(try await engine.call("drafts")["drafts"])
                templates = jsonItems(try await engine.call("templates")["templates"])
            }
        } catch { self.error = error.localizedDescription }
    }
    func accept(_ next: JSON,followActiveDraft: Bool = false) {
        let previousDraft = draftID
        let nextDraft = text((next["draft"] as? JSON)?["id"])
        let changedDraft = followActiveDraft && !state.isEmpty && previousDraft != nextDraft
        if changedDraft {
            previewTask?.cancel()
            player.pause(); playing = false
            player.replaceCurrentItem(with:nil)
            loadedURL = ""; nativePreview = ""; playhead = 0; selectedID = ""
            path = nextDraft.isEmpty ? [] : ["editor"]
        }
        state = next
        if !selectedID.isEmpty && selected == nil { selectedID = "" }
        syncPlayer()
        if changedDraft && !nextDraft.isEmpty { edited() }
    }
    @discardableResult
    func request(_ route: String, _ body: JSON = [:], progress: String = "") async -> JSON? {
        if !progress.isEmpty { busy = progress }
        defer { if !progress.isEmpty { busy = "" } }
        do {
            let reply = try await engine.call(route,body)
            if let next = reply["state"] as? JSON { accept(next) }
            if route == "upload",reply["adapted"] as? Bool == true { toast = "图片已自动适配后导入。" }
            return reply
        } catch { self.error = error.localizedDescription; return nil }
    }
    func syncPlayer() {
        let address = showOriginal ? text(trial?["originalUrl"]) : text(trial?["url"]).nilIfEmpty ?? text(state["rendered"])
        let identity = draftID+":"+String(version)
        if address.isEmpty {
            if nativePreview == identity { return }
            player.pause(); playing = false
            if shots.isEmpty && concatClips.isEmpty { player.replaceCurrentItem(with:nil); nativePreview = "" }
            return
        }
        guard address != loadedURL else { return }
        player.pause(); playing = false; loadedURL = address
        player.replaceCurrentItem(with:file(address).map(AVPlayerItem.init(url:)))
        playhead = 0
    }
    func seek(_ seconds: Double) {
        playhead = max(0,min(total,seconds))
        player.seek(to:CMTime(seconds:playhead,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero)
    }
    func seekFrame(_ seconds: Double) {
        guard seconds.isFinite,total.isFinite else { return }
        let video = concatTimeline["video"] as? JSON ?? [:]
        let rawNumerator = number(video["rateNum"],30),rawDenominator = number(video["rateDen"],1)
        guard rawNumerator.isFinite,rawDenominator.isFinite,
              rawNumerator >= 1,rawNumerator <= 240_000,rawDenominator >= 1,rawDenominator <= 100_000 else { seek(seconds); return }
        let numerator = Int(rawNumerator),denominator = Int(rawDenominator)
        let rate = Double(numerator)/Double(denominator)
        guard rate.isFinite,rate > 0,rate <= 240 else { seek(seconds); return }
        let maxFrame = Double(Int64.max / Int64(denominator) - 1024)
        let frame = Int64(max(0,min(maxFrame,timelineFrameBoundary(total*rate,rule:.down),(max(0,seconds)*rate).rounded())))
        let time = CMTime(value:frame*Int64(denominator),timescale:CMTimeScale(numerator))
        playhead = time.seconds
        player.seek(to:time,toleranceBefore:.zero,toleranceAfter:.zero)
    }
    func togglePlay() {
        guard !processing else { return }
        if player.currentItem == nil {
            Task { await renderPreview(); if player.currentItem != nil { player.play() } }
        } else if player.rate > 0 { player.pause() }
        else {
            if playhead >= total-0.05 { seek(0) }
            if trialOnly, let trial { seek(number(trial["start"])) }
            player.play()
        }
    }
    func open(_ id: String) async {
        guard await request("draft/open",["id":id]) != nil else { return }
        if project["reference"] as? Bool == true { mode = "自由剪辑" }
        selectedID = ""
        path = ["editor"]
        await renderPreview()
    }
    func leave() { player.pause(); path = []; Task { await refresh() } }
    func showHelp(topic: String = "") {
        if path.isEmpty { selectedID = "" }
        helpTopic = topic
        sheet = "help"
    }
    var hasEditModel: Bool {
        !text((state["config"] as? JSON)?["edit"]).trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
    }
    func finishModelGuide(configure: Bool) {
        UserDefaults.standard.set(true,forKey:"NousCut.modelGuideSeen.v1")
        modelSetupReason = configure ? "连接模型后，就能用对话剪辑。" : ""
        sheet = configure ? "settings" : nil
    }
    @discardableResult
    func requireEditModel() -> Bool {
        guard hasEditModel else {
            modelSetupReason = "先配置剪辑模型。你输入的剪辑要求已保留。"
            sheet = "settings"
            return false
        }
        return true
    }
    func beginCreation(prompt: String = "",mode: String = "对话剪辑") async {
        guard busy.isEmpty else { return }
        self.mode = mode
        selectedID = ""
        input = prompt
        await photos(new:true)
    }
    func manageDrafts(_ ids: Set<String>, action: String) async -> Bool {
        guard !ids.isEmpty,
              await request("draft/batch",["ids":Array(ids).sorted(),"action":action],progress:"正在更新草稿") != nil else { return false }
        await refresh()
        return true
    }
    func renderPreview() async {
        guard !rendering,
              usesConcat ? !concatClips.isEmpty : !shots.isEmpty,
              usesConcat || shots.allSatisfy({ $0["asset"] is String }) || isTemplate else { return }
        let identity = draftID+":"+String(version)
        if !text(state["rendered"]).isEmpty || trial?["url"] is String || nativePreview == identity { return }
        rendering = true
        if busy.isEmpty { busy = "正在更新预览" }
        defer { rendering = false; if busy == "正在更新预览" { busy = "" } }
        do {
            let input = try await engine.call("preview/input")
            let item = try await library.preview(input)
            guard identity == draftID+":"+String(version) else { edited(); return }
            nativePreview = identity
            loadedURL = ""
            player.replaceCurrentItem(with:item)
        } catch { self.error = error.localizedDescription }
    }
    func edited() {
        previewTask?.cancel()
        previewTask = Task {
            try? await Task.sleep(nanoseconds:350_000_000)
            guard !Task.isCancelled else { return }
            await renderPreview()
        }
    }
    func photos(replace: Bool = false, new: Bool = false) async {
        if new { guard await request("draft/leave") != nil else { return } }
        let target = selectedID
        #if NOUS_CONCAT
        let durationLimit: Any = NSNull()
        #else
        let durationLimit: Any = replace || isTemplate ? NSNull() as Any : 120 as Any
        #endif
        guard let reply = await request("photos",["limit":replace ? 1 : 60,"durationLimit":durationLimit],progress:"正在导入素材") else { return }
        let ids = reply["assetIds"] as? [String] ?? []
        guard !ids.isEmpty else {
            if number(reply["failed"]) > 0 { error = text(reply["failureMessage"]).nilIfEmpty ?? "无法读取素材，请重试。" }
            return
        }
        var body: JSON = ["assetIds":ids,"draftId":draftID,"version":version]
        var route = "fill/compose"
        if replace || isTemplate {
            body["shotId"] = target.nilIfEmpty ?? shots.first.map { text($0["id"]) } ?? ""
            route = "fill/batch"
            if isTemplate {
                let start = shots.firstIndex { text($0["id"]) == text(body["shotId"]) } ?? 0
                body["assetIds"] = Array(ids.prefix(shots.count-start))
            }
        }
        guard await request(route,body,progress:"正在建立时间线") != nil else { return }
        if path.last != "editor" { path = ["editor"] }
        if number(reply["failed"]) > 0 { toast = "部分素材无法读取，已导入其余素材。" }
        else if number(reply["adapted"]) > 0 { toast = "图片已自动适配后导入。" }
        await renderPreview()
    }
    func manual(_ name: String, _ args: JSON) async -> Bool {
        guard await request("manual",["draftId":draftID,"version":version,"name":name,"args":args]) != nil else { return false }
        edited(); return true
    }
    func loadConcatTools() async {
        guard concatTools.isEmpty else { return }
        guard let reply = await request("concat/tools") else { return }
        concatTools = jsonItems(reply["tools"])
        concatEffects = jsonItems(reply["effects"])
    }
    func concatManual(_ name: String, _ args: JSON = [:]) async -> Bool {
        await concatRequest(name,args) != nil
    }
    func concatRequest(_ name: String, _ args: JSON = [:]) async -> JSON? {
        let previousVersion = version
        guard let result = await request("concat/manual",["draftId":draftID,"version":version,"name":name,"args":args]) else { return nil }
        if version != previousVersion { edited() }
        return result
    }
    func loadConcatModels() async {
        guard let result = await concatRequest("concat_models_list")?["result"] as? JSON else { return }
        concatModels = result
    }
    func reorderClip(_ source: String, before destination: String) async {
        guard usesConcat else { await swap(source,destination); return }
        guard source != destination,
              let moving = concatClips.first(where:{ text($0["id"]) == source }),
              let target = concatClips.first(where:{ text($0["id"]) == destination }) else { return }
        let track = text(target["trackId"])
        if text(moving["trackId"]) != track {
            _ = await concatManual("concat_edit_moveClips",["moves":[["clipId":source,"start":number(target["start"]),"trackId":track]]])
            return
        }
        var lane = concatClips.filter { text($0["trackId"]) == track }.sorted { number($0["start"]) < number($1["start"]) }
        let gaps = zip(lane,lane.dropFirst()).map { max(0,number($0.1["start"])-number($0.0["start"])-number($0.0["duration"])) }
        var cursor = lane.first.map { number($0["start"]) } ?? 0
        lane.removeAll { text($0["id"]) == source }
        let index = lane.firstIndex { text($0["id"]) == destination } ?? lane.count
        lane.insert(moving,at:index)
        let moves: [JSON] = lane.enumerated().map { index,clip in
            defer { cursor += number(clip["duration"])+(index < gaps.count ? gaps[index] : 0) }
            return ["clipId":text(clip["id"]),"start":cursor,"trackId":track]
        }
        _ = await concatManual("concat_edit_moveClips",["moves":moves])
    }
    func edit(_ changes: JSON) async -> Bool {
        guard let selected else { return false }
        return await manual("edit_shot",changes.merging(["shot_id":text(selected["id"])]) { _,new in new })
    }
    func swap(_ source: String, _ destination: String) async {
        guard await request("fill/swap",["draftId":draftID,"version":version,"shotId":source,"otherShotId":destination]) != nil else { return }
        edited()
    }
    func send() async {
        let prompt = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        guard requireEditModel() else { return }
        if draftID.isEmpty { error = "请先选择照片或视频。"; return }
        let capturedPlayhead = playhead.isFinite ? max(0,playhead) : 0
        var body: JSON = ["draftId":draftID,"id":UUID().uuidString,"text":prompt,
                          "playhead":capturedPlayhead,"contextVersion":version,"locale":NativeLocalization.language]
        if !selectedID.isEmpty { body["targetId"] = selectedID }
        guard await request("chat",body) != nil else { return }
        input = ""; player.pause()
    }
    func updateJob(_ job: JSON, action: String, answer: String = "", option: String = "", visualSelection: JSON? = nil) async {
        if ["retry","answer","resume"].contains(action) && !requireEditModel() { return }
        var body: JSON = ["draftId":draftID,"id":text(job["id"]),"revision":Int(number(job["revision"])),"action":action,"text":answer,"optionId":option,"locale":NativeLocalization.language]
        if action == "answer" {
            body["playhead"] = playhead.isFinite ? max(0,playhead) : 0
            body["contextVersion"] = version
        }
        if let visualSelection { body["visualSelection"] = visualSelection }
        _ = await request("chat/queue",body)
    }
    func decide(_ decision: String, text revision: String = "") async {
        guard let trial else { return }
        if ["revise","rebase"].contains(decision) && !requireEditModel() { return }
        guard await request("trial",["draftId":draftID,"id":text(trial["id"]),"decision":decision,"text":revision,"locale":NativeLocalization.language]) != nil else { return }
        showOriginal = false; trialOnly = false; syncPlayer()
    }
    func dictate() async {
        if recording { finishDictation() } else { beginDictation() }
    }
    func beginDictation() {
        guard dictationToken == nil, !dictationProcessing else { return }
        let token = UUID()
        dictationToken = token
        dictationResumePlayback = player.rate > 0 || (dictationResumePlayback && player.currentItem === dictationPlayerItem)
        dictationPlayerItem = player.currentItem
        player.pause(); playing = false
        recording = true; dictationAuthorizing = true
        dictationTranscript = ""; dictationLevel = 0; dictationCancelPending = false
        do {
            try engine.speech.begin(onUpdate:{ [weak self] update in
                guard let self, self.dictationToken == token else { return }
                self.recording = update.phase == .authorizing || update.phase == .recording
                self.dictationAuthorizing = update.phase == .authorizing
                self.dictationProcessing = update.phase == .finishing
                self.dictationTranscript = update.transcript
                self.dictationLevel = update.level
            },onCancel:{ [weak self] reason in
                guard let self, self.dictationToken == token else { return }
                if reason != .requested { self.clearDictationPlaybackIntent() }
            },completion:{ [weak self] result in
                guard let self, self.dictationToken == token else { return }
                self.dictationToken = nil
                self.resetDictationUI()
                switch result {
                case .success(let words):
                    if !words.isEmpty { self.input += (self.input.isEmpty ? "" : "，")+words }
                case .failure(let failure): self.error = failure.localizedDescription
                }
                self.resumePendingDictationPlayback()
            })
        } catch {
            dictationToken = nil
            resetDictationUI()
            self.error = error.localizedDescription
            resumePendingDictationPlayback()
        }
    }
    func finishDictation() {
        guard dictationToken != nil else { return }
        if dictationCancelPending { cancelDictation(); return }
        engine.speech.finish()
    }
    func updateDictationCancellation(_ cancelled: Bool) {
        guard recording else { return }
        dictationCancelPending = cancelled
    }
    func cancelDictation(clearResumeIntent: Bool = false) {
        if clearResumeIntent { clearDictationPlaybackIntent() }
        guard dictationToken != nil else { return }
        // Invalidate before cancelling, so the completion cannot append words.
        dictationToken = nil
        engine.speech.cancel()
        resetDictationUI()
        resumePendingDictationPlayback()
    }
    private func resetDictationUI() {
        recording = false; dictationAuthorizing = false; dictationProcessing = false
        dictationTranscript = ""; dictationLevel = 0; dictationCancelPending = false
    }
    private func clearDictationPlaybackIntent() {
        dictationResumePlayback = false; dictationPlayerItem = nil
    }
    func resumePendingDictationPlayback() {
        guard dictationResumePlayback, dictationToken == nil else { return }
        guard path.contains("editor"), !processing, player.currentItem === dictationPlayerItem else {
            clearDictationPlaybackIntent()
            return
        }
        guard UIApplication.shared.applicationState == .active else { return }
        clearDictationPlaybackIntent()
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            player.play(); playing = true
        } catch {
            playing = false
        }
    }
    func share(_ address: String) {
        guard let url = file(address) ?? library.interchangeFile(address) else { error = "分享文件无法读取，请重新导出。"; return }
        do { try controller?.showMedia(url,share:true) } catch { self.error = error.localizedDescription }
    }
    func saveToAlbum(_ address: String) async {
        guard let url = file(address) else { return }
        let permission = await PHPhotoLibrary.requestAuthorization(for:.addOnly)
        guard permission == .authorized || permission == .limited else { error = "请在系统设置中允许保存视频到相册。"; return }
        do {
            try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL:url) }
            toast = "已保存到相册"
        } catch { self.error = error.localizedDescription }
    }
    func referenceAlbum() async {
        guard let controller else { return }
        let temporary = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
        var queued = false
        defer {
            if !queued {
                if let folder = try? library.draftFolder(temporary) { try? FileManager.default.removeItem(at:folder) }
                sheet = "reference"
            }
        }
        do {
            await engine.waitForSheet()
            let selection = try await controller.pickPhotos(limit:1,durationLimit:ReferenceScan.durationLimit,videosOnly:true)
            let asset: JSON
            switch selection {
            case .album(let items):
                guard let item = items.first else { return }
                guard item.mediaType == .video else { throw LocalError("相册返回的素材不是视频，请重新选择。") }
                asset = try await library.importPhoto(item,draft:temporary,referenceVideo:true)
            case .system(let items):
                guard let item = items.first else { return }
                asset = try await library.importPhoto(item.itemProvider,draft:temporary,referenceVideo:true)
            }
            if await request("reference/native",["sourceDraft":temporary,"file":text(asset["file"]),"name":text(asset["name"])]) != nil {
                queued = true; tab = "剪辑中"; sheet = nil
            }
        } catch { self.error = error.localizedDescription }
    }
    func referenceLink(_ link: String) async {
        let input = link.trimmingCharacters(in:.whitespacesAndNewlines)
        let detector = try? NSDataDetector(types:NSTextCheckingResult.CheckingType.link.rawValue)
        let detected = detector?.matches(in:input,range:NSRange(input.startIndex...,in:input)).compactMap(\.url) ?? []
        guard let url = detected.first(where:{ $0.scheme?.lowercased() == "https" && $0.host != nil && $0.user == nil && $0.password == nil }) else {
            error = "请输入 HTTPS 视频或原帖链接。"; return
        }
        guard let controller else { return }
        let xhs = IsXiaohongshuReferenceURL(url), dy = IsDouyinReferenceURL(url)
        if ["mp4","mov","m4v"].contains(url.pathExtension.lowercased()) {
            if await request("reference/link",["url":url.absoluteString,"retryInput":input]) != nil { sheet = nil; tab = "剪辑中" }; return
        }
        // The existing native browser owns the explicit consent, login and parse controls.
        let result: (URL?,URL?) = await withCheckedContinuation { continuation in
            PresentReferenceBrowser(controller,url,xhs,dy) { media,page in continuation.resume(returning:(media,page)) }
        }
        guard let media = result.0 else { return }
        if await request(xhs ? "reference/xiaohongshu" : "reference/web",["url":media.absoluteString,"pageURL":result.1?.absoluteString ?? url.absoluteString,"retryInput":input]) != nil {
            sheet = nil; tab = "剪辑中"
        }
    }
}

extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }
