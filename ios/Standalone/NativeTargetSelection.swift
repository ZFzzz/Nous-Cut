import AVFoundation
import CoreImage
import ImageIO
import SwiftUI
import UIKit
import Vision
import UniformTypeIdentifiers

// The mask is a grayscale image in source-frame coordinates. White is selected.
struct NativeTargetSelection: View {
    let url: URL
    let video: Bool
    let seconds: Double
    let purpose: String
    let selectRegion: (CGImage, [[Double]]) async throws -> CGImage
    let complete: (Data, [JSON]) -> Void
    @State private var original: CGImage?
    @State private var baseMask: CGImage?
    @State private var display: CGImage?
    @State private var strokes: [JSON] = []
    @State private var selectionPoints: [[Double]] = []
    @State private var selectionBackend: String?
    @State private var tool = "select"
    @State private var brushSize = 8.0
    @State private var message = ""
    @State private var busy = false
    @State private var generation = 0
    @State private var exifOrientation = 1
    @State private var decoderOrientation = 1

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            if let original {
                CutoutCanvas(image:display ?? original,brush:tool != "select",size:brushSize,mode:tool == "remove" ? "remove" : "keep") { points in
                    if tool == "select" {
                        guard let first = points.first else { return }
                        select(first,from:original)
                    } else {
                        guard strokes.count < 64,strokes.reduce(0,{ $0 + jsonItems($1["points"]).count }) + points.count <= 8192 else {
                            message = "画笔选区较多，请撤销部分笔画后继续。"; return
                        }
                        strokes.append(["mode":tool,"size":brushSize,"hardness":1.0,"points":points]); message = ""
                        updatePreview()
                    }
                }.frame(height:300).clipShape(RoundedRectangle(cornerRadius:10)).allowsHitTesting(!busy)
                    .accessibilityLabel(L("目标选区预览，单指选择或涂抹，双指缩放"))
            } else { ProgressView().frame(maxWidth:.infinity,minHeight:200) }
            Picker(L("选择方式"),selection:$tool) {
                if purpose != "refine" { Text(L("点选主体")).tag("select") }
                Text(L("补画")).tag("keep")
                Text(L("擦除")).tag("remove")
            }.pickerStyle(.segmented).disabled(busy)
            Text(selectionHint)
                .font(StudioTheme.font(11)).foregroundStyle(.secondary)
            if tool != "select" {
                HStack { Text(L("画笔大小")); Slider(value:$brushSize,in:1...30) }.font(StudioTheme.font(12)).disabled(busy)
            }
            HStack {
                Button(L("撤销一笔")) { if !strokes.isEmpty { strokes.removeLast(); updatePreview() } }.disabled(strokes.isEmpty || busy)
                Spacer()
                Button(purpose == "refine" ? "清空笔画" : "清空选区") { generation += 1; baseMask = nil; strokes = []; selectionPoints = []; selectionBackend = nil; message = ""; updatePreview() }.disabled(busy)
            }.font(StudioTheme.font(11))
            if video { Text(L("此方式暂支持图片，视频需要逐帧跟踪。")) .font(StudioTheme.font(12)).foregroundStyle(.secondary) }
            if !message.isEmpty { Text(message).font(StudioTheme.font(12)).foregroundStyle(.orange) }
            if busy { ProgressView(L("正在识别目标")).font(StudioTheme.font(12)) }
            StudioButton(title:"确认选区",primary:true) {
                guard let original,let mask = composedMask(original) else { return }
                let image = CIImage(cgImage:mask)
                let maximum = image.applyingFilter("CIAreaMaximum",parameters:[kCIInputExtentKey:CIVector(cgRect:image.extent)])
                var pixel = [UInt8](repeating:0,count:4)
                CIContext().render(maximum,toBitmap:&pixel,rowBytes:4,bounds:CGRect(x:0,y:0,width:1,height:1),format:.RGBA8,colorSpace:CGColorSpaceCreateDeviceRGB())
                guard purpose == "refine" || pixel[0] > 0 else { message = "请先选择需要处理的内容。"; return }
                do {
                    let submitted = ["refine", "cutout"].contains(purpose) ? convertedStrokes(original) : strokes
                    complete(try targetMaskPNG(mask,exifOrientation:exifOrientation,decoderOrientation:decoderOrientation),submitted)
                }
                catch { message = error.localizedDescription }
            }.disabled(video || busy || original == nil || (purpose == "refine" ? strokes.isEmpty : (baseMask == nil && !strokes.contains { text($0["mode"]) == "keep" })))
        }.task { if purpose == "refine" { tool = "keep" }; await load() }
            .onDisappear { generation += 1 }
    }

    private var selectionHint: String {
        if purpose == "refine" { return "涂抹需要保留或擦除的边缘。" }
        return purpose == "cutout" ? "点选要保留的人物或物体，遗漏的部分可继续点选，再用画笔调整。" : "点选或涂抹要去掉的内容，遗漏部分可继续点选。"
    }

    private func convertedStrokes(_ image: CGImage) -> [JSON] {
        let inverse = [1:1,2:2,3:3,4:4,5:5,6:8,7:7,8:6][exifOrientation] ?? 1
        func orient(_ point: (Double,Double),_ orientation: Int) -> (Double,Double) {
            let (x,y) = point
            switch orientation {
            case 2: return (1-x,y)
            case 3: return (1-x,1-y)
            case 4: return (x,1-y)
            case 5: return (y,x)
            case 6: return (1-y,x)
            case 7: return (1-y,1-x)
            case 8: return (y,1-x)
            default: return (x,y)
            }
        }
        let swaps = (inverse >= 5) != (decoderOrientation >= 5)
        let outputWidth = Double(swaps ? image.height : image.width)
        return strokes.map { stroke in
            let points = jsonItems(stroke["points"]).map { point -> [Double] in
                let source = orient(orient((number(point["x"])/100,number(point["y"])/100),inverse),decoderOrientation)
                return [source.0,source.1]
            }
            return ["tool":text(stroke["mode"]) == "remove" ? "eraser" : "brush",
                    "size":number(stroke["size"])/100 * Double(min(image.width,image.height))/outputWidth,
                    "points":points] as JSON
        }
    }

    private func load() async {
        do {
            let loaded = try await Task.detached(priority:.userInitiated) { () throws -> (CGImage,Int,Int) in
                if video {
                    let generator = AVAssetImageGenerator(asset:AVURLAsset(url:url))
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width:1600,height:1600)
                    generator.requestedTimeToleranceBefore = .zero
                    generator.requestedTimeToleranceAfter = .zero
                    return (try await generator.image(at:CMTime(seconds:seconds,preferredTimescale:600)).image,1,1)
                }
                guard let source = CGImageSourceCreateWithURL(url as CFURL,nil),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? Int,
                      let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw LocalError("无法读取素材画面。") }
                guard width > 0,height > 0 else { throw LocalError("无法读取素材画面。") }
                let scale = min(1,8192.0/Double(width),8192.0/Double(height),sqrt(16_777_216.0/Double(width)/Double(height)))
                let maxPixel = max(1,Int((Double(max(width,height))*scale).rounded(.down)))
                let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
                let sourceType = CGImageSourceGetType(source) as String? ?? ""
                let isHEIC = sourceType == UTType.heic.identifier || sourceType == UTType.heif.identifier
                if orientation != 1 && sourceType != UTType.jpeg.identifier && sourceType != UTType.png.identifier && !isHEIC {
                    throw LocalError("暂时无法识别这张照片的方向，请换一张图片。")
                }
                // HEIC exposes its rotation to the media decoder as a display
                // matrix. Reflections remain in the mask conversion.
                let decoderOrientation = isHEIC ? ([1:1,2:3,3:3,4:1,5:6,6:6,7:8,8:8][orientation] ?? 1) : 1
                guard let image = CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,
                    kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:maxPixel] as CFDictionary) else {
                    throw LocalError("无法读取素材画面。")
                }
                return (image,orientation,decoderOrientation)
            }.value
            try Task.checkCancellation()
            original = loaded.0; exifOrientation = loaded.1; decoderOrientation = loaded.2
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }

    private func select(_ point: JSON,from image: CGImage) {
        guard selectionPoints.count < 16 else { message = "最多添加 16 个点，请用画笔调整边缘。"; return }
        generation += 1
        let current = generation
        busy = true
        let x = number(point["x"])/100, y = number(point["y"])/100
        let points = selectionPoints + [[x,y]]
        Task {
            do {
                let mask: CGImage
                let backend: String
                if #available(iOS 17.0,*), selectionBackend != "sam" {
                    do {
                        let selected = try await Task.detached(priority:.userInitiated) {
                            try targetInstanceMask(image,x:x,y:y)
                        }.value
                        if let baseMask {
                            let combined = CIImage(cgImage:selected).applyingFilter("CIMaximumCompositing",parameters:[kCIInputBackgroundImageKey:CIImage(cgImage:baseMask)])
                            guard let result = CIContext().createCGImage(combined,from:combined.extent) else { throw LocalError("无法合并选区。") }
                            mask = result
                        } else { mask = selected }
                        backend = "vision"
                    } catch {
                        if selectionBackend == "vision" { throw error }
                        mask = try await selectRegion(image,points)
                        backend = "sam"
                    }
                } else {
                    mask = try await selectRegion(image,points)
                    backend = "sam"
                }
                guard generation == current else { return }
                baseMask = mask; selectionPoints = points; selectionBackend = backend
                message = "已添加选区，可继续点选遗漏部分。"; busy = false; updatePreview()
            } catch {
                guard generation == current else { return }
                busy = false
                message = (error as? LocalError)?.localizedDescription ?? "自动识别暂不可用，请使用补画选择目标。"
            }
        }
    }

    private func composedMask(_ image: CGImage) -> CGImage? {
        let size = CGSize(width:image.width,height:image.height)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        guard let mask = UIGraphicsImageRenderer(size:size,format:format).image(actions:{ renderer in
            UIColor.black.setFill(); renderer.fill(CGRect(origin:.zero,size:size))
            if let baseMask { UIImage(cgImage:baseMask).draw(in:CGRect(origin:.zero,size:size)) }
            let context = renderer.cgContext
            context.setLineCap(.round); context.setLineJoin(.round)
            for stroke in strokes {
                let points = jsonItems(stroke["points"])
                guard let first = points.first else { continue }
                let color = text(stroke["mode"]) == "remove" ? UIColor.black : UIColor.white
                context.setFillColor(color.cgColor); context.setStrokeColor(color.cgColor)
                let width = number(stroke["size"])/100*min(size.width,size.height)
                func position(_ point: JSON) -> CGPoint { CGPoint(x:number(point["x"])/100*size.width,y:number(point["y"])/100*size.height) }
                let start = position(first)
                if points.count == 1 { context.fillEllipse(in:CGRect(x:start.x-width/2,y:start.y-width/2,width:width,height:width)); continue }
                context.setLineWidth(width); context.beginPath(); context.move(to:start)
                for point in points.dropFirst() { context.addLine(to:position(point)) }
                context.strokePath()
            }
        }).cgImage else { return nil }
        guard purpose == "erase" else { return mask }
        let image = CIImage(cgImage:mask)
        let radius = min(6,max(2,(min(size.width,size.height)*0.002).rounded()))
        let expanded = image.applyingFilter("CIMorphologyMaximum",parameters:[kCIInputRadiusKey:radius])
        return CIContext().createCGImage(expanded,from:image.extent)
    }

    private func updatePreview() {
        guard let original else { return }
        if purpose == "refine" {
            let size = CGSize(width:original.width,height:original.height)
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            display = UIGraphicsImageRenderer(size:size,format:format).image { renderer in
                UIImage(cgImage:original).draw(in:CGRect(origin:.zero,size:size))
                let context = renderer.cgContext
                context.setLineCap(.round); context.setLineJoin(.round)
                for stroke in strokes {
                    let points = jsonItems(stroke["points"])
                    guard let first = points.first else { continue }
                    let color = text(stroke["mode"]) == "remove" ? UIColor.systemBlue : UIColor.systemRed
                    context.setStrokeColor(color.withAlphaComponent(0.65).cgColor)
                    context.setFillColor(color.withAlphaComponent(0.65).cgColor)
                    let width = number(stroke["size"])/100 * min(size.width,size.height)
                    func position(_ point: JSON) -> CGPoint { CGPoint(x:number(point["x"])/100*size.width,y:number(point["y"])/100*size.height) }
                    let start = position(first)
                    if points.count == 1 { context.fillEllipse(in:CGRect(x:start.x-width/2,y:start.y-width/2,width:width,height:width)); continue }
                    context.setLineWidth(width); context.beginPath(); context.move(to:start)
                    for point in points.dropFirst() { context.addLine(to:position(point)) }
                    context.strokePath()
                }
            }.cgImage
            return
        }
        guard let mask = composedMask(original) else { return }
        let source = CIImage(cgImage:original),selection = CIImage(cgImage:mask)
        let overlay = CIImage(color:CIColor(red:1,green:0.16,blue:0.12,alpha:0.48)).cropped(to:source.extent)
        let tinted = overlay.composited(over:source)
        let result = tinted.applyingFilter("CIBlendWithMask",parameters:[kCIInputBackgroundImageKey:source,kCIInputMaskImageKey:selection])
        display = CIContext().createCGImage(result,from:source.extent)
    }
}
