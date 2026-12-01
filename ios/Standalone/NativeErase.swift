import AVFoundation
import ImageIO
import SwiftUI
import UIKit

struct NativeErasePanel: View {
    @ObservedObject var studio: NativeStudio
    var embedded = false
    var onComplete: (() -> Void)? = nil
    @State private var original: CGImage?
    @State private var marked: CGImage?
    @State private var strokes: [JSON] = []
    @State private var brushSize = 8.0
    @State private var applying = false
    @State private var message = ""
    private var shot: JSON { studio.selected ?? [:] }
    private var asset: JSON { studio.asset(for:shot) ?? [:] }
    private var video: Bool { text(asset["kind"]) == "video" }
    var body: some View {
        VStack(alignment:.leading,spacing:17) {
            ZStack {
                if let original {
                    CutoutCanvas(image:marked ?? original,brush:true,size:brushSize,mode:"remove") { points in
                        guard !applying else { return }
                        let normalized = points.map { [number($0["x"])/100,number($0["y"])/100] }
                        strokes.append(["points":normalized,"radius":brushSize/200])
                        updateMask()
                    }
                } else { Color.black; ProgressView() }
            }.frame(height:embedded ? 170 : 300).clipShape(RoundedRectangle(cornerRadius:10)).allowsHitTesting(!applying).accessibilityLabel(L("涂抹要消除的区域，双指可放大查看"))
            Text(L("涂抹需要消除的物体，红色区域将由周围画面补全。")).font(StudioTheme.font(12))
            if video { Text(L("当前使用固定位置选区，作用于整段视频。运动主体需要分段调整选区。")).font(StudioTheme.font(11)).foregroundStyle(.secondary) }
            HStack { Text(L("画笔大小")); Spacer(); Text(String(format:"%.0f%%",brushSize)).foregroundStyle(.secondary) }.font(StudioTheme.font(12))
            Slider(value:$brushSize,in:1...30).accessibilityLabel(L("画笔大小")).disabled(applying)
            HStack {
                Button(L("撤销一笔")) { if !strokes.isEmpty { strokes.removeLast(); updateMask() } }.disabled(strokes.isEmpty || applying)
                Spacer()
                Button(L("清空选区")) { strokes = []; updateMask() }.disabled(strokes.isEmpty || applying)
            }.font(StudioTheme.font(11))
            if !message.isEmpty { Text(message).font(StudioTheme.font(12)).foregroundStyle(.secondary) }
            if applying { HStack(spacing:8) { ProgressView(); Text(L("正在消除并更新预览")).font(StudioTheme.font(12)) } }
            StudioButton(title:applying ? "正在处理" : "消除选中区域",primary:true) { Task { await apply() } }.disabled(strokes.isEmpty || applying || studio.processing)
        }.task { await load() }
    }
    private func load() async {
        guard !asset.isEmpty else { message = "请先选择照片或视频素材。"; return }
        do {
            let url = try studio.library.assetURL(draft:studio.draftID,filename:text(asset["file"]))
            let seconds = number(shot["offset"])/1000
            let isVideo = video
            original = try await Task.detached(priority:.userInitiated) {
                if isVideo {
                    let generator = AVAssetImageGenerator(asset:AVURLAsset(url:url))
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width:1600,height:1600)
                    return try await generator.image(at:CMTime(seconds:seconds,preferredTimescale:600)).image
                }
                guard let source = CGImageSourceCreateWithURL(url as CFURL,nil),let image = CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:1600] as CFDictionary) else { throw LocalError("无法读取素材画面。") }
                return image
            }.value
        } catch { message = error.localizedDescription }
    }
    private func updateMask() {
        guard let original else { return }
        let size = CGSize(width:original.width,height:original.height)
        marked = UIGraphicsImageRenderer(size:size).image { renderer in
            UIImage(cgImage:original).draw(in:CGRect(origin:.zero,size:size))
            let context = renderer.cgContext
            context.setStrokeColor(UIColor.systemRed.withAlphaComponent(0.5).cgColor)
            context.setFillColor(UIColor.systemRed.withAlphaComponent(0.5).cgColor)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for stroke in strokes {
                let points = stroke["points"] as? [[Double]] ?? []
                guard let first = points.first,first.count == 2 else { continue }
                let radius = number(stroke["radius"])*min(size.width,size.height)
                let origin = CGPoint(x:first[0]*size.width,y:first[1]*size.height)
                if points.count == 1 { context.fillEllipse(in:CGRect(x:origin.x-radius,y:origin.y-radius,width:radius*2,height:radius*2)); continue }
                context.setLineWidth(radius*2)
                context.beginPath()
                context.move(to:origin)
                for point in points.dropFirst() where point.count == 2 { context.addLine(to:CGPoint(x:point[0]*size.width,y:point[1]*size.height)) }
                context.strokePath()
            }
        }.cgImage
    }
    private func apply() async {
        applying = true
        defer { applying = false }
        var args: JSON = ["clipId":studio.selectedID,"file":"$asset:"+text(asset["id"]),"strokes":strokes,"still":!video]
        if video {
            args["start"] = number(shot["offset"])/1000
            args["duration"] = number(shot["duration"])/1000*number(shot["speed"],1)
        }
        if await studio.concatManual("concat_media_erase",args) {
            if let onComplete { onComplete() } else { studio.sheet = nil }
        }
    }
}
