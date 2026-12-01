import Photos
import SwiftUI
import UIKit

struct NativeExport: View {
    @ObservedObject var studio: NativeStudio
    @State private var format = "video"
    @State private var quality = "hd"
    @State private var resolution = 1080
    @State private var fps = 30
    @State private var bitrate = "recommended"
    @State private var hdr = false
    @State private var exporting = false
    @State private var output: JSON = [:]

    private var settings: JSON {
        ["type":format,"gifQuality":quality,"resolution":resolution,"fps":fps,"bitrate":bitrate,"hdr":hdr && hdrAvailable && format != "gif","enhance":false]
    }
    private var hdrAvailable: Bool {
        let project = studio.state["project"] as? JSON ?? [:]
        let document = (project["concat"] as? JSON)?["document"] as? JSON ?? [:]
        let showing = text((document["view"] as? JSON)?["showing"])
        let frame = ((document["sequences"] as? JSON)?[showing] as? JSON)?["frame"] as? JSON ?? [:]
        return studio.usesConcat && ["hlg","pq"].contains(text(frame["color"]))
    }
    private var resolutionIndex: Binding<Int> { Binding(get:{ [480,720,1080,1440,2160].firstIndex(of:resolution) ?? 2 },set:{ resolution = [480,720,1080,1440,2160][$0] }) }
    private var fpsIndex: Binding<Int> { Binding(get:{ [24,25,30,50,60,120].firstIndex(of:fps) ?? 2 },set:{ fps = [24,25,30,50,60,120][$0] }) }
    private var bitrateIndex: Binding<Int> { Binding(get:{ ["lower","recommended","higher"].firstIndex(of:bitrate) ?? 1 },set:{ bitrate = ["lower","recommended","higher"][$0] }) }
    var body: some View {
        VStack(alignment:.leading,spacing:20) {
            Picker(L("格式"),selection:Binding(get:{ format },set:{ format = $0; output = [:] })) {
                Text(L("视频")).tag("video"); Text("GIF").tag("gif"); Text(L("实况")).tag("live")
            }.pickerStyle(.segmented).disabled(exporting)
            if exporting {
                HStack { ProgressView(); Text(L("正在导出")) }
            } else if !text(output["url"]).isEmpty {
                Text(L("导出完成")).font(StudioTheme.font(22,.semibold))
                if text(output["type"]) == "gif" {
                    Text(L("%d × %d · %d 帧", Int(number(output["width"])), Int(number(output["height"])), Int(number(output["fps"]))))
                        .font(StudioTheme.font(12)).foregroundStyle(.secondary)
                } else {
                    Text(L("%dp · %d 帧 · %@", resolution, fps, timecode(studio.total))).font(StudioTheme.font(12)).foregroundStyle(.secondary)
                }
                StudioButton(title:"保存到相册",primary:true) { Task { await studio.saveExport(output) } }
                StudioButton(title:"分享") { Task { await studio.shareExport(output) } }
                StudioButton(title:"重新设置并导出") { output = [:] }
            } else {
                if format == "gif" {
                    Picker(L("画质"),selection:$quality) { Text(L("标清")).tag("sd"); Text(L("高清")).tag("hd"); Text(L("超清")).tag("uhd") }.pickerStyle(.segmented)
                } else {
                    ExportScale(title:"分辨率",labels:["480p","720p","1080p","2K","4K"],selection:resolutionIndex)
                    ExportScale(title:"帧率",labels:["24","25","30","50","60","120"],selection:fpsIndex)
                    ExportScale(title:"画质",labels:["较低","推荐","较高"],selection:bitrateIndex)
                    VStack(alignment:.leading,spacing:5) {
                        Toggle("HDR",isOn:$hdr).disabled(!hdrAvailable)
                        if !hdrAvailable { Text(L("当前时间线为 SDR")).font(StudioTheme.font(11)).foregroundStyle(.secondary) }
                    }.padding(14).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:12))
                }
                StudioButton(title:"导出",primary:true) {
                    exporting = true
                    Task {
                        let result = await studio.request("export",["settings":settings],progress:"正在导出")
                        if let result, !text(result["url"]).isEmpty { output = result }
                        exporting = false
                        await studio.refresh()
                    }
                }
            }
        }.onAppear {
            let saved = studio.state["exportSettings"] as? JSON ?? [:]
            format = text(saved["type"]).nilIfEmpty ?? "video"
            quality = text(saved["gifQuality"]).nilIfEmpty ?? "hd"
            resolution = Int(number(saved["resolution"],1080)); fps = Int(number(saved["fps"],30))
            bitrate = text(saved["bitrate"]).nilIfEmpty ?? "recommended"
            hdr = saved["hdr"] as? Bool ?? false
            if let exported = studio.state["exported"] as? JSON,Int(number(exported["version"],-1)) == studio.version { output = exported }
        }
    }
}

private struct ExportScale: View {
    let title: String
    let labels: [String]
    @Binding var selection: Int
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Text(L(title)).font(StudioTheme.font(12,.semibold))
            Slider(value:Binding(get:{ Double(selection) },set:{ selection = Int($0.rounded()) }),in:0...Double(labels.count-1),step:1)
                .tint(StudioTheme.silver).accessibilityLabel(L(title))
            HStack(spacing:0) {
                ForEach(labels.indices,id:\.self) { index in
                    Button(L(labels[index])) { selection = index }
                        .font(StudioTheme.font(11,selection == index ? .semibold : .regular))
                        .foregroundStyle(selection == index ? Color.white : Color.secondary)
                        .frame(maxWidth:.infinity)
                }
            }
        }.padding(14).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:12))
    }
}

extension NativeStudio {
    func saveExport(_ result: JSON) async {
        guard let url = file(text(result["url"])) else { error = "成品无法读取，请重新导出。"; return }
        let permission = await PHPhotoLibrary.requestAuthorization(for:.addOnly)
        guard permission == .authorized || permission == .limited else { error = "请在系统设置中允许保存到相册。"; return }
        let type = text(result["type"])
        let still = file(text(result["stillUrl"]))
        if type == "live" && still == nil { error = "实况封面无法读取，请重新导出。"; return }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                if type == "live", let still {
                    request.addResource(with:.photo,fileURL:still,options:nil)
                    request.addResource(with:.pairedVideo,fileURL:url,options:nil)
                } else {
                    request.addResource(with:type == "gif" ? .photo : .video,fileURL:url,options:nil)
                }
            }
            toast = "已保存到相册"
        } catch { self.error = error.localizedDescription }
    }

    func shareExport(_ result: JSON) async {
        guard let url = file(text(result["url"])) else { error = "成品无法读取，请重新导出。"; return }
        if text(result["type"]) == "live" {
            guard let still = file(text(result["stillUrl"])) else { error = "实况封面无法读取，请重新导出。"; return }
            do {
                let live = try await NativeMediaExport.recognizeLive(still:still,movie:url)
                let panel = UIActivityViewController(activityItems:[live],applicationActivities:nil)
                guard let controller else { throw LocalError("分享界面不可用。") }
                panel.popoverPresentationController?.sourceView = controller.view
                controller.present(panel,animated:true)
            } catch { self.error = error.localizedDescription }
        } else { share(text(result["url"])) }
    }
}
