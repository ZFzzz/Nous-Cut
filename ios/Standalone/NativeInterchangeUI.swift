import AVKit
import SwiftUI
import UIKit

struct NativeInterchangeUI: View {
    @ObservedObject var studio: NativeStudio
    let onComplete: () -> Void

    @State private var trackID = ""
    @State private var format = "srt"
    @State private var selectionOnly = false
    @State private var exporting = false
    @State private var pendingURL = ""
    @State private var warnings = ""
    @State private var showingWarnings = false

    private var subtitleTracks: [JSON] {
        studio.concatTracks.filter { track in
            studio.concatClips.contains { text($0["trackId"]) == text(track["id"]) && text($0["kind"]) == "text" }
        }
    }
    private func trackName(_ track: JSON) -> String {
        let id = text(track["id"])
        let number = (studio.concatTracks.firstIndex { text($0["id"]) == id } ?? 0) + 1
        let count = studio.concatClips.filter { text($0["trackId"]) == id && text($0["kind"]) == "text" }.count
        return "轨道 \(number) · \(count) 条文字"
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(L("取消"), action: onComplete).frame(minWidth: 44, minHeight: 44)
                Spacer()
                Text(L("导出字幕")).font(StudioTheme.font(12, .semibold))
                Spacer()
                Button(exporting ? "导出中" : "导出") { Task { await export() } }
                    .frame(minWidth: 44, minHeight: 44).disabled(exporting || trackID.isEmpty)
            }.font(StudioTheme.font(12)).padding(.horizontal, 16)
            VStack(alignment: .leading, spacing: 12) {
                if subtitleTracks.isEmpty {
                    Text(L("当前时间线没有文字轨道。"))
                } else {
                    Picker(L("字幕轨道"), selection: $trackID) {
                        ForEach(subtitleTracks.indices, id: \.self) { index in
                            Text(trackName(subtitleTracks[index])).tag(text(subtitleTracks[index]["id"]))
                        }
                    }.frame(minHeight: 44)
                    Picker(L("格式"), selection: $format) { Text("SRT").tag("srt"); Text("WebVTT").tag("vtt") }
                        .pickerStyle(.segmented).frame(minHeight: 44)
                    if studio.selectedClip != nil {
                        Toggle(L("仅导出选中片段时间范围"), isOn: $selectionOnly).frame(minHeight: 44)
                    }
                    Text(L("所选轨道的文字会作为字幕导出。")) .foregroundStyle(.secondary)
                }
            }.font(StudioTheme.font(11)).padding(.horizontal, 16).padding(.bottom, 12)
        }.background(StudioTheme.background)
            .onAppear { trackID = text(subtitleTracks.first?["id"]) }
            .alert(L("导出说明"), isPresented: $showingWarnings) {
                Button(L("取消"), role: .cancel) { pendingURL = "" }
                Button(L("继续分享")) { studio.share(pendingURL); pendingURL = ""; onComplete() }
            } message: { Text(warnings) }
    }
    private func export() async {
        exporting = true
        defer { exporting = false }
        var args: JSON = ["draftId": studio.draftID, "version": studio.version, "format": format, "trackId": trackID]
        if selectionOnly { args["targetId"] = studio.selectedID }
        guard let result = await studio.request("subtitle/export", args, progress: "正在导出字幕") else { return }
        pendingURL = text(result["url"])
        guard !pendingURL.isEmpty else { studio.error = "字幕文件无法读取，请重新导出。"; return }
        warnings = (result["warnings"] as? [String] ?? []).joined(separator: "\n")
        if warnings.isEmpty { studio.share(pendingURL); pendingURL = ""; onComplete() }
        else { showingWarnings = true }
    }
}

struct NativeSubtitleAttachment: View {
    @ObservedObject var studio: NativeStudio
    let attachment: JSON
    @State private var showingWarnings = false
    @State private var showingPreview = false
    @State private var previewPlayer: AVPlayer?

    var body: some View {
        let kind = text(attachment["kind"])
        let address = text(attachment["url"])
        let fallback = ["image":"查看图片","video":"预览视频","audio":"播放音频"][kind] ?? "分享字幕文件"
        let savedLabel = text(attachment["label"])
        let label = (["image","video","audio"].contains(kind) && savedLabel.hasPrefix("分享")
            ? String(savedLabel.dropFirst(2)).trimmingCharacters(in:.whitespacesAndNewlines)
            : savedLabel).nilIfEmpty ?? fallback
        VStack(alignment:.leading,spacing:4) {
            if kind == "image",let url=studio.file(address),let image=UIImage(contentsOfFile:url.path) {
                Button { showingPreview = true } label: {
                    VStack(alignment:.leading,spacing:4) {
                        Text(label).font(StudioTheme.font(12,.semibold))
                        Image(uiImage:image).resizable().scaledToFit().frame(maxWidth:220,maxHeight:180).clipShape(RoundedRectangle(cornerRadius:8))
                    }
                }.buttonStyle(.plain)
            } else if ["video","audio"].contains(kind) {
                Button(label) {
                    guard let url=studio.file(address) else { studio.error = "文件无法读取。"; return }
                    previewPlayer=AVPlayer(url:url); showingPreview=true
                }.font(StudioTheme.font(12,.semibold)).frame(minHeight:44)
            }
            Button(kind.isEmpty ? label : "分享") {
                if (attachment["warnings"] as? [String] ?? []).isEmpty { studio.share(address) }
                else { showingWarnings = true }
            }.font(StudioTheme.font(12,.semibold)).frame(minHeight:44)
        }
        .sheet(isPresented:$showingPreview,onDismiss:{ previewPlayer?.pause(); previewPlayer=nil }) {
            NavigationStack {
                Group {
                    if kind == "image",let url=studio.file(address),let image=UIImage(contentsOfFile:url.path) {
                        Image(uiImage:image).resizable().scaledToFit()
                    } else if let previewPlayer {
                        VideoPlayer(player:previewPlayer).onAppear { previewPlayer.play() }
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity).background(.black)
                    .navigationTitle(label).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement:.navigationBarTrailing) { Button(L("完成")) { showingPreview=false } } }
            }.preferredColorScheme(.dark)
        }
            .alert(L("导出说明"), isPresented: $showingWarnings) {
                Button(L("取消"), role: .cancel) {}
                Button(L("继续分享")) { studio.share(text(attachment["url"])) }
            } message: { Text((attachment["warnings"] as? [String] ?? []).joined(separator: "\n")) }
    }
}
