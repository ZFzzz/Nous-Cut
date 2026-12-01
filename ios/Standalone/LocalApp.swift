import AVFoundation
import AVKit
import CryptoKit
import ImageIO
import PhotosUI
import Security
import SwiftUI
import UIKit
import UniformTypeIdentifiers
@preconcurrency import WebKit

typealias JSON = [String: Any]

struct LocalError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

func readJSON(_ url: URL) throws -> JSON {
    guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? JSON else {
        throw LocalError("无法读取草稿或模板。")
    }
    return object
}

func jsonItems(_ value: Any?) -> [JSON] { value as? [JSON] ?? [] }
func text(_ value: Any?) -> String { value as? String ?? "" }
func number(_ value: Any?, _ fallback: Double = 0) -> Double { (value as? NSNumber)?.doubleValue ?? fallback }

struct LocalTemplate {
    let id: String
    let url: URL
    let document: JSON

    var name: String { text(document["name"]) }
    var timeline: JSON {
        let timelines = jsonItems(document["timelines"])
        return timelines.first { text($0["id"]) == text(document["activeTimelineId"]) } ?? timelines.first ?? [:]
    }

    var summary: JSON {
        let clips = jsonItems(timeline["clips"])
        let video = timeline["video"] as? JSON ?? [:]
        let slots: [JSON] = jsonItems(document["media"]).filter { $0["placeholder"] as? Bool == true }.compactMap { item in
            let id = text(item["id"])
            guard let clip = clips.first(where: { text($0["mediaId"]) == id }) else { return nil }
            return ["id":id,"label":text(item["name"]),"duration":Int((number(clip["duration"])*1000).rounded())]
        }
        let titles: [JSON] = clips.filter { text($0["kind"]) == "text" }.sorted { number($0["start"]) < number($1["start"]) }.map { clip in
            ["id":text(clip["id"]),"label":text(clip["name"]),"start":number(clip["start"]),
             "text":text((clip["text"] as? JSON)?["content"])]
        }
        return ["id":id,"name":name,"canvas":["width":number(video["width"],1920),"height":number(video["height"],1080)],
                "shots":slots,"titles":titles]
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class ReferenceRedirect: NSObject, URLSessionTaskDelegate {
    let xiaohongshu: Bool

    init(xiaohongshu: Bool) { self.xiaohongshu = xiaohongshu }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
              !xiaohongshu || IsXiaohongshuMediaURL(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

private struct Upload {
    let draft: String
    let file: URL
    let name: String
    var size: Int
}

final class LocalLibrary {
    let root: URL
    private lazy var concat = NativeConcatEngine(root:root)
    let templates: [LocalTemplate]
    private let files = FileManager.default
    private let uploadLimit = 160 * 1024 * 1024
    private var uploads: [String: Upload] = [:]
    private let keyName = "NousCut.Provider"
    private let providerSession = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    @MainActor private var referenceProgress: JSON?
    @MainActor private var trialRenderProgress: [String: String] = [:]
    @MainActor private var requestCancellations: [String: () -> Void] = [:]

    init() throws {
        #if targetEnvironment(simulator)
        let testRoot = ProcessInfo.processInfo.environment["NOUS_CUT_TEST_LIBRARY"].map { URL(fileURLWithPath: $0) }
        #else
        let testRoot: URL? = nil
        #endif
        root = testRoot ?? files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("NousCut", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        templates = []
    }

    private var manifest: URL { root.appendingPathComponent("library.json") }

    private func keyQuery() -> JSON {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:keyName,kSecAttrAccount as String:"active"]
    }

    private func config() throws -> JSON? {
        var query = keyQuery()
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        #if targetEnvironment(simulator)
        if status == errSecMissingEntitlement {
            let fallback = root.appendingPathComponent("simulator-config.json")
            return files.fileExists(atPath:fallback.path) ? try readJSON(fallback) : nil
        }
        #endif
        guard status == errSecSuccess, let data = result as? Data else {
            throw LocalError("无法读取模型设置。请解锁设备后重试。")
        }
        return try JSONSerialization.jsonObject(with: data) as? JSON
    }

    private func saveConfig(_ config: JSON) throws {
        let data = try JSONSerialization.data(withJSONObject: config)
        let query = keyQuery()
        let update = [kSecValueData as String:data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var record = query
            record[kSecValueData as String] = data
            record[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(record as CFDictionary, nil)
        }
        #if targetEnvironment(simulator)
        if status == errSecMissingEntitlement {
            try data.write(to:root.appendingPathComponent("simulator-config.json"),options:.atomic)
            return
        }
        #endif
        guard status == errSecSuccess else {
            throw LocalError("无法保存模型设置（钥匙串错误 \(status)）。")
        }
    }

    private func validID(_ id: String) -> Bool {
        id.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil
    }

    func draftFolder(_ id: String) throws -> URL {
        guard validID(id) else { throw LocalError("无效的草稿。") }
        return root.appendingPathComponent(id, isDirectory: true)
    }

    func mediaURL(draft: String, file: String) -> String { "nouscut-file://\(draft)/\(file)" }

    func assetURL(draft: String, filename: String) throws -> URL {
        guard filename.range(of: "^[a-f0-9]{32}(\\.cover)?\\.[a-z0-9]{1,10}$", options: .regularExpression) != nil else {
            throw LocalError("无效的素材。")
        }
        return try draftFolder(draft).appendingPathComponent(filename)
    }

    func fileURL(_ url: URL) throws -> URL {
        guard url.scheme == "nouscut-file", let host = url.host, url.path == "/" + url.lastPathComponent else {
            throw LocalError("无法读取本机视频。")
        }
        return try assetURL(draft:host,filename:url.lastPathComponent)
    }

    private func beginUpload(draft: String, id: String, name: String) throws {
        guard validID(id), uploads[id] == nil else { throw LocalError("无效的上传。") }
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        let suffix = ext.range(of:"^[a-z0-9]{1,10}$",options:.regularExpression) != nil ? ext : "media"
        let file = try assetURL(draft:draft,filename:id+"."+suffix)
        try files.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        guard files.createFile(atPath:file.path,contents:nil) else { throw LocalError("无法写入素材。") }
        uploads[id] = Upload(draft:draft,file:file,name:String(name.prefix(150)),size:0)
    }

    private func appendUpload(id: String, base64: String) throws {
        guard var upload = uploads[id], let bytes = Data(base64Encoded:base64), bytes.count <= 512 * 1024,
              upload.size + bytes.count <= uploadLimit else { throw LocalError("文件超过 160 MB 或无法读取。") }
        let handle = try FileHandle(forWritingTo:upload.file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf:bytes)
        upload.size += bytes.count
        uploads[id] = upload
    }

    private func saveCover(_ image: CGImage, draft: String, id: String) throws -> String {
        let name = id+".cover.jpg"
        let file = try assetURL(draft:draft,filename:name)
        guard let destination = CGImageDestinationCreateWithURL(file as CFURL,UTType.jpeg.identifier as CFString,1,nil) else {
            throw LocalError("无法生成素材缩略图。")
        }
        CGImageDestinationAddImage(destination,image,[kCGImageDestinationLossyCompressionQuality:0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw LocalError("无法生成素材缩略图。") }
        return mediaURL(draft:draft,file:name)
    }

    func registerSelectionMask(_ data: Data,draft: String,sourceAssetID: String,clipID: String,jobID: String,revision: Int) async throws -> JSON {
        guard !data.isEmpty else { throw LocalError("选区为空，请重新选择。") }
        let id = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
        let file = try assetURL(draft:draft,filename:id+".png")
        try files.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        do {
            try data.write(to:file,options:.atomic)
            var asset = try await inspectUpload(Upload(draft:draft,file:file,name:"目标选区",size:data.count),id:id)
            guard text(asset["kind"]) == "image" else { throw LocalError("无法读取目标选区。") }
            asset["role"] = "selection-mask"
            asset["visualMask"] = true
            asset["visualMaskSourceAssetId"] = sourceAssetID
            asset["visualMaskClipId"] = clipID
            asset["visualMaskJobId"] = jobID
            asset["visualMaskRevision"] = revision
            return asset
        } catch {
            discardPhotos(draft:draft,names:[file.lastPathComponent,id+".cover.jpg"])
            throw error
        }
    }

    private func migrateRawLibrary(_ input: JSON) throws -> JSON {
        var library = input
        var drafts = jsonItems(library["drafts"])
        var changed = false
        let rawExtensions: Set<String> = ["dng","raw","cr2","cr3","nef","nrw","arw","rw2","orf","raf","pef","srw"]
        for index in drafts.indices {
            var draft = drafts[index]
            let draftID = text(draft["id"])
            guard validID(draftID) else { continue }
            let assets = jsonItems(draft["assets"])
            for asset in assets {
                let oldName = text(asset["file"])
                guard text(asset["kind"]) == "image",
                      jsonItems(draft["assets"]).contains(where:{ text($0["id"]) == text(asset["id"]) && text($0["file"]) == oldName }) else { continue }
                let raw = rawExtensions.contains(URL(fileURLWithPath:oldName).pathExtension.lowercased())
                func markFailed() {
                    var updatedAssets = jsonItems(draft["assets"])
                    if let assetIndex = updatedAssets.firstIndex(where:{ text($0["id"]) == text(asset["id"]) }) {
                        updatedAssets[assetIndex]["imageAdaptationError"] = raw ? "无法解码这张 RAW 照片，请导出为普通图片后重新导入。" : "无法读取这张图片，请重新导入。"
                        draft["assets"] = updatedAssets
                        changed = true
                    }
                }
                guard let oldFile = try? assetURL(draft:draftID,filename:oldName),files.fileExists(atPath:oldFile.path) else { markFailed(); continue }
                let identity = "raw-migration/"+draftID+"/"+oldName
                let newID = SHA256.hash(data:Data(identity.utf8)).prefix(16).map { String(format:"%02x",$0) }.joined()
                let newName = newID+".png"
                guard let newFile = try? assetURL(draft:draftID,filename:newName) else { continue }
                // A referenced PNG can belong to another asset. Only replace an orphan from an interrupted migration.
                func containsTargetReference(_ value: Any, key: String = "") -> Bool {
                    if key == "history" { return false }
                    if let object = value as? JSON { return object.contains { containsTargetReference($0.value,key:$0.key) } }
                    if let array = value as? [Any] { return array.contains { containsTargetReference($0,key:key) } }
                    guard ["file","path","source","url","originalUrl","rendered","cover"].contains(key),let string = value as? String else { return false }
                    return (key == "file" && string == newName) || string == mediaURL(draft:draftID,file:newName) || string.hasSuffix("/"+draftID+"/"+newName)
                }
                guard !containsTargetReference(draft) else { markFailed(); continue }
                do {
                    guard let image = try NativeImageAdaptation.prepare(oldFile,target:newFile,replacingOrphan:true) else { markFailed(); continue }
                    guard image.changed else { continue }
                    let oldPathSuffix = "/"+draftID+"/"+oldName
                    let newURL = mediaURL(draft:draftID,file:newName)
                    func replace(_ value: Any, key: String = "") -> Any {
                        if key == "history" { return value }
                        if let object = value as? JSON {
                            var result: JSON = [:]
                            for (name,item) in object { result[name] = replace(item,key:name) }
                            if let path = object["path"] as? String,path.hasSuffix(oldPathSuffix) {
                                if var size = result["size"] as? JSON { size["width"] = image.width; size["height"] = image.height; result["size"] = size }
                                if result["width"] != nil { result["width"] = image.width }
                                if result["height"] != nil { result["height"] = image.height }
                            }
                            return result
                        }
                        if let array = value as? [Any] { return array.map { replace($0,key:key) } }
                        guard let string = value as? String else { return value }
                        if key == "file" && string == oldName { return newName }
                        if ["path","source","file","url","originalUrl","rendered","cover"].contains(key) {
                            if string == mediaURL(draft:draftID,file:oldName) { return newURL }
                            if string.hasPrefix("/"),string.hasSuffix(oldPathSuffix) { return image.file.path }
                            if let url = URL(string:string),url.isFileURL,url.path.hasSuffix(oldPathSuffix) { return image.file.absoluteString }
                        }
                        return value
                    }
                    draft = replace(draft) as? JSON ?? draft
                    var updatedAssets = jsonItems(draft["assets"])
                    for assetIndex in updatedAssets.indices where text(updatedAssets[assetIndex]["file"]) == newName {
                        updatedAssets[assetIndex].removeValue(forKey:"imageAdaptationError")
                    }
                    draft["assets"] = updatedAssets
                    // Cached renders were made from the old decoder input. Rebuild
                    // them after migration; the undo and redo projects above keep
                    // their edits and now point at the same converted image.
                    draft["rendered"] = NSNull()
                    draft["exported"] = NSNull()
                    if var trial = draft["trial"] as? JSON {
                        trial["rendered"] = NSNull()
                        trial["original"] = NSNull()
                        trial["needsRender"] = true
                        draft["trial"] = trial
                    }
                    changed = true
                } catch {
                    // A damaged RAW does not prevent unrelated drafts from loading.
                    markFailed()
                }
            }
            drafts[index] = draft
        }
        guard changed else { return input }
        library["drafts"] = drafts
        try JSONSerialization.data(withJSONObject:library).write(to:manifest,options:.atomic)
        return library
    }

    private func finishUpload(id: String) async throws -> JSON {
        guard let item = uploads[id], item.size > 0 else { throw LocalError("这个文件没有内容。") }
        let asset = try await inspectUpload(item, id: id)
        uploads.removeValue(forKey:id)
        return asset
    }

    private func inspectUpload(_ item: Upload, id: String, forceVideo: Bool = false) async throws -> JSON {
        let adapted = forceVideo ? nil : try await Task.detached(priority:.userInitiated) { try NativeImageAdaptation.prepare(item.file) }.value
        let mediaFile = adapted?.file ?? item.file
        var asset: JSON = ["id":id,"name":item.name,"file":mediaFile.lastPathComponent]
        if adapted?.changed == true { asset["imageAdapted"] = true }
        do {
        if adapted != nil, let source = CGImageSourceCreateWithURL(mediaFile as CFURL,nil),
           let type = (CGImageSourceGetType(source) as String?).flatMap(UTType.init), type.conforms(to:.image),
           let thumb = CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,
             kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:480] as CFDictionary) {
            asset["kind"] = "image"
            asset["cover"] = try saveCover(thumb,draft:item.draft,id:id)
        } else {
            let clip = AVURLAsset(url:mediaFile)
            let duration = try await clip.load(.duration).seconds
            guard duration.isFinite, duration > 0 else { throw LocalError("无法识别素材格式。") }
            let videos = try await clip.loadTracks(withMediaType:.video)
            let audio = try await clip.loadTracks(withMediaType:.audio)
            guard !videos.isEmpty || !audio.isEmpty else { throw LocalError("无法识别素材格式。") }
            if forceVideo && videos.isEmpty { throw LocalError("请选择用作参考的视频。") }
            asset["kind"] = videos.isEmpty ? "audio" : "video"
            asset["hasAudio"] = !audio.isEmpty
            asset["duration"] = duration
            if !videos.isEmpty {
                let generator = AVAssetImageGenerator(asset:clip)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width:480,height:480)
                if let image = try? await generator.image(at:.zero).image {
                    asset["cover"] = try saveCover(image,draft:item.draft,id:id)
                }
            }
        }
        if mediaFile != item.file { try? files.removeItem(at:item.file) }
        return asset
        } catch {
            if mediaFile != item.file { try? files.removeItem(at:mediaFile) }
            throw error
        }
    }

    private func adoptConcatMedia(_ message: JSON) async throws -> [JSON] {
        let draft=text(message["draftId"])
        let folder=try draftFolder(draft)
        try files.createDirectory(at:folder,withIntermediateDirectories:true)
        let base=root.standardizedFileURL.resolvingSymlinksInPath().path+"/"
        var result: [JSON]=[]
        for media in jsonItems(message["media"]) {
            let source=URL(fileURLWithPath:text(media["path"])).standardizedFileURL.resolvingSymlinksInPath()
            guard source.path.hasPrefix(base) else { throw LocalError("生成的素材超出应用目录。") }
            let identity=text(media["id"])+"/"+String(source.path.dropFirst(base.count))
            let id=SHA256.hash(data:Data(identity.utf8)).prefix(16).map { String(format:"%02x",$0) }.joined()
            let ext=source.pathExtension.lowercased()
            guard ext.range(of:"^[a-z0-9]{1,10}$",options:.regularExpression) != nil else { throw LocalError("生成的素材格式无效。") }
            let target=try assetURL(draft:draft,filename:id+"."+ext)
            let created = !files.fileExists(atPath:target.path)
            if created { try files.copyItem(at:source,to:target) }
            do {
                let size=(try files.attributesOfItem(atPath:target.path)[.size] as? NSNumber)?.intValue ?? 0
                let upload=Upload(draft:draft,file:target,name:text(media["name"]).nilIfEmpty ?? source.lastPathComponent,size:size)
                var asset=try await inspectUpload(upload,id:id)
                asset["path"]=try assetURL(draft:draft,filename:text(asset["file"])).path
                asset["mediaId"]=text(media["id"])
                result.append(asset)
            } catch {
                if created { discardPhotos(draft:draft,names:[target.lastPathComponent,id+".cover.jpg"]) }
                throw error
            }
        }
        return result
    }

    @MainActor
    func importPhoto(_ provider: NSItemProvider, draft: String, referenceVideo: Bool = false) async throws -> JSON {
        guard let identifier = provider.registeredTypeIdentifiers.first(where: { identifier in
            guard let type = UTType(identifier) else { return false }
            return type.conforms(to: .movie) || (!referenceVideo && type.conforms(to: .image))
        }) else { throw LocalError("请选择照片或视频。") }
        let id = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
        let folder = try draftFolder(draft)
        try files.createDirectory(at:folder,withIntermediateDirectories:true)
        let suggestedName = provider.suggestedName
        let limit = uploadLimit
        let item: Upload = try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier:identifier) { source, error in
                do {
                    guard let source else { throw error ?? LocalError("无法读取相册素材。") }
                    let size = try source.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
                    guard size > 0 else { throw LocalError("这个文件没有内容。") }
                    guard size <= limit else { throw LocalError("单个文件最多 160 MB。") }
                    let ext = source.pathExtension.lowercased()
                    let suffix = ext.range(of:"^[a-z0-9]{1,10}$",options:.regularExpression) != nil
                        ? ext : UTType(identifier)?.preferredFilenameExtension ?? "media"
                    let file = folder.appendingPathComponent(id+"."+suffix)
                    let suggested = suggestedName ?? source.lastPathComponent
                    let name = URL(fileURLWithPath:suggested).pathExtension.isEmpty ? suggested+"."+suffix : suggested
                    try FileManager.default.copyItem(at:source,to:file)
                    continuation.resume(returning:Upload(draft:draft,file:file,name:String(name.prefix(150)),size:size))
                } catch { continuation.resume(throwing:error) }
            }
        }
        if referenceVideo { return ["id":id,"name":item.name,"file":item.file.lastPathComponent,"kind":"video"] }
        do { return try await inspectUpload(item,id:id,forceVideo:UTType(identifier)?.conforms(to:.movie) == true) }
        catch {
            discardPhotos(draft:draft,names:[item.file.lastPathComponent])
            throw error
        }
    }

    func importPhoto(_ asset: PHAsset, draft: String, referenceVideo: Bool = false) async throws -> JSON {
        let resources = PHAssetResource.assetResources(for: asset)
        let kinds: [PHAssetResourceType] = asset.mediaType == .video ? [.fullSizeVideo,.video] : [.fullSizePhoto,.photo]
        guard let resource = kinds.lazy.compactMap({ kind in resources.first { $0.type == kind } }).first else {
            throw LocalError("无法读取相册素材。")
        }
        let id = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
        let name = resource.originalFilename
        let ext = URL(fileURLWithPath:name).pathExtension.lowercased()
        let suffix = ext.range(of:"^[a-z0-9]{1,10}$",options:.regularExpression) != nil ? ext : "media"
        let file = try assetURL(draft:draft,filename:id+"."+suffix)
        try files.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void,Error>) in
                PHAssetResourceManager.default().writeData(for:resource,toFile:file,options:options) { error in
                    if let error { continuation.resume(throwing:error) }
                    else { continuation.resume() }
                }
            }
            let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
            guard size > 0 else { throw LocalError("这个文件没有内容。") }
            guard size <= uploadLimit else { throw LocalError("单个文件最多 160 MB。") }
            if referenceVideo { return ["id":id,"name":String(name.prefix(150)),"file":file.lastPathComponent,"kind":"video"] }
            return try await inspectUpload(Upload(draft:draft,file:file,name:String(name.prefix(150)),size:size),id:id,forceVideo:asset.mediaType == .video)
        } catch {
            discardPhotos(draft:draft,names:[file.lastPathComponent])
            throw error
        }
    }

    func discardPhotos(draft: String, names: [String]) {
        for name in names {
            guard let file = try? assetURL(draft:draft,filename:name) else { continue }
            try? files.removeItem(at:file)
            try? files.removeItem(at:file.deletingPathExtension().appendingPathExtension("cover.jpg"))
        }
    }

    @MainActor
    private func updateReferenceProgress(_ draft: String, _ status: String) {
        referenceProgress = ["id":draft,"status":status]
    }

    private func slotCover(_ image: CGImage, box: CGRect) -> CGImage {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let rect = CGRect(x:box.minX*width,y:box.minY*height,width:box.width*width,height:box.height*height).integral
        return image.cropping(to:rect) ?? image
    }

    @MainActor
    private func analyzeReferenceAudio(_ source: URL, draft: String, duration: Double) async throws -> JSON {
        var result: JSON = ["transcript":[] as [JSON],"beats":[] as [JSON]]
        do {
            if try await AVURLAsset(url:source).loadTracks(withMediaType:.audio).isEmpty {
                result["transcriptStatus"] = "noAudio"
                result["beatStatus"] = "noAudio"
                return result
            }
        } catch {
            try Task.checkCancellation()
            result["transcriptStatus"] = "failed"
            result["beatStatus"] = "failed"
            return result
        }
        let filename = source.lastPathComponent
        var session = ""
        func call(_ request: JSON) async throws -> JSON {
            try Task.checkCancellation()
            return try await concat.perform(["operation":"concat.call","draftId":draft,"session":session,
                "request":request],library:self) as? JSON ?? [:]
        }
        func wait(_ job: String) async throws -> JSON {
            guard !job.isEmpty else { throw LocalError("分析任务未启动。") }
            while true {
                try Task.checkCancellation()
                let status = try await concat.perform(["operation":"concat.job","draftId":draft,"session":session,
                    "job":job],library:self) as? JSON ?? [:]
                switch text(status["state"]) {
                case "done":
                    return status["result"] as? JSON ?? status["event"] as? JSON ?? [:]
                case "running":
                    try await Task.sleep(nanoseconds:250_000_000)
                default:
                    throw LocalError("参考音频分析未完成。")
                }
            }
        }
        func close() async {
            guard !session.isEmpty else { return }
            do {
                _ = try await concat.perform(["operation":"concat.close","draftId":draft,"session":session],library:self)
                let folder = try draftFolder(draft).appendingPathComponent("engine",isDirectory:true)
                try? files.removeItem(at:folder.appendingPathComponent(session,isDirectory:true))
            } catch { }
        }
        do {
            try Task.checkCancellation()
            updateReferenceProgress(draft,"正在识别参考视频口播")
            let opened = try await concat.perform(["operation":"concat.open","draftId":draft,
                "assets":[["id":"reference","file":filename]],"project":[:]],library:self) as? JSON ?? [:]
            session = text(opened["session"])
            guard !session.isEmpty else { throw LocalError("未能建立分析会话。") }
            do {
                let modelList = try await call(["method":"models.list"])
                let models = jsonItems(modelList["transcribers"])
                if let model = ["base","small","tiny"].first(where:{ id in
                    models.contains { text($0["id"]) == id && $0["downloaded"] as? Bool == true }
                }) {
                    let added = try await call(["method":"edit.apply","command":["op":"addClipAtFirstFree",
                        "mediaId":"$asset:reference","start":0]])
                    let started = try await call(["method":"captions.transcribe","clipId":text(added["createdId"]),"model":model])
                    let speech = try await wait(text(started["job"]))
                    guard speech["segments"] is [JSON] else { throw LocalError("未收到口播识别结果。") }
                    result["transcript"] = jsonItems(speech["segments"]).compactMap { segment -> JSON? in
                        let start = max(0,number(segment["start"],duration))
                        let end = min(duration,number(segment["end"]))
                        let words = text(segment["text"]).trimmingCharacters(in:.whitespacesAndNewlines)
                        guard end > start,!words.isEmpty else { return nil }
                        return ["start":start,"end":end,"text":words]
                    }
                    result["transcriptStatus"] = "done"
                } else {
                    result["transcriptStatus"] = "unavailable"
                }
            } catch {
                try Task.checkCancellation()
                result["transcriptStatus"] = "failed"
            }
            updateReferenceProgress(draft,"正在分析参考视频节拍")
            do {
                let started = try await call(["method":"audio.beats","file":"$asset:reference"])
                let rhythm = try await wait(text(started["job"]))
                guard rhythm["beats"] is [JSON] else { throw LocalError("未收到节拍分析结果。") }
                let beats = jsonItems(rhythm["beats"]).filter { (0..<duration).contains(number($0["time"],-1)) }
                result["beats"] = beats
                if !beats.isEmpty,let tempo = rhythm["tempo"] as? NSNumber,tempo.doubleValue > 0 {
                    result["bpm"] = tempo
                }
                result["beatStatus"] = "done"
            } catch {
                try Task.checkCancellation()
                result["beatStatus"] = "failed"
            }
            await close()
        } catch {
            await close()
            try Task.checkCancellation()
            result["transcriptStatus"] = "failed"
            result["beatStatus"] = "failed"
        }
        return result
    }

    private func reference(at url: URL, draft: String) async throws -> JSON {
        let scan = try await ReferenceScan.run(url) { phase in
            switch phase {
            case .scenes:
                await self.updateReferenceProgress(draft,"正在分析镜头")
            case .slots:
                await self.updateReferenceProgress(draft,"正在定位原模板的照片框")
            case let .text(completed,total):
                await self.updateReferenceProgress(draft,"正在识别文字 · \(completed)/\(total) 个镜头")
            }
        }
        let shots: [JSON] = try scan.slots.prefix(60).enumerated().map { index,slot in
            let coverID = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
            let start = Int((slot.start*1000).rounded())
            let end = Int((slot.end*1000).rounded())
            let box: [Double] = [slot.box.minX,slot.box.minY,slot.box.width,slot.box.height].map { value in
                let number = Double(value)
                return (number*10000).rounded()/10000
            }
            return ["duration":max(100,end-start),"sourceStart":start,"sourceEnd":end,"box":box,
                    "label":"素材 \(index+1)","cover":try saveCover(slotCover(slot.image,box:slot.box),draft:draft,id:coverID)]
        }
        let filename = draft+"."+url.pathExtension
        let source = try assetURL(draft:draft,filename:filename)
        try files.moveItem(at:url,to:source)
        var analysis = try await analyzeReferenceAudio(source,draft:draft,duration:scan.duration)
        var start = 0.0
        analysis["scenes"] = try scan.shots.map { shot -> JSON in
            let end = start+shot.duration
            defer { start = end }
            try Task.checkCancellation()
            let coverID = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
            return ["start":start,"end":end,"keyframe":shot.keyframe,"labels":shot.labels,
                    "cover":try saveCover(shot.image,draft:draft,id:coverID)]
        }
        return ["canvas":["width":scan.width,"height":scan.height],"duration":scan.duration,
                "shots":shots,"titles":scan.titles,"analysis":analysis,"source":mediaURL(draft:draft,file:filename)]
    }

    private func fetchReference(urlString: String, pageURL: String, draft: String, xiaohongshu: Bool) async throws -> JSON {
        guard let url = URL(string:urlString), url.scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else {
            throw LocalError("请上传本地参考视频，或粘贴可直接播放的 HTTPS 视频地址。")
        }
        let ext = url.pathExtension.lowercased()
        let knownExtension = ["mp4","mov","m4v"].contains(ext)
        if xiaohongshu && !IsXiaohongshuMediaURL(url) {
            throw LocalError("小红书视频地址已失效，请返回原帖重试。")
        }
        guard ext != "m3u8", ext != "mpd" else {
            throw LocalError("此网页使用串流播放器。请上传本地视频来生成模板。")
        }
        let folder = try draftFolder(draft)
        try files.createDirectory(at:folder,withIntermediateDirectories:true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 95
        var origin = URLComponents(string:pageURL)
        let pageHost = origin?.scheme == "https" ? origin?.host?.lowercased() : nil
        let sameOrigin = pageHost == host.lowercased() && (origin?.port ?? 443) == (url.port ?? 443)
        if xiaohongshu || sameOrigin {
            let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            let matching = cookies.filter { cookie in
                let domain = cookie.domain.lowercased()
                return domain.hasPrefix(".") ? host.hasSuffix(domain) || host == String(domain.dropFirst()) : host == domain
            }
            configuration.httpCookieStorage?.setCookies(matching,for:url,mainDocumentURL:url)
        }
        let session = URLSession(configuration:configuration,delegate:ReferenceRedirect(xiaohongshu:xiaohongshu),delegateQueue:nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url:url)
        if xiaohongshu {
            request.setValue("https://www.xiaohongshu.com/",forHTTPHeaderField:"Referer")
        } else if pageHost != nil {
            origin?.user = nil
            origin?.password = nil
            origin?.path = "/"
            origin?.query = nil
            origin?.fragment = nil
            request.setValue(origin?.string,forHTTPHeaderField:"Referer")
        }
        let (download, response) = try await session.download(for:request)
        defer { try? files.removeItem(at:download) }
        let size = (try files.attributesOfItem(atPath:download.path)[.size] as? NSNumber)?.intValue ?? 0
        guard (response as? HTTPURLResponse)?.statusCode == 200, size > 0, size <= uploadLimit else {
            throw LocalError(size > uploadLimit ? "参考视频超过 160 MB。" :
                xiaohongshu ? "小红书暂未返回可导入的视频，请返回原帖重试。" : "视频无法读取。")
        }
        let mime = response.mimeType?.lowercased()
        if let mime, !mime.hasPrefix("video/"), mime != "application/octet-stream", mime != "application/mp4" {
            throw LocalError("该网页未提供可导入的视频文件。请尝试上传本地视频。")
        }
        var suffix = knownExtension ? ext : "mp4"
        if !knownExtension, let mime, let detectedExtension = UTType(mimeType:mime)?.preferredFilenameExtension,
           detectedExtension.range(of:"^[a-z0-9]{1,10}$",options:.regularExpression) != nil {
            suffix = detectedExtension
        }
        let destination = folder.appendingPathComponent("reference."+suffix)
        try files.moveItem(at:download,to:destination)
        defer { try? files.removeItem(at:destination) }
        return try await reference(at:destination,draft:draft)
    }

    @MainActor
    private func provider(_ body: JSON) async throws -> JSON {
        guard let url = URL(string:text(body["url"])), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw LocalError("请使用 HTTPS 模型接口。")
        }
        var request = URLRequest(url:url,timeoutInterval:min(90,max(1,number(body["timeout"],15000)/1000)))
        request.httpMethod = text(body["method"]) == "POST" ? "POST" : "GET"
        if request.httpMethod == "POST" { request.httpBody = Data(text(body["body"]).utf8) }
        let headers = body["headers"] as? [String:String] ?? [:]
        for field in ["authorization","content-type"] {
            if let value = headers[field] { request.setValue(value,forHTTPHeaderField:field) }
        }
        let call = Task { try await providerSession.data(for:request) }
        let id = text(body["requestId"])
        if !id.isEmpty { requestCancellations[id] = { call.cancel() } }
        defer { requestCancellations.removeValue(forKey:id) }
        let background = UIApplication.shared.beginBackgroundTask(withName:"Nous Cut Edit") { call.cancel() }
        defer {
            if background != .invalid {
                Task { @MainActor in UIApplication.shared.endBackgroundTask(background) }
            }
        }
        let (data,response) = try await call.value
        guard data.count <= 2 * 1024 * 1024, let http = response as? HTTPURLResponse,
              let answer = String(data:data,encoding:.utf8) else {
            throw LocalError("模型响应无法读取。")
        }
        return ["status":http.statusCode,"body":answer]
    }

    @MainActor
    private func analyzeReference(requestID: String = "", _ work: @escaping () async throws -> JSON) async throws -> JSON {
        let analysis = Task {
            try Task.checkCancellation()
            let result = try await work()
            try Task.checkCancellation()
            return result
        }
        if !requestID.isEmpty { requestCancellations[requestID] = { analysis.cancel() } }
        let background = UIApplication.shared.beginBackgroundTask(withName:"Nous Cut Reference") { analysis.cancel() }
        defer {
            requestCancellations.removeValue(forKey:requestID)
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        }
        return try await analysis.value
    }

    func preview(_ input: JSON) async throws -> AVPlayerItem {
        let project = input["project"] as? JSON ?? [:]
        if project["concat"] is JSON {
            var request=input
            request["settings"]=["resolution":480,"fps":30]
            let result=try await renderConcat(request) as? JSON ?? [:]
            guard let url=URL(string:text(result["url"])) else { throw LocalError("预览视频未生成。") }
            return AVPlayerItem(url:try fileURL(url))
        }
        let document = project["template"] as? JSON
        let template = templates.first { $0.id == text(document?["id"]) }
        let draft = text(input["draftId"])
        var reference: URL?
        if project["reference"] as? Bool == true {
            guard let url = URL(string:text(input["referenceSource"])),url.host == text(document?["id"]) else { throw LocalError("参考视频已移除。") }
            reference = try fileURL(url)
        }
        let sources = try jsonItems(input["assets"]).map {
            try RenderSource(id:text($0["id"]),kind:text($0["kind"]),url:assetURL(draft:draft,filename:text($0["file"])))
        }
        return try await LocalRender.preview(project:project,sources:sources,template:template,referenceSource:reference,
            referenceTitles:jsonItems(input["referenceTitles"]),options:["resolution":480,"fps":30])
    }

    @MainActor
    func handle(_ message: JSON) async throws -> Any {
        let id = text(message["fileId"])
        let draft = text(message["draftId"])
        switch text(message["operation"]) {
        case "load":
            let library: Any
            if files.fileExists(atPath:manifest.path) {
                let saved = try readJSON(manifest)
                library = await Task.detached(priority:.userInitiated) { (try? self.migrateRawLibrary(saved)) ?? saved }.value
            } else { library = NSNull() }
            if let saved = library as? JSON, jsonItems(saved["drafts"]).contains(where:{ number($0["undoImportBaseline"],-1) != 1 && !(($0["undo"] as? [Any]) ?? []).isEmpty }) {
                let backup = root.appendingPathComponent("library-before-undo-baseline-v1.json")
                if !files.fileExists(atPath:backup.path) { try files.copyItem(at:manifest,to:backup) }
            }
            let subjectCutout: Bool
            if #available(iOS 17.0,*) { subjectCutout = true } else { subjectCutout = false }
            var capabilities: JSON = ["subjectCutout":subjectCutout]
            #if NOUS_CONCAT
            let info = try await concat.perform(["operation":"concat.info"],library:self) as? JSON ?? [:]
            capabilities["concat"] = info
            #endif
            return ["library":library,"config":try config() as Any? ?? NSNull(),"templates":templates.map(\.summary),"capabilities":capabilities]
        case "concat.info","concat.open","concat.call","concat.close","concat.cover","concat.adoptOutput","concat.muteOriginal","concat.edit","concat.events","concat.job","concat.cancel":
            return try await concat.perform(message,library:self)
        case "concat.assets":
            return try await adoptConcatMedia(message)
        case "interchange.write":
            return try writeInterchange(message)
        case "save":
            guard let library = message["library"] as? JSON else { throw LocalError("无法保存草稿。") }
            try JSONSerialization.data(withJSONObject:library).write(to:manifest,options:.atomic)
            return NSNull()
        case "setConfig":
            guard let settings = message["config"] as? JSON else { throw LocalError("无效的模型设置。") }
            try saveConfig(settings)
            return NSNull()
        case "getConfigKey":
            return text(try config()?["key"])
        case "provider":
            return try await provider(message)
        case "cancelRequest":
            requestCancellations[text(message["requestId"])]?()
            return NSNull()
        case "beginUpload":
            try beginUpload(draft:draft,id:id,name:text(message["name"]))
            return NSNull()
        case "appendUpload":
            try appendUpload(id:id,base64:text(message["bytes"]))
            return NSNull()
        case "finishUpload":
            return try await finishUpload(id:id)
        case "finishReference":
            guard let upload = uploads[id] else { throw LocalError("参考视频已失效。") }
            defer { referenceProgress = nil }
            let result = try await analyzeReference(requestID:text(message["requestId"])) { try await self.reference(at:upload.file,draft:upload.draft) }
            uploads.removeValue(forKey:id)
            return result
        case "referenceFile":
            defer { referenceProgress = nil }
            let source = try assetURL(draft:text(message["sourceDraft"]),filename:text(message["file"]))
            let folder = try draftFolder(draft)
            try files.createDirectory(at:folder,withIntermediateDirectories:true)
            let copy = folder.appendingPathComponent("reference."+source.pathExtension)
            try files.copyItem(at:source,to:copy)
            return try await analyzeReference(requestID:text(message["requestId"])) { try await self.reference(at:copy,draft:draft) }
        case "concat.fonts":
            let folder = try draftFolder(draft)
            try files.createDirectory(at:folder,withIntermediateDirectories:true)
            let base = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
            var copies: [JSON] = []
            for path in message["paths"] as? [String] ?? [] {
                let source = URL(fileURLWithPath:path).standardizedFileURL.resolvingSymlinksInPath()
                let ext = source.pathExtension.lowercased()
                guard source.path.hasPrefix(base), ["ttf","otf","ttc"].contains(ext) else { throw LocalError("模板字体不在应用目录或格式不受支持。") }
                let name = SHA256.hash(data:Data(source.path.utf8)).prefix(16).map { String(format:"%02x",$0) }.joined() + "." + ext
                let target = try assetURL(draft:draft,filename:name)
                if !files.fileExists(atPath:target.path) { try files.copyItem(at:source,to:target) }
                copies.append(["source":path,"path":target.path])
            }
            return copies
        case "referenceURL","xiaohongshuVideo":
            defer { referenceProgress = nil }
            return try await analyzeReference(requestID:text(message["requestId"])) {
                try await self.fetchReference(urlString:text(message["url"]),pageURL:text(message["pageURL"]),draft:draft,
                                              xiaohongshu:text(message["operation"]) == "xiaohongshuVideo")
            }
        case "referenceProgress":
            return referenceProgress as Any? ?? NSNull()
        case "trialRenderProgress":
            return trialRenderProgress
        case "cancelUpload":
            if let upload = uploads.removeValue(forKey:id) { try? files.removeItem(at:upload.file) }
            return NSNull()
        case "deleteFiles":
            let folder = try draftFolder(draft)
            if files.fileExists(atPath:folder.path) { try files.removeItem(at:folder) }
            return NSNull()
        case "beatAudio":
            let url=try assetURL(draft:draft,filename:text(message["file"]))
            let asset=AVURLAsset(url:url)
            guard let track=try await asset.loadTracks(withMediaType:.audio).first else { throw LocalError("素材没有音频。") }
            let length=try await asset.load(.duration).seconds
            let start=max(0,min(number(message["offset"]),length-0.01))
            let duration=min(120,max(0.01,number(message["duration"])),length-start)
            let reader=try AVAssetReader(asset:asset)
            reader.timeRange=CMTimeRange(start:CMTime(seconds:start,preferredTimescale:60000),
                duration:CMTime(seconds:duration,preferredTimescale:60000))
            let output=AVAssetReaderTrackOutput(track:track,outputSettings:[
                AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:8000,
                AVNumberOfChannelsKey:1,AVLinearPCMBitDepthKey:16,AVLinearPCMIsFloatKey:false,
                AVLinearPCMIsBigEndianKey:false,AVLinearPCMIsNonInterleaved:false])
            guard reader.canAdd(output) else { throw LocalError("无法分析音频。") }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? LocalError("无法读取音频。") }
            var raw=Data()
            while let sample=output.copyNextSampleBuffer() {
                if let block=CMSampleBufferGetDataBuffer(sample) {
                    let length=CMBlockBufferGetDataLength(block)
                    var bytes=Data(count:length)
                    let status=bytes.withUnsafeMutableBytes { buffer in
                        CMBlockBufferCopyDataBytes(block,atOffset:0,dataLength:length,destination:buffer.baseAddress!)
                    }
                    guard status==kCMBlockBufferNoErr else { throw LocalError("无法读取音频采样。") }
                    raw.append(bytes)
                }
            }
            guard reader.status != .failed else { throw reader.error ?? LocalError("音频分析失败。") }
            return raw.base64EncodedString()
        case "saveTemplate":
            guard let sourceURL = URL(string:text(message["url"])) else { throw LocalError("请先生成视频。") }
            let source = try fileURL(sourceURL)
            let folder = try draftFolder(draft)
            try files.createDirectory(at:folder,withIntermediateDirectories:true)
            let copy = folder.appendingPathComponent(UUID().uuidString+".mp4")
            do {
                try files.copyItem(at:source,to:copy)
                return try await analyzeReference { try await self.reference(at:copy,draft:draft) }
            } catch {
                try? files.removeItem(at:folder)
                throw error
            }
        case "render":
            if (message["project"] as? JSON)?["concat"] is JSON {
                return try await renderConcat(message)
            }
            let project = message["project"] as? JSON ?? [:]
            let document = project["template"] as? JSON
            let template = templates.first { $0.id == text(document?["id"]) }
            var referenceSource: URL?
            if project["reference"] as? Bool == true, document != nil {
                let templateID = text(document?["id"])
                guard let url = URL(string:text(message["referenceSource"])), url.host == templateID,
                      url.deletingPathExtension().lastPathComponent == templateID else {
                    throw LocalError("参考视频已移除，请重新导入。")
                }
                referenceSource = try fileURL(url)
            } else if document != nil && template == nil {
                throw LocalError("原模板已移除。")
            }
            let options = message["settings"] as? JSON ?? [:]
            let filename = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()+".mp4"
            let output = try assetURL(draft:draft,filename:filename)
            try files.createDirectory(at:output.deletingLastPathComponent(),withIntermediateDirectories:true)
            let assets = try jsonItems(message["assets"]).map { asset in
                try RenderSource(id:text(asset["id"]),kind:text(asset["kind"]),url:assetURL(draft:draft,filename:text(asset["file"])))
            }
            let referenceTitles = jsonItems(message["referenceTitles"])
            let engine = Task {
                try await LocalRender.run(project:project,sources:assets,template:template,referenceSource:referenceSource,
                                          referenceTitles:referenceTitles,options:options,output:output)
                try Task.checkCancellation()
                return try await self.finishedExport(output,draft:draft,settings:options)
            }
            let requestID = text(message["requestId"])
            if !requestID.isEmpty { requestCancellations[requestID] = { engine.cancel() } }
            defer { requestCancellations.removeValue(forKey:requestID) }
            let task = UIApplication.shared.beginBackgroundTask(withName:"Nous Cut Export") { engine.cancel() }
            defer { if task != .invalid { UIApplication.shared.endBackgroundTask(task) } }
            do { return try await engine.value }
            catch { try? files.removeItem(at:output); throw error }
        default:
            throw LocalError("无法执行此操作。")
        }
    }

    @MainActor
    private func renderConcat(_ message: JSON) async throws -> Any {
        let draft = text(message["draftId"])
        let requestID = text(message["requestId"])
        let reportTrialProgress = !requestID.isEmpty && message["reportTrialProgress"] as? Bool == true
        func reportProgress(_ label: String) {
            if reportTrialProgress { trialRenderProgress[requestID] = label }
        }
        reportProgress("正在准备素材")
        let task = Task { () throws -> JSON in
            var token = ""
            var file = ""
            do {
                var input = message
                input["operation"] = "concat.open"
                let opened = try await concat.perform(input,library:self) as? JSON ?? [:]
                token = text(opened["session"])
                if (message["project"] as? JSON)?["originalAudioMuted"] as? Bool == true {
                    _=try await concat.perform(["operation":"concat.muteOriginal","draftId":draft,"session":token],library:self)
                }
                @MainActor func wait(_ job: String, preparing: Bool) async throws {
                    guard !job.isEmpty else { throw LocalError("剪辑任务未启动。") }
                    while true {
                        try Task.checkCancellation()
                        let status = try await concat.perform(["operation":"concat.job","draftId":draft,"session":token,"job":job],library:self) as? JSON ?? [:]
                        switch text(status["state"]) {
                        case "done": return
                        case "failed","cancelled","canceled": throw LocalError(text((status["error"] as? JSON)?["message"]).nilIfEmpty ?? "合成已停止。")
                        default:
                            let stage = text(status["stage"])
                            switch stage {
                            case "queued": reportProgress("排队等待处理素材")
                            case "等待其他导出完成": reportProgress(stage)
                            case "cutout": reportProgress("正在抠出主体")
                            case "refining": reportProgress("正在细化抠像边缘")
                            case "writing": reportProgress("正在写入处理后的素材")
                            case "mixing audio", "audio": reportProgress("正在混合试剪音轨")
                            case "muxing", "mux": reportProgress("正在写入试剪视频")
                            default: reportProgress(preparing ? "正在准备素材" : "正在合成试剪画面")
                            }
                            try await Task.sleep(nanoseconds:250_000_000)
                        }
                    }
                }
                try Task.checkCancellation()
                let prepared = try await concat.perform(["operation":"concat.call","draftId":draft,"session":token,
                    "request":["method":"project.prepare"]],library:self) as? JSON ?? [:]
                try await wait(text(prepared["job"]),preparing:true)
                reportProgress("正在合成试剪画面")
                input["operation"] = "concat.render"
                input["session"] = token
                let started = try await concat.perform(input,library:self) as? JSON ?? [:]
                file = text(started["file"])
                try await wait(text(started["job"]),preparing:false)
                try Task.checkCancellation()
                reportProgress("正在整理试剪文件")
                let url = try assetURL(draft:draft,filename:file)
                return try await finishedExport(url,draft:draft,settings:message["settings"] as? JSON ?? [:])
            } catch {
                // Closing cancels and joins preparation or export before removing output.
                if !token.isEmpty { _ = try? await concat.perform(["operation":"concat.close","draftId":draft,"session":token],library:self) }
                if !file.isEmpty,let output = try? assetURL(draft:draft,filename:file) { try? files.removeItem(at:output) }
                throw error
            }
        }
        if !requestID.isEmpty { requestCancellations[requestID] = { task.cancel() } }
        let background = UIApplication.shared.beginBackgroundTask(withName:"Nous Cut Concat") { task.cancel() }
        defer {
            requestCancellations.removeValue(forKey:requestID)
            if reportTrialProgress { trialRenderProgress.removeValue(forKey:requestID) }
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        }
        return try await task.value
    }

    private func finishedExport(_ source: URL, draft: String, settings: JSON) async throws -> JSON {
        let type = text(settings["type"]).nilIfEmpty ?? "video"
        let (output,still,width,height,fps) = try await NativeMediaExport.convert(source,type:type,quality:text(settings["gifQuality"]))
        let size = (try files.attributesOfItem(atPath:output.path)[.size] as? NSNumber)?.intValue ?? 0
        var result: JSON = ["url":mediaURL(draft:draft,file:output.lastPathComponent),"size":size,"type":type]
        if let still { result["stillUrl"] = mediaURL(draft:draft,file:still.lastPathComponent) }
        if width > 0 { result["width"] = width; result["height"] = height }
        if fps > 0 { result["fps"] = fps }
        return result
    }
}

enum PhotoSelection {
    case album([PHAsset])
    case system([PHPickerResult])
}

final class StudioController: UIViewController, PHPickerViewControllerDelegate {
    var library: LocalLibrary!
    var studio: NativeStudio!
    private var photoSelection: CheckedContinuation<[PHPickerResult], Never>?
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        do {
            library = try LocalLibrary()
            studio = try NativeStudio(library:library,controller:self)
            let host = UIHostingController(rootView:StudioRoot(studio:studio))
            host.view.backgroundColor = .black
            addChild(host)
            view.addSubview(host.view)
            host.view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                host.view.leadingAnchor.constraint(equalTo:view.leadingAnchor),
                host.view.trailingAnchor.constraint(equalTo:view.trailingAnchor),
                host.view.topAnchor.constraint(equalTo:view.topAnchor),
                host.view.bottomAnchor.constraint(equalTo:view.bottomAnchor)
            ])
            host.didMove(toParent:self)
            Task { await studio.start() }
            #if NOUS_CUT_SMOKE
            if ProcessInfo.processInfo.arguments.contains("--nous-cut-smoke") {
                Task { await LocalSmoke.run(studio:studio,library:library,controller:self) }
            }
            #endif
        } catch {
            let label = UILabel(frame:view.bounds)
            label.autoresizingMask = [.flexibleWidth,.flexibleHeight]
            label.numberOfLines = 0
            label.textAlignment = .center
            label.textColor = .white
            label.text = L("无法打开 Nous Cut")+"\n" + error.localizedDescription
            view.addSubview(label)
        }
    }

    func pickPhotos(limit: Int, durationLimit: Double?, videosOnly: Bool = false) async throws -> PhotoSelection {
        guard photoSelection == nil, presentedViewController == nil else { throw LocalError("相册暂时无法打开。") }
        let assets: [PHAsset]? = await withCheckedContinuation { continuation in
            var didChoose = false
            let close: ([PHAsset]?) -> Void = { assets in
                guard !didChoose else { return }
                didChoose = true
                self.dismiss(animated:true) { continuation.resume(returning:assets) }
            }
            let album = PhotoGallery(limit:limit,durationLimit:durationLimit,videosOnly:videosOnly,finish:{ close($0) },
                                     cancel:{ close([]) },useSystemPicker:{ close(nil) })
            let gallery = UIHostingController(rootView:album.environment(\.locale, Locale(identifier: NativeLocalization.language)))
            gallery.modalPresentationStyle = .fullScreen
            present(gallery,animated:true)
        }
        if let assets { return .album(assets) }
        return .system(await pickSystemPhotos(limit:limit,videosOnly:videosOnly))
    }

    private func pickSystemPhotos(limit: Int, videosOnly: Bool = false) async -> [PHPickerResult] {
        var config = PHPickerConfiguration(photoLibrary:.shared())
        config.filter = videosOnly ? .videos : .any(of:[.images,.videos])
        config.selection = .ordered
        config.selectionLimit = limit
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration:config)
        picker.delegate = self
        picker.isModalInPresentation = true
        return await withCheckedContinuation { continuation in
            photoSelection = continuation
            present(picker,animated:true)
        }
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        let selection = photoSelection
        photoSelection = nil
        picker.dismiss(animated:true) { selection?.resume(returning:results) }
    }

    func showMedia(_ url: URL, share: Bool) throws {
        guard FileManager.default.fileExists(atPath:url.path) else { throw LocalError("成片已移除，请重新导出。") }
        var presenter: UIViewController = self
        while let presented = presenter.presentedViewController, !presented.isBeingDismissed {
            presenter = presented
        }
        if share {
            let panel = UIActivityViewController(activityItems:[url],applicationActivities:nil)
            panel.popoverPresentationController?.sourceView = presenter.view
            panel.popoverPresentationController?.sourceRect = CGRect(x:presenter.view.bounds.midX,y:presenter.view.bounds.midY,width:1,height:1)
            presenter.present(panel,animated:true)
        } else {
            let player = AVPlayerViewController()
            player.player = AVPlayer(url:url)
            presenter.present(player,animated:true) { player.player?.play() }
        }
    }
}

@objc(NousCutSceneDelegate)
final class NousCutSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene:scene)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = StudioController()
        self.window = window
        window.makeKeyAndVisible()
    }
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {}
