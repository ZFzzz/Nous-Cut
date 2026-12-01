import Foundation

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of:&little) { append(contentsOf:$0) }
    }
}

private struct ShareZipEntry {
    let path: String
    let source: URL
}

private enum ShareZip {
    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xedb88320 ^ (value >> 1) : value >> 1 }
        return value
    }
    static func write(_ entries: [ShareZipEntry],to output: URL) throws {
        guard entries.count < Int(UInt16.max) else { throw LocalError("工程包含过多文件。") }
        guard FileManager.default.createFile(atPath:output.path,contents:nil) else { throw LocalError("无法创建分享文件。") }
        let out = try FileHandle(forWritingTo:output)
        defer { try? out.close() }
        var central = Data()
        for entry in entries {
            let path = Data(entry.path.utf8)
            guard path.count <= Int(UInt16.max) else { throw LocalError("工程文件名过长。") }
            let offset = try out.offset()
            guard offset <= UInt64(UInt32.max) else { throw LocalError("工程文件超过分享格式的大小限制。") }
            let input = try FileHandle(forReadingFrom:entry.source)
            var header = Data()
            header.appendLE(UInt32(0x04034b50)); header.appendLE(UInt16(20)); header.appendLE(UInt16(0x0808))
            header.appendLE(UInt16(0)); header.appendLE(UInt16(0)); header.appendLE(UInt16(0))
            header.appendLE(UInt32(0)); header.appendLE(UInt32(0)); header.appendLE(UInt32(0))
            header.appendLE(UInt16(path.count)); header.appendLE(UInt16(0)); header.append(path)
            try out.write(contentsOf:header)
            var crc: UInt32 = 0xffffffff
            var size: UInt64 = 0
            while let block = try input.read(upToCount:1024*1024),!block.isEmpty {
                size += UInt64(block.count)
                guard size <= UInt64(UInt32.max) else { throw LocalError("素材超过分享格式的大小限制。") }
                for byte in block { crc = table[Int((crc ^ UInt32(byte)) & 255)] ^ (crc >> 8) }
                try out.write(contentsOf:block)
            }
            try input.close()
            crc ^= 0xffffffff
            var descriptor = Data()
            descriptor.appendLE(UInt32(0x08074b50)); descriptor.appendLE(crc)
            descriptor.appendLE(UInt32(size)); descriptor.appendLE(UInt32(size))
            try out.write(contentsOf:descriptor)
            var record = Data()
            record.appendLE(UInt32(0x02014b50)); record.appendLE(UInt16(20)); record.appendLE(UInt16(20)); record.appendLE(UInt16(0x0808))
            record.appendLE(UInt16(0)); record.appendLE(UInt16(0)); record.appendLE(UInt16(0)); record.appendLE(crc)
            record.appendLE(UInt32(size)); record.appendLE(UInt32(size)); record.appendLE(UInt16(path.count))
            record.appendLE(UInt16(0)); record.appendLE(UInt16(0)); record.appendLE(UInt16(0)); record.appendLE(UInt16(0))
            record.appendLE(UInt32(0)); record.appendLE(UInt32(offset)); record.append(path)
            central.append(record)
        }
        let offset = try out.offset()
        guard offset <= UInt64(UInt32.max),central.count <= Int(UInt32.max),offset+UInt64(central.count) <= UInt64(UInt32.max) else {
            throw LocalError("工程文件超过分享格式的大小限制。")
        }
        try out.write(contentsOf:central)
        var end = Data()
        end.appendLE(UInt32(0x06054b50)); end.appendLE(UInt16(0)); end.appendLE(UInt16(0))
        end.appendLE(UInt16(entries.count)); end.appendLE(UInt16(entries.count)); end.appendLE(UInt32(central.count)); end.appendLE(UInt32(offset)); end.appendLE(UInt16(0))
        try out.write(contentsOf:end)
    }
}

extension LocalLibrary {
    var interchangeRoot: URL { FileManager.default.temporaryDirectory.appendingPathComponent("NousCutShares",isDirectory:true) }
    func interchangeFile(_ address: String) -> URL? {
        guard let url = URL(string:address),url.isFileURL else { return nil }
        let root = interchangeRoot.standardizedFileURL.resolvingSymlinksInPath().path+"/"
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(root),FileManager.default.fileExists(atPath:resolved.path) else { return nil }
        return resolved
    }
    func writeInterchange(_ message: JSON) throws -> JSON {
        let manager = FileManager.default
        let draft = text(message["draftId"]),format = text(message["format"])
        guard ["srt","vtt","fcpxml","jianying"].contains(format) else { throw LocalError("不支持此分享格式。") }
        let folder = try draftFolder(draft).standardizedFileURL.resolvingSymlinksInPath()
        let manifest = try readJSON(root.appendingPathComponent("library.json"))
        guard let record = jsonItems(manifest["drafts"]).first(where:{ text($0["id"]) == draft }) else { throw LocalError("草稿已不存在。") }
        let assets = jsonItems(record["assets"])
        let items = jsonItems(message["files"])
        guard !items.isEmpty,items.count < Int(UInt16.max) else { throw LocalError("没有可分享的文件。") }
        if ["srt","vtt"].contains(format),items.count != 1 { throw LocalError("字幕分享需要一个字幕文件。") }
        let work = interchangeRoot.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try manager.createDirectory(at:work,withIntermediateDirectories:true)
        do {
            var paths = Set<String>()
            var entries: [ShareZipEntry] = []
            for item in items {
                let path = text(item["path"]),parts = path.components(separatedBy:"/")
                guard !path.isEmpty,!path.hasPrefix("/"),!path.contains("\\"),!path.contains("\0"),
                      parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),paths.insert(path).inserted else {
                    throw LocalError("工程文件路径无效或重复。")
                }
                let hasText = item["text"] is String,hasSource = item["sourceAssetId"] is String
                guard hasText != hasSource else { throw LocalError("工程文件内容无效。") }
                let source: URL
                if hasText {
                    let destination = work.appendingPathComponent("entries",isDirectory:true).appendingPathComponent(path)
                    try manager.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
                    try Data(text(item["text"]).utf8).write(to:destination,options:.atomic)
                    source = destination
                } else {
                    guard let asset = assets.first(where:{ text($0["id"]) == text(item["sourceAssetId"]) }) else { throw LocalError("素材不属于当前草稿。") }
                    source = try assetURL(draft:draft,filename:text(asset["file"])).standardizedFileURL.resolvingSymlinksInPath()
                    guard source.deletingLastPathComponent() == folder,
                          (try source.resourceValues(forKeys:[.isRegularFileKey])).isRegularFile == true else { throw LocalError("素材文件无法读取。") }
                }
                entries.append(ShareZipEntry(path:path,source:source))
            }
            let output: URL
            if ["srt","vtt"].contains(format) {
                guard entries[0].path.lowercased().hasSuffix("."+format),items[0]["text"] is String else { throw LocalError("字幕文件格式不匹配。") }
                output = work.appendingPathComponent(URL(fileURLWithPath:entries[0].path).lastPathComponent)
                try manager.copyItem(at:entries[0].source,to:output)
            } else {
                output = work.appendingPathComponent(format == "fcpxml" ? "NousCut-FCPXML.zip" : "NousCut-Jianying.zip")
                try ShareZip.write(entries,to:output)
            }
            return ["url":output.absoluteString,"filename":output.lastPathComponent]
        } catch {
            try? manager.removeItem(at:work)
            throw error
        }
    }
}
