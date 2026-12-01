import AVFoundation
import CoreImage
import ImageIO
import SwiftUI
import UIKit

struct NativeCutoutPanel: View {
    @ObservedObject var studio: NativeStudio
    var embedded = false
    var onComplete: (() -> Void)? = nil
    @State private var category = "智能"
    @State private var subject = "person"
    @State private var base = "empty"
    @State private var brushMode = "keep"
    @State private var brushSize = 7.0
    @State private var hardness = 0.8
    @State private var feather = 0.0
    @State private var keyColor = "#00ff00"
    @State private var tolerance = 0.3
    @State private var softness = 0.08
    @State private var spill = 0.5
    @State private var point: JSON?
    @State private var strokes: [JSON] = []
    @State private var original: CGImage?
    @State private var result: CGImage?
    @State private var rendering = false
    @State private var applying = false
    @State private var message = ""
    @State private var revision = 0
    private var settings: JSON {
        var value: JSON = ["mode":category == "色度" ? "chroma" : category == "自定义" ? "custom" : subject,"feather":feather]
        if category == "自定义" { value["base"] = base }
        if let point,!studio.usesConcat { value["point"] = point }
        if category == "色度" { value.merge(["key_color":keyColor,"tolerance":tolerance,"softness":softness,"spill":spill]) { _,new in new } }
        else { value["strokes"] = strokes }
        return value
    }
    private var signature: String {
        String(revision)+String(decoding:(try? JSONSerialization.data(withJSONObject:settings,options:.sortedKeys)) ?? Data(),as:UTF8.self)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:17) {
            Picker(L("抠像方式"),selection:$category) {
                Text(L("智能抠像")).tag("智能"); Text(L("自定义抠像")).tag("自定义"); Text(L("色度抠像")).tag("色度")
            }.pickerStyle(.segmented)
            ZStack {
                if let original {
                    CutoutCanvas(image:result ?? original,brush:category == "自定义",size:brushSize,mode:brushMode) { points in
                        if category == "自定义" {
                            guard strokes.count < 64,strokes.reduce(0,{ $0+jsonItems($1["points"]).count })+points.count <= 8192 else {
                                message = "画笔选区较多，请撤销部分笔画后继续。"; return
                            }
                            strokes.append(["mode":brushMode,"size":brushSize,"hardness":hardness,"points":points])
                        } else if let first = points.first {
                            if category == "色度" { sample(first,from:original) }
                            else if subject == "subject" && !studio.usesConcat { point = first }
                        }
                    }
                } else { Color.black; ProgressView() }
                if rendering { ProgressView().padding(10).background(.black.opacity(0.7),in:Circle()).allowsHitTesting(false) }
            }.frame(height:embedded ? 170 : 280).clipShape(RoundedRectangle(cornerRadius:10))
                .accessibilityLabel(category == "自定义" ? "抠像预览，单指涂抹，双指移动和缩放" : category == "色度" || !studio.usesConcat ? "抠像预览，单指点选，双指移动和缩放" : "抠像预览，双指移动和缩放")
            Text(category == "自定义" ? "单指涂抹，双指移动和缩放。棋盘格表示透明背景。" : category == "色度" ? "点选画面中的背景色，再调整容差与边缘。" : studio.usesConcat ? "自动识别前景，需精确选区时使用自定义画笔。" : subject == "subject" ? "点选要保留的主体。多主体画面需要明确选择。" : "识别画面中的人物，预览发丝与边缘。")
                .font(StudioTheme.font(11)).foregroundStyle(.secondary)
            if category == "智能" {
                Picker(L("识别对象"),selection:$subject) {
                    Text(L("人物")).tag("person")
                    if #available(iOS 17.0,*) { Text(L("物体 / 宠物")).tag("subject") }
                }.pickerStyle(.segmented)
            } else if category == "自定义" {
                Picker(L("选区底图"),selection:$base) {
                    Text(L("空白选区")).tag("empty"); Text(L("完整画面")).tag("full"); Text(L("智能人物")).tag("person")
                    if #available(iOS 17.0,*) { Text(L("智能主体")).tag("subject") }
                }.font(StudioTheme.font(12))
                Picker(L("画笔"),selection:$brushMode) { Text(L("保留")).tag("keep"); Text(L("擦除")).tag("remove") }.pickerStyle(.segmented)
                control("画笔大小",value:$brushSize,range:1...30)
                if !studio.usesConcat { control("画笔硬度",value:$hardness,range:0...1) }
                HStack {
                    Button(L("撤销一笔")) { if !strokes.isEmpty { strokes.removeLast() } }.disabled(strokes.isEmpty)
                    Spacer()
                    Button(L("清空笔画")) { strokes = [] }.disabled(strokes.isEmpty)
                }.font(StudioTheme.font(11))
                if text(studio.asset(for:studio.selected ?? [:])?["kind"]) == "video" {
                    Text(L("画笔修正作用于整段视频的固定位置，运动主体可先用智能人物作为底图。")).font(StudioTheme.font(11)).foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing:12) {
                    Text(L("背景色")).font(StudioTheme.font(12))
                    Text(keyColor.uppercased()).font(StudioTheme.font(11)).monospaced()
                    Spacer()
                    Button(L("绿幕")) { keyColor = "#00ff00" }
                    Button(L("蓝幕")) { keyColor = "#0000ff" }
                }.font(StudioTheme.font(11))
                control("容差",value:$tolerance,range:0...0.7)
                control("边缘柔和度",value:$softness,range:0.001...0.5)
                control("去溢色",value:$spill,range:0...1)
            }
            if category != "色度" { control("边缘羽化",value:$feather,range:0...8) }
            if !message.isEmpty { Text(message).font(StudioTheme.font(12)).foregroundStyle(.orange) }
            StudioButton(title:applying ? "正在应用" : "应用抠像",primary:true) {
                Task {
                    applying = true
                    defer { applying = false }
                    if await studio.manual("set_cutout",settings.merging(["shot_id":studio.selectedID]) { _,new in new }) { finish() }
                }
            }.disabled(result == nil || rendering || applying || !message.isEmpty)
            StudioButton(title:"关闭这段素材的抠像") {
                Task { if await studio.manual("set_cutout",["shot_id":studio.selectedID,"mode":"none"]) { finish() } }
            }.disabled(applying)
        }.task { await load() }
            .task(id:signature) { await refreshPreview() }
            .onChange(of:category) { _ in result = nil; message = "" }
            .onChange(of:subject) { _ in point = nil }
            .onDisappear {
                if studio.usesConcat { Task { _ = try? await studio.engine.call("concat/cutout-cancel",["draftId":studio.draftID]) } }
            }
    }
    private func finish() {
        if let onComplete { onComplete() } else { studio.sheet = nil }
    }
    private func control(_ title: String,value: Binding<Double>,range: ClosedRange<Double>) -> some View {
        VStack(spacing:6) {
            HStack { Text(title); Spacer(); Text(String(format:"%.2f",value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary) }.font(StudioTheme.font(11))
            Slider(value:value,in:range).accessibilityLabel(title)
        }
    }
    private func load() async {
        guard let shot = studio.selected,let asset = studio.asset(for:shot) else { message = "请先选择一段素材。"; return }
        let current = shot["cutout"] as? JSON ?? ["mode":shot["personCutout"] as? Bool == true ? "person" : "none"]
        let mode = text(current["mode"])
        category = mode == "chroma" ? "色度" : mode == "custom" ? "自定义" : "智能"
        subject = mode == "subject" ? "subject" : "person"
        base = text(current["base"]).nilIfEmpty ?? "empty"
        keyColor = text(current["key_color"]).nilIfEmpty ?? "#00ff00"
        tolerance = number(current["tolerance"],studio.usesConcat ? 0.3 : 0.16); softness = number(current["softness"],0.08); spill = number(current["spill"],0.5)
        feather = number(current["feather"],0); strokes = jsonItems(current["strokes"]); point = current["point"] as? JSON
        do {
            let url = try studio.library.assetURL(draft:studio.draftID,filename:text(asset["file"]))
            let video = text(asset["kind"]) == "video"
            // The preview uses the first source frame, matching the segmenter's initial subject selection.
            let seconds = number(shot["freezeAt"],number(shot["offset"])/1000)
            original = try await Task.detached(priority:.userInitiated) {
                if video {
                    let generator = AVAssetImageGenerator(asset:AVURLAsset(url:url))
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width:1600,height:1600)
                    generator.requestedTimeToleranceBefore = .zero
                    generator.requestedTimeToleranceAfter = .zero
                    return try await generator.image(at:CMTime(seconds:seconds,preferredTimescale:600)).image
                }
                guard let source = CGImageSourceCreateWithURL(url as CFURL,nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,
                        kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:1600] as CFDictionary) else {
                    throw LocalError("无法读取抠像预览画面。")
                }
                return image
            }.value
            revision += 1
        } catch { message = error.localizedDescription }
    }
    private func refreshPreview() async {
        guard let original else { return }
        rendering = true
        do {
            try await Task.sleep(nanoseconds:180_000_000)
            let options = settings
            let bitmap: CGImage
            if studio.usesConcat {
                let reply = try await studio.engine.call("concat/cutout-preview",["draftId":studio.draftID,"version":studio.version,"shotId":studio.selectedID,"settings":options])
                guard let data = Data(base64Encoded:text(reply["png"])),let image = UIImage(data:data)?.cgImage else { throw LocalError("无法读取抠像预览。") }
                bitmap = image
            } else {
                bitmap = try await Task.detached(priority:.userInitiated) {
                    let image = try CutoutEngine(settings:options,still:true).apply(CIImage(cgImage:original))
                    guard let output = CIContext().createCGImage(image,from:image.extent) else { throw LocalError("无法生成抠像预览。") }
                    return output
                }.value
            }
            try Task.checkCancellation()
            result = bitmap; message = ""; rendering = false
        } catch is CancellationError { }
        catch { if !Task.isCancelled { result = nil; message = error.localizedDescription; rendering = false } }
    }
    private func sample(_ point: JSON,from image: CGImage) {
        let x = min(image.width-1,max(0,Int(number(point["x"])/100*Double(image.width))))
        let y = min(image.height-1,max(0,Int((1-number(point["y"])/100)*Double(image.height))))
        var pixel = [UInt8](repeating:0,count:4)
        CIContext().render(CIImage(cgImage:image),toBitmap:&pixel,rowBytes:4,bounds:CGRect(x:x,y:y,width:1,height:1),format:.RGBA8,colorSpace:CGColorSpaceCreateDeviceRGB())
        keyColor = String(format:"#%02x%02x%02x",pixel[0],pixel[1],pixel[2])
    }
}

struct CutoutCanvas: UIViewRepresentable {
    let image: CGImage
    let brush: Bool
    let size: Double
    let mode: String
    let changed: ([JSON]) -> Void
    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface,context: Context) {
        view.imageView.image = UIImage(cgImage:image)
        view.brush = brush; view.brushSize = size; view.mode = mode; view.changed = changed
        view.panGestureRecognizer.minimumNumberOfTouches = 2
        view.setNeedsLayout()
    }
    final class Surface: UIScrollView, UIScrollViewDelegate {
        let imageView = UIImageView()
        var brush = false
        var brushSize = 7.0
        var mode = "keep"
        var changed: (([JSON]) -> Void)?
        private var points: [JSON] = []
        private var fittedSize = CGSize.zero
        private let line = CAShapeLayer()
        private let path = UIBezierPath()
        private lazy var drawing = UIPanGestureRecognizer(target:self,action:#selector(drawn(_:)))
        override init(frame: CGRect) {
            super.init(frame:frame)
            delegate = self; minimumZoomScale = 1; maximumZoomScale = 6
            showsHorizontalScrollIndicator = false; showsVerticalScrollIndicator = false
            bounces = false; backgroundColor = UIColor(white:0.12,alpha:1)
            addSubview(imageView); imageView.layer.addSublayer(line)
            line.fillColor = nil; line.lineCap = .round; line.lineJoin = .round
            addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(tapped(_:))))
            drawing.maximumNumberOfTouches = 1
            addGestureRecognizer(drawing)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            var parent = superview
            while let view = parent {
                if let scroll = view as? UIScrollView { scroll.panGestureRecognizer.require(toFail:drawing); break }
                parent = view.superview
            }
        }
        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === drawing { return brush }
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let image = imageView.image, bounds.width > 0, bounds.height > 0 else { return }
            let scale = min(bounds.width/image.size.width,bounds.height/image.size.height)
            let size = CGSize(width:image.size.width*scale,height:image.size.height*scale)
            if fittedSize != size {
                zoomScale = 1; fittedSize = size
                imageView.frame = CGRect(origin:.zero,size:size); contentSize = size
                let tile = UIGraphicsImageRenderer(size:CGSize(width:16,height:16)).image { context in
                    UIColor(white:0.17,alpha:1).setFill(); context.fill(CGRect(x:0,y:0,width:16,height:16))
                    UIColor(white:0.23,alpha:1).setFill(); context.fill(CGRect(x:0,y:0,width:8,height:8)); context.fill(CGRect(x:8,y:8,width:8,height:8))
                }
                imageView.backgroundColor = UIColor(patternImage:tile)
            }
            imageView.center = CGPoint(x:max(contentSize.width,bounds.width)/2,y:max(contentSize.height,bounds.height)/2)
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
        private func normalized(_ location: CGPoint) -> JSON? {
            guard imageView.bounds.contains(location) else { return nil }
            return ["x":Double(location.x/imageView.bounds.width*100),"y":Double(location.y/imageView.bounds.height*100)]
        }
        @objc private func tapped(_ gesture: UITapGestureRecognizer) {
            guard let point = normalized(gesture.location(in:imageView)) else { return }
            changed?([point])
        }
        @objc private func drawn(_ gesture: UIPanGestureRecognizer) {
            guard brush else { return }
            let location = gesture.location(in:imageView)
            if gesture.state == .began {
                points = []; path.removeAllPoints(); path.move(to:location)
                line.strokeColor = (mode == "remove" ? UIColor.systemRed : UIColor.white).withAlphaComponent(0.7).cgColor
                line.lineWidth = brushSize/100*min(imageView.bounds.width,imageView.bounds.height)
            }
            if let point = normalized(location),points.count < 512 {
                let previous = points.last
                if previous == nil || hypot(number(point["x"])-number(previous?["x"]),number(point["y"])-number(previous?["y"])) > 0.15 {
                    points.append(point); path.addLine(to:location); line.path = path.cgPath
                }
            }
            if gesture.state == .ended {
                if !points.isEmpty { changed?(points) }
                line.path = nil; points = []
            } else if gesture.state == .cancelled || gesture.state == .failed { line.path = nil; points = [] }
        }
    }
}
