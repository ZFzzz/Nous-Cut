import SwiftUI
import UIKit

struct NativeEnhancePanel: View {
    @ObservedObject var studio: NativeStudio
    let onComplete: () -> Void

    @State private var busy = false
    @State private var committing = false
    @State private var message = ""
    @State private var before = ""
    @State private var after = ""
    @State private var output = ""
    @State private var targetID = ""
    @State private var sourceID = ""
    @State private var sourceFrom = 0.0
    @State private var sourceTo = 0.0
    @State private var generation = UUID()

    private var clip: JSON { studio.selectedClip ?? [:] }
    private var media: JSON? { studio.concatMedia.first { text($0["id"]) == text(clip["mediaId"]) } }
    private var still: Bool { text(clip["kind"]) == "image" }
    private var existingEnhanced: JSON? { clip["enhanced"] as? JSON }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(L("取消"), action: onComplete).frame(minWidth: 44, minHeight: 44).disabled(committing)
                Spacer()
                Text(L("画质提升")).font(StudioTheme.font(12, .semibold))
                Spacer()
                Button(L("应用")) { Task { await apply() } }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(busy || output.isEmpty || studio.processing)
            }.font(StudioTheme.font(12)).padding(.horizontal, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if busy { HStack { ProgressView(); Text(L("正在处理，首次使用需要下载模型。")) } }
                    else {
                        Text(still ? "处理当前照片。" : "处理当前片段使用的源视频范围，耗时取决于时长和分辨率。")
                        HStack {
                            Button(L("预览效果")) { Task { await preview() } }
                            Button(L("生成增强")) { Task { await enhance() } }
                        }.frame(minHeight: 44)
                        if !before.isEmpty, !after.isEmpty {
                            HStack(alignment: .top) { previewImage("原画局部", before); previewImage("增强局部", after) }
                        }
                        if !output.isEmpty { Text(L("增强已生成，点击应用到当前片段。")) }
                        if let enhanced = existingEnhanced {
                            Button((enhanced["on"] as? Bool ?? false) ? "切换至原画" : "切换至增强画面") {
                                Task { await toggleEnhanced(!(enhanced["on"] as? Bool ?? false)) }
                            }.frame(minHeight: 44)
                        }
                    }
                    if !message.isEmpty { Text(message).foregroundStyle(.orange) }
                }.font(StudioTheme.font(11)).padding(.horizontal, 16).padding(.bottom, 12)
            }.frame(height: 150)
        }.background(StudioTheme.background)
        .onDisappear { generation = UUID() }
        .onChange(of: studio.selectedID) { _ in
            if !committing { before = ""; after = ""; output = "" }
        }
    }

    @ViewBuilder private func previewImage(_ title: String, _ path: String) -> some View {
        VStack(alignment: .leading) {
            Text(title)
            if let image = UIImage(contentsOfFile: path) {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 100)
            }
        }
    }

    private func source() -> (String, Double, Double)? {
        guard let media, ["image", "video"].contains(text(clip["kind"])), !text(media["path"]).isEmpty else {
            message = "请选择照片或视频片段。"; return nil
        }
        if still { return (text(media["path"]), 0, 0) }
        guard let start = (clip["sourceIn"] as? NSNumber)?.doubleValue,
              let end = (clip["sourceEnd"] as? NSNumber)?.doubleValue,
              start.isFinite, end.isFinite, start >= 0, end >= 0, abs(end-start) > 0.000001,
              text((clip["timeMap"] as? JSON)?["kind"]) != "unknown" else {
            message = "无法确定片段的源视频范围。"; return nil
        }
        return (text(media["path"]), min(start,end), max(start,end))
    }

    private func preview() async {
        guard let (file, start, end) = source() else { return }
        let selectedID = studio.selectedID, mediaID = text(clip["mediaId"])
        let token = UUID(); generation = token; busy = true; message = ""
        defer { if generation == token { busy = false } }
        let reply = await studio.concatRequest("concat_video_enhancePreview", ["file": file, "time": still ? 0 : (start+end)/2, "scale": 2])
        guard generation == token else { return }
        guard studio.selectedID == selectedID, text(clip["mediaId"]) == mediaID,
              let (_, currentStart, currentEnd) = source(), abs(currentStart-start) < 0.000001, abs(currentEnd-end) < 0.000001 else {
            message = "片段已变化，请重新预览。"; return
        }
        guard let result = reply?["result"] as? JSON else { message = studio.error.nilIfEmpty ?? "预览失败。"; return }
        before = text(result["before"]); after = text(result["after"])
        if before.isEmpty || after.isEmpty { message = "未能读取预览结果。" }
    }

    private func enhance() async {
        guard let (file, start, end) = source() else { return }
        let selectedID = studio.selectedID, mediaID = text(clip["mediaId"])
        var args: JSON = ["file": file, "still": still, "scale": 2, "strength": 0.75]
        if !still { args["start"] = start; args["duration"] = end-start }
        let token = UUID(); generation = token; busy = true; message = ""; output = ""
        defer { if generation == token { busy = false } }
        let reply = await studio.concatRequest("concat_video_enhance", args)
        guard generation == token else { return }
        guard let result = reply?["result"] as? JSON, !text(result["file"]).isEmpty else { message = studio.error.nilIfEmpty ?? "画质提升失败。"; return }
        guard studio.selectedID == selectedID, text(clip["mediaId"]) == mediaID,
              let (_, currentStart, currentEnd) = source(), abs(currentStart-start) < 0.000001, abs(currentEnd-end) < 0.000001 else {
            message = "片段已变化，请重新生成。"; return
        }
        output = text(result["file"]); targetID = selectedID; sourceID = mediaID; sourceFrom = start; sourceTo = end
    }

    private func apply() async {
        guard studio.selectedID == targetID, text(clip["mediaId"]) == sourceID,
              let (_, start, end) = source(), abs(start-sourceFrom) < 0.000001, abs(end-sourceTo) < 0.000001 else {
            message = "片段已变化，请重新生成。"; return
        }
        let token = UUID(); generation = token; busy = true
        defer { if generation == token { busy = false }; committing = false }
        let reply = await studio.concatRequest("concat_media_probe", ["path": output])
        guard generation == token else { return }
        guard let info = reply?["result"] as? JSON else {
            message = studio.error.nilIfEmpty ?? "无法读取增强文件。"; return
        }
        guard studio.selectedID == targetID, text(clip["mediaId"]) == sourceID,
              let (_, currentStart, currentEnd) = source(), abs(currentStart-sourceFrom) < 0.000001, abs(currentEnd-sourceTo) < 0.000001 else {
            message = "片段已变化，请重新生成。"; return
        }
        let video = info["video"] as? JSON ?? [:], audio = info["audio"] as? JSON
        var item: JSON = ["path": output, "name": URL(fileURLWithPath: output).lastPathComponent,
                          "kind": text(info["kind"]), "hasAudio": audio != nil, "audioTracks": info["audioTracks"] ?? []]
        for (key, value) in [("duration", info["duration"]), ("width", video["width"]), ("height", video["height"]),
                             ("frameRate", video["frameRate"]), ("frameRateFraction", video["frameRateFraction"]),
                             ("videoCodec", video["codec"]), ("audioCodec", audio?["codec"])] {
            if let value, !(value is NSNull) { item[key] = value }
        }
        committing = true
        if await studio.concatManual("concat_edit_replaceClipMedia", ["clipId": targetID, "item": item, "enhanced": true, "offset": sourceFrom]) { onComplete() }
        else { message = studio.error.nilIfEmpty ?? "应用增强失败。" }
    }

    private func toggleEnhanced(_ on: Bool) async {
        busy = true; committing = true; defer { busy = false; committing = false }
        if await studio.concatManual("concat_edit_setClipEnhanced", ["clipId": studio.selectedID, "on": on]) { onComplete() }
        else { message = studio.error.nilIfEmpty ?? "切换失败。" }
    }
}
