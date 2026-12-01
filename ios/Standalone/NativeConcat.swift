import Foundation
import AVFoundation
import ImageIO
import Darwin

// One queue owns the embedded API. Each trial has a separate project session,
// while downloads and the engine's model cache are shared by the application.
final class NativeConcatEngine {
    private struct BundledModel: Decodable {
        let destination: String
        let bytes: Int64
    }
    private struct ModelIdentifier: Hashable {
        let kind: String
        let id: String
    }
    private final class Session {
        let draft: String
        var path: String
        let media: [JSON]
        var symbols: [String:String] = [:]
        var jobs: [String:String] = [:]
        init(draft: String,path: String,media: [JSON]) { self.draft=draft; self.path=path; self.media=media }
    }
    private final class QueuedExport {
        let id: String
        let token: String
        let request: JSON
        var nativeJob = ""
        var status: JSON
        init(id: String,token: String,request: JSON) {
            self.id=id; self.token=token; self.request=request
            status=["job":id,"state":"running","stage":"等待其他导出完成","fraction":0,"output":request["output"] ?? ""]
        }
    }
    private let queue = DispatchQueue(label:"com.nouscut.concat",qos:.userInitiated)
    private var handle: UInt64 = 0
    private var sessions: [String:Session] = [:]
    private var renderSessions: [String:String] = [:]
    private var terminalEvents: [String:JSON] = [:]
    private var pendingEvents: [JSON] = []
    private var projectPathMethods: Set<String> = []
    private var exports: [String:QueuedExport] = [:]
    private var exportQueue: [String] = []
    private var activeExport = ""
    private var bundledModelIDs: Set<ModelIdentifier> = []
    private let root: URL
    init(root: URL) { self.root=root }

    func perform(_ message: JSON, library: LocalLibrary) async throws -> Any {
        let operation=text(message["operation"])
        let draft=text(message["draftId"])
        let folder=operation == "concat.info" ? root : try library.draftFolder(draft)
        let assets=try jsonItems(message["assets"]).map { item -> JSON in
            var value=item
            value["path"]=try library.assetURL(draft:draft,filename:text(item["file"])).path
            return value
        }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning:try self.work(message,folder:folder,assets:assets)) }
                catch { continuation.resume(throwing:error) }
            }
        }
    }

    private func work(_ message: JSON, folder: URL, assets: [JSON]) throws -> Any {
        #if NOUS_CONCAT
        if handle == 0 {
            let directory=root.appendingPathComponent("Models",isDirectory:true)
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            if let version=Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
               version.compare("0.3.8",options:.numeric) == .orderedAscending {
                for name in ["migan_pipeline_v2","lama_fp32"] {
                    if let model=Bundle.main.url(forResource:name,withExtension:"onnx",subdirectory:"Models") {
                        let destination=directory.appendingPathComponent(model.lastPathComponent)
                        if !FileManager.default.fileExists(atPath:destination.path) { try FileManager.default.copyItem(at:model,to:destination) }
                    }
                }
            }
            try installBundledModels(in:directory)
            nous_engine_set_system_voice(nousCutConcatSpeak)
            handle=root.path.withCString { nous_engine_open($0) }
            guard handle != 0 else { throw LocalError("Concat 剪辑引擎启动失败。") }
            let schema=try decode(nous_engine_schema()) as? JSON ?? [:]
            let definitions=schema["$defs"] as? JSON ?? [:]
            var request=schema["request"] as? JSON ?? [:]
            if let reference=request["$ref"] as? String { request=definitions[String(reference.dropFirst(8))] as? JSON ?? [:] }
            for variant in jsonItems(request["oneOf"] ?? request["anyOf"]) {
                let properties=variant["properties"] as? JSON ?? [:]
                let method=text((properties["method"] as? JSON)?["const"])
                if properties["path"] != nil && method != "media.probe" { projectPathMethods.insert(method) }
            }
        }
        let operation=text(message["operation"])
        let draft=text(message["draftId"])
        if operation == "concat.info" {
            return ["version":try call(["method":"version"]),"schema":try decode(nous_engine_schema()),
                    "catalogue":try call(["method":"catalogue.list"])]
        }
        if operation == "concat.open" {
            let token=try open(message,folder:folder,assets:assets)
            return try snapshot(token)
        }
        if operation == "concat.events" {
            try collectEvents()
            let result=pendingEvents
            pendingEvents=[]
            return result
        }
        if operation == "concat.job" {
            let job=text(message["job"])
            let token=text(message["session"]).nilIfEmpty ?? renderSessions[job] ?? ""
            let session=try ownedSession(token,draft:draft)
            guard session.jobs[job] != nil else { throw LocalError("剪辑任务已失效。") }
            var status: JSON
            if exports[job] != nil { status=try exportStatus(job) }
            else { status=try call(["method":"export.status","job":job]) as? JSON ?? [:] }
            try collectEvents()
            if let event=terminalEvents[job] { status["event"]=event }
            if text(status["state"]) != "running", renderSessions.removeValue(forKey:job) != nil { try close(token) }
            return status
        }
        if operation == "concat.close" {
            let token=text(message["session"])
            _=try ownedSession(token,draft:draft)
            try close(token)
            return NSNull()
        }
        if operation == "concat.cover" {
            let session=try ownedSession(text(message["session"]),draft:draft)
            let filename=UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()+".png"
            let output=folder.appendingPathComponent(filename)
            do {
                _=try call(["method":"project.cover","path":session.path,"output":output.path])
                guard FileManager.default.fileExists(atPath:output.path) else { throw LocalError("封面生成失败。") }
                return ["file":filename,"url":"nouscut-file://\(draft)/\(filename)"]
            } catch {
                try? FileManager.default.removeItem(at:output)
                throw error
            }
        }
        if operation == "concat.adoptOutput" {
            let session=try ownedSession(text(message["session"]),draft:draft)
            let source=URL(fileURLWithPath:text(message["file"])).standardizedFileURL.resolvingSymlinksInPath()
            let base=URL(fileURLWithPath:session.path).standardizedFileURL.resolvingSymlinksInPath().path+"/"
            guard source.path.hasPrefix(base),
                  (try? source.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true else {
                throw LocalError("输出文件不属于当前剪辑会话。")
            }
            let ext=source.pathExtension.lowercased()
            let imageTypes: Set<String> = ["png","jpg","jpeg","heic","webp"]
            let videoTypes: Set<String> = ["mp4","mov","m4v"]
            let audioTypes: Set<String> = ["m4a","wav","aac","mp3","aiff","caf"]
            let kind: String
            if imageTypes.contains(ext),let image=CGImageSourceCreateWithURL(source as CFURL,nil),
               CGImageSourceCreateImageAtIndex(image,0,nil) != nil { kind="image" }
            else if videoTypes.contains(ext) || audioTypes.contains(ext) {
                let asset=AVURLAsset(url:source)
                guard asset.isPlayable,asset.duration.isNumeric,asset.duration.seconds.isFinite,asset.duration.seconds > 0 else {
                    throw LocalError("生成的媒体无法解码。")
                }
                if videoTypes.contains(ext),!asset.tracks(withMediaType:.video).isEmpty { kind="video" }
                else if audioTypes.contains(ext),!asset.tracks(withMediaType:.audio).isEmpty { kind="audio" }
                else { throw LocalError("生成的媒体格式不匹配。") }
            } else { throw LocalError("不支持分享此输出文件。") }
            let filename=UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()+"."+ext
            let destination=folder.appendingPathComponent(filename)
            do { try FileManager.default.copyItem(at:source,to:destination) }
            catch { try? FileManager.default.removeItem(at:destination); throw error }
            return ["url":"nouscut-file://\(draft)/\(filename)","filename":source.lastPathComponent,"file":filename,"kind":kind]
        }
        if operation == "concat.muteOriginal" {
            let session=try ownedSession(text(message["session"]),draft:draft)
            let view=try call(["method":"project.get","path":session.path]) as? JSON ?? [:]
            let project=view["project"] as? JSON ?? [:]
            let commands=jsonItems(project["timelines"]).flatMap { jsonItems($0["clips"]) }.filter {
                (text($0["kind"]) == "video" || !text($0["soundOf"]).isEmpty) && $0["muted"] as? Bool != true
            }.map { ["op":"updateClip","clipId":text($0["id"]),"patch":["muted":true]] as JSON }
            if !commands.isEmpty {
                _=try call(["method":"edit.apply","path":session.path,"command":["op":"batch","commands":commands]])
            }
            return NSNull()
        }
        if operation == "concat.call" || operation == "concat.cancel" {
            let token=text(message["session"]).nilIfEmpty ?? renderSessions[text(message["job"])] ?? ""
            let session=try ownedSession(token,draft:draft)
            let request=operation == "concat.cancel" ? ["method":text(message["method"]),"job":text(message["job"])] : message["request"] as? JSON ?? [:]
            return try dispatch(request,session:session)
        }
        if operation == "concat.edit" || operation == "concat.render" {
            let existing=text(message["session"])
            let token=existing.isEmpty ? try open(message,folder:folder,assets:assets) : existing
            _=try ownedSession(token,draft:draft)
            var keepOpen=false
            defer { if !keepOpen { try? close(token) } }
            let session=try ownedSession(token,draft:draft)
            if operation == "concat.edit" {
                for var request in jsonItems(message["requests"]) {
                    let binding=text(request.removeValue(forKey:"bind"))
                    let result=try dispatch(request,session:session) as? JSON ?? [:]
                    let created=text(result["createdId"])
                    if !binding.isEmpty && !created.isEmpty { session.symbols[binding]=created }
                }
                _=try call(["method":"project.save","path":session.path])
                return try snapshot(token)
            }
            let project=message["project"] as? JSON ?? [:]
            let canvas=project["canvas"] as? JSON ?? [:]
            let settings=message["settings"] as? JSON ?? [:]
            let filename=UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()+".mp4"
            let output=folder.appendingPathComponent(filename)
            let width=max(2,number(canvas["width"],720)),height=max(2,number(canvas["height"],1280))
            let scale=number(settings["resolution"],480)/min(width,height)
            let hdr=settings["hdr"] as? Bool ?? false
            let bitrate=text(settings["bitrate"])
            let started=try dispatch(["method":"export.run","output":output.path,
                "width":Int((width*scale/2).rounded())*2,"height":Int((height*scale/2).rounded())*2,
                "rateNum":Int(number(settings["fps"],30)),"rateDen":1,
                "codec":hdr ? "hevc" : "h264","crf":["lower","low"].contains(bitrate) ? 28 : ["higher","high"].contains(bitrate) ? 16 : 20,
                "hdr":hdr],session:session) as? JSON ?? [:]
            let job=text(started["job"])
            guard !job.isEmpty else { throw LocalError("导出任务未启动。") }
            renderSessions[job]=token
            keepOpen=true
            return ["job":job,"file":filename,"session":token]
        }
        throw LocalError("未知的 Concat 操作。")
        #else
        throw LocalError("此安装包未包含 Concat 引擎，请安装完整引擎版 IPA。")
        #endif
    }

    private func installBundledModels(in directory: URL) throws {
        guard let manifest=Bundle.main.url(forResource:"bundled-models",withExtension:"json",subdirectory:"Models") else {
            if let version=Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
               version.compare("0.3.8",options:.numeric) == .orderedAscending { return }
            throw LocalError("内置模型清单缺失。")
        }
        guard let bundleDirectory=Bundle.main.resourceURL?.appendingPathComponent("Models",isDirectory:true) else {
            throw LocalError("内置模型目录缺失。")
        }
        let models=try JSONDecoder().decode([BundledModel].self,from:Data(contentsOf:manifest))
        guard !models.isEmpty else { throw LocalError("内置模型清单为空。") }
        var installed: Set<ModelIdentifier> = []
        for model in models {
            let parts=model.destination.split(separator:"/",omittingEmptySubsequences:false)
            guard !parts.isEmpty,parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                throw LocalError("内置模型路径无效。")
            }
            let source=bundleDirectory.appendingPathComponent(model.destination)
            let destination=directory.appendingPathComponent(model.destination)
            let parent=destination.deletingLastPathComponent()
            let attributes=try FileManager.default.attributesOfItem(atPath:source.path)
            guard (attributes[.type] as? FileAttributeType) == .typeRegular,
                  (attributes[.size] as? NSNumber)?.int64Value == model.bytes else {
                throw LocalError("内置模型缺失或已损坏。")
            }
            try FileManager.default.createDirectory(at:parent,withIntermediateDirectories:true)
            let temporary=parent.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
            defer { try? FileManager.default.removeItem(at:temporary) }
            try FileManager.default.createSymbolicLink(at:temporary,withDestinationURL:source)
            var status=stat()
            if lstat(destination.path,&status) == 0 {
                let kind=status.st_mode & mode_t(S_IFMT)
                if kind != mode_t(S_IFLNK) {
                    guard kind == mode_t(S_IFREG) else { throw LocalError("已有模型缓存路径不是文件。") }
                    if status.st_size != model.bytes {
                        let backup=root.appendingPathComponent("PreservedModelCache",isDirectory:true)
                            .appendingPathComponent(UUID().uuidString,isDirectory:true)
                            .appendingPathComponent(model.destination)
                        try FileManager.default.createDirectory(at:backup.deletingLastPathComponent(),withIntermediateDirectories:true)
                        try FileManager.default.moveItem(at:destination,to:backup)
                    }
                }
            } else if errno != ENOENT {
                throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
            }
            if rename(temporary.path,destination.path) != 0 {
                throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
            }
            if parts.count == 2 && parts[0] == "whisper-models" && parts[1].hasPrefix("ggml-") && parts[1].hasSuffix(".bin") {
                let id=String(parts[1].dropFirst("ggml-".count).dropLast(".bin".count))
                installed.insert(ModelIdentifier(kind:"transcriber",id:id))
            } else if parts.count >= 3 && parts[0] == "tts-models" {
                installed.insert(ModelIdentifier(kind:"speech",id:String(parts[1])))
            }
        }
        bundledModelIDs=installed
    }

    #if NOUS_CONCAT
    private func ownedSession(_ token: String,draft: String) throws -> Session {
        guard let session=sessions[token],session.draft == draft else { throw LocalError("剪辑会话已失效，请重新试剪。") }
        return session
    }
    private func open(_ message: JSON,folder: URL,assets: [JSON]) throws -> String {
        let token=UUID().uuidString.lowercased()
        let directory=folder.appendingPathComponent("engine",isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let path=directory.appendingPathComponent(token,isDirectory:true).path
        let project=message["project"] as? JSON ?? [:]
        let canvas=project["canvas"] as? JSON ?? [:]
        _=try call(["method":"project.create","location":directory.path,"name":token,
            "video":["width":Int(number(canvas["width"],720)),"height":Int(number(canvas["height"],1280)),"rateNum":30,"rateDen":1]])
        do {
            if let saved=project["concat"] as? JSON,let document=saved["document"] as? JSON {
                _=try call(["method":"project.close","path":path,"save":false])
                let restored=try restore(document,previousRoot:text(saved["storageRoot"]))
                try JSONSerialization.data(withJSONObject:restored,options:.sortedKeys)
                    .write(to:URL(fileURLWithPath:path).appendingPathComponent("project.concat"),options:.atomic)
                _=try call(["method":"project.open","path":path])
            }
            // Restored documents already own their media list. Reimport only newly
            // added library assets so a removed engine media item stays removed.
            let saved=project["concat"] as? JSON
            let knownAssets=Set(jsonItems(saved?["mediaPaths"]).map { text($0["id"]) })
            let restoredView=try call(["method":"project.get","path":path]) as? JSON ?? [:]
            let restoredProject=restoredView["project"] as? JSON ?? [:]
            let restoredPaths=Set(jsonItems(restoredProject["media"]).map { text($0["path"]) })
            for asset in assets where text(asset["imageAdaptationError"]).isEmpty && !knownAssets.contains(text(asset["id"])) && !restoredPaths.contains(text(asset["path"])) {
                _=try call(["method":"media.import","path":path,"file":text(asset["path"])])
            }
            let session=Session(draft:text(message["draftId"]),path:path,media:assets)
            let view=try call(["method":"project.get","path":path]) as? JSON ?? [:]
            let state=view["project"] as? JSON ?? [:]
            let timelines=jsonItems(state["timelines"])
            let timeline=timelines.first { text($0["id"]) == text(state["activeTimelineId"]) } ?? timelines.first ?? [:]
            if let track=jsonItems(timeline["tracks"]).first { session.symbols["mainTrack"]=text(track["id"]) }
            for asset in assets {
                if let media=jsonItems(state["media"]).first(where:{text($0["path"]) == text(asset["path"])}) {
                    session.symbols["asset:"+text(asset["id"])]=text(media["id"])
                }
            }
            sessions[token]=session
            return token
        } catch {
            _=try? call(["method":"project.close","path":path,"save":false])
            try? FileManager.default.removeItem(atPath:path)
            throw error
        }
    }
    private func snapshot(_ token: String) throws -> JSON {
        guard let session=sessions[token] else { throw LocalError("剪辑会话已结束。") }
        return ["session":token,"view":try call(["method":"project.get","path":session.path]),
            "storageRoot":root.path,"mediaPaths":session.media.map { ["id":text($0["id"]),"path":text($0["path"])] }]
    }
    private func close(_ token: String) throws {
        guard let session=sessions[token] else { return }
        let ownedExports=exports.values.filter { $0.token == token }
        exportQueue.removeAll { id in ownedExports.contains { $0.id == id } }
        // ProjectClose cancels and joins its jobs before the session is released.
        _=try call(["method":"project.close","path":session.path,"save":false])
        if ownedExports.contains(where:{ $0.id == activeExport }) { activeExport="" }
        for item in ownedExports { exports.removeValue(forKey:item.id) }
        sessions.removeValue(forKey:token)
        for job in session.jobs.keys { renderSessions.removeValue(forKey:job) }
        try collectEvents()
        try advanceExports()
    }
    private func advanceExports() throws {
        if let active=exports[activeExport],!active.nativeJob.isEmpty {
            var status=try call(["method":"export.status","job":active.nativeJob]) as? JSON ?? [:]
            status["job"]=active.id
            active.status=status
            if text(status["state"]) != "running" { activeExport="" }
        }
        while activeExport.isEmpty && !exportQueue.isEmpty {
            let id=exportQueue.removeFirst()
            guard let item=exports[id],sessions[item.token] != nil else { continue }
            do {
                let result=try call(item.request) as? JSON ?? [:]
                item.nativeJob=text(result["job"])
                guard !item.nativeJob.isEmpty else { throw LocalError("导出任务未启动。") }
                item.status.merge(result) { _,new in new }
                item.status["job"]=id
                item.status["state"]="running"
                item.status["stage"]="正在导出"
                activeExport=id
            } catch {
                item.status=["job":id,"state":"failed","error":["message":error.localizedDescription]]
            }
        }
    }
    private func exportStatus(_ id: String) throws -> JSON {
        try advanceExports()
        guard let item=exports[id] else { throw LocalError("剪辑任务已失效。") }
        return item.status
    }
    private func collectEvents() throws {
        let events=try decode(nous_engine_events(handle)) as? [JSON] ?? []
        for original in events {
            var event=original
            let nativeJob=text(original["job"])
            if let queued=exports.values.first(where:{ !$0.nativeJob.isEmpty && $0.nativeJob == nativeJob }) {
                event["job"]=queued.id
            }
            let name=text(event["event"]),job=text(event["job"])
            if name.hasSuffix(".done") || name.hasSuffix(".failed") { terminalEvents[job]=event }
            pendingEvents.removeAll { text($0["event"]) == name && text($0["job"]) == job && name.hasSuffix(".progress") }
            pendingEvents.append(event)
        }
        if pendingEvents.count > 256 { pendingEvents=Array(pendingEvents.suffix(256)) }
        // Results for open sessions must survive other sessions polling events.
        let active=Set(sessions.values.flatMap { $0.jobs.keys })
        terminalEvents=terminalEvents.filter { active.contains($0.key) }
    }
    private func dispatch(_ raw: JSON,session: Session) throws -> Any {
        var input=raw
        if text(input["method"]) == "preview.frame", input["output"] is String {
            input["output"]=URL(fileURLWithPath:session.path).appendingPathComponent(UUID().uuidString+".png").path
        }
        var request=try resolve(input,session:session) as? JSON ?? [:]
        let method=text(request["method"])
        if projectPathMethods.contains(method) || method == "media.selectRegion" { request["path"]=session.path }
        if method == "project.create" || method == "template.instantiate" {
            request["location"]=URL(fileURLWithPath:session.path).deletingLastPathComponent().path
            request["name"]=UUID().uuidString.lowercased()
        }
        if method.hasSuffix(".cancel") || method == "export.status" {
            guard session.jobs[text(request["job"])] != nil else { throw LocalError("不能操作其他剪辑会话的任务。") }
        }
        if ["export.run","project.cover"].contains(method) && request["output"] == nil {
            request["output"]=URL(fileURLWithPath:session.path).appendingPathComponent(UUID().uuidString+(method == "export.run" ? ".mp4" : ".png")).path
        }
        if method == "export.run" {
            guard let token=sessions.first(where:{ $0.value === session })?.key else { throw LocalError("剪辑会话已失效。") }
            let id="export-"+UUID().uuidString.lowercased()
            let item=QueuedExport(id:id,token:token,request:request)
            exports[id]=item; exportQueue.append(id); session.jobs[id]=method
            try advanceExports()
            return item.status
        }
        let job=text(request["job"])
        if let item=exports[job],method == "export.status" { return try exportStatus(item.id) }
        if let item=exports[job],method == "export.cancel" {
            if item.nativeJob.isEmpty {
                exportQueue.removeAll { $0 == item.id }
                item.status=["job":item.id,"state":"cancelled"]
            } else if text(item.status["state"]) == "running" {
                _=try call(["method":"export.cancel","job":item.nativeJob])
            }
            return try exportStatus(item.id)
        }
        let result=try call(request)
        if let reply=result as? JSON {
            let created=text(reply["createdId"])
            if !created.isEmpty { session.symbols["last"]=created }
            let job=text(reply["job"])
            if !job.isEmpty && method != "export.status" { session.jobs[job]=method }
            if ["project.create","template.instantiate"].contains(method) {
                let name=text(request["name"])
                _=try call(["method":"project.close","path":session.path,"save":false])
                session.path=URL(fileURLWithPath:text(request["location"])).appendingPathComponent(name).path
            }
        }
        return result
    }
    private func safeFile(_ value: String) throws -> String {
        let url=URL(fileURLWithPath:value).standardizedFileURL.resolvingSymlinksInPath()
        let base=root.standardizedFileURL.resolvingSymlinksInPath().path
        guard url.path.hasPrefix(base+"/") else { throw LocalError("剪辑文件超出当前应用目录。") }
        return url.path
    }
    private func resolve(_ value: Any,session: Session,key: String = "") throws -> Any {
        if let string=value as? String {
            if ["clipId","trackId","mediaId","timelineId","clipIds","mediaIds"].contains(key),string.hasPrefix("$") {
                guard let replacement=session.symbols[String(string.dropFirst())] else { throw LocalError("剪辑指令引用了不存在的素材或轨道。") }
                return replacement
            }
            if ["path","file","mask","newPath","output","template","location"].contains(key) {
                if string.hasPrefix("$asset:") {
                    guard let asset=session.media.first(where:{ text($0["id"]) == String(string.dropFirst(7)) }) else { throw LocalError("素材已移除。") }
                    return text(asset["path"])
                }
                return try safeFile(string)
            }
            return string
        }
        if let values=value as? [Any] { return try values.map { try resolve($0,session:session,key:key) } }
        if let object=value as? JSON {
            var result: JSON=[:]
            for (field,item) in object { result[field]=try resolve(item,session:session,key:field) }
            return result
        }
        return value
    }
    private func restore(_ value: Any,previousRoot: String,key: String = "") throws -> Any {
        if let string=value as? String,["path","file","newPath"].contains(key),string.hasPrefix("/") {
            let updated = !previousRoot.isEmpty && string.hasPrefix(previousRoot+"/") ? root.path+String(string.dropFirst(previousRoot.count)) : string
            return try safeFile(updated)
        }
        if let list=value as? [Any] { return try list.map { try restore($0,previousRoot:previousRoot,key:key) } }
        if let object=value as? JSON {
            var result: JSON=[:]
            for (field,item) in object { result[field]=try restore(item,previousRoot:previousRoot,key:field) }
            return result
        }
        return value
    }
    private func decode(_ pointer: UnsafeMutablePointer<CChar>?) throws -> Any {
        guard let pointer else { throw LocalError("Concat 未返回结果。") }
        defer { nous_engine_string_free(pointer) }
        guard let data=String(cString:pointer).data(using:.utf8),let reply=try JSONSerialization.jsonObject(with:data) as? JSON else { throw LocalError("无法读取 Concat 结果。") }
        if let error=reply["error"] as? JSON { throw LocalError(text(error["message"])) }
        return reply["result"] ?? NSNull()
    }
    private func call(_ request: JSON) throws -> Any {
        let method=text(request["method"])
        let identifier=ModelIdentifier(kind:text(request["kind"]),id:text(request["id"]))
        if method == "models.delete" && bundledModelIDs.contains(identifier) {
            throw LocalError("该模型已内置在安装包中，无法单独删除。")
        }
        let value=String(decoding:try JSONSerialization.data(withJSONObject:request),as:UTF8.self)
        let result=try value.withCString { try decode(nous_engine_call(handle,$0)) }
        guard method == "models.list",var inventory=result as? JSON else { return result }
        for (key,kind) in [("transcribers","transcriber"),("speech","speech")] {
            guard let models=inventory[key] as? [JSON] else { continue }
            inventory[key]=models.map { model in
                var entry=model
                entry["bundled"]=bundledModelIDs.contains(ModelIdentifier(kind:kind,id:text(model["id"])))
                return entry
            }
        }
        return inventory
    }
    deinit { if handle != 0 { nous_engine_close(handle) } }
    #endif
}
