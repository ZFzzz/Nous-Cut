import AVFoundation
import CoreImage
import CoreText
import ImageIO
import UIKit
import Vision

struct RenderSource {
    let id: String
    let kind: String
    let url: URL
}

private func time(_ seconds: Double) -> CMTime { CMTime(seconds:seconds,preferredTimescale:60_000) }

private struct Key {
    let position: Double
    let value: Double
}

private struct SourceCrop {
    let scale: Double
    let x: Double
    let y: Double

    init?(_ value: Any?) {
        guard let crop = value as? JSON else { return nil }
        let scale = number(crop["scale"])
        let x = number(crop["x"],50), y = number(crop["y"],50)
        guard (1...3).contains(scale), (0...100).contains(x), (0...100).contains(y) else { return nil }
        self.scale = scale
        self.x = x / 100
        self.y = y / 100
    }

    func rect(in bounds: CGRect) -> CGRect {
        let width = bounds.width / scale, height = bounds.height / scale
        return CGRect(x:bounds.minX+(bounds.width-width)*x,
                      y:bounds.minY+(bounds.height-height)*(1-y),width:width,height:height)
    }
}

private struct Drawing {
    let start: Double
    let duration: Double
    var track: CMPersistentTrackID?
    var orientation = CGAffineTransform.identity
    var file: URL?
    var raster: CIImage?
    var erase: CGRect?
    var scale = 1.0
    var x = 0.0
    var y = 0.0
    var opacity = 1.0
    var brightness = 0.0
    var contrast = 1.0
    var saturation = 1.0
    var filter = "none"
    var sharpness = 0.0
    var cutout: CutoutEngine?
    var smartCrop = false
    var stabilizationZoom = 1.0
    var maskShape = "none"
    var maskSize = 0.8
    var fadeIn = 0.0
    var fadeOut = 0.0
    var angle = 0.0
    var widthFraction: Double?
    var fill = false
    var crop: SourceCrop?
    var box: CGRect?
    var keys: [String:[Key]] = [:]

    func value(_ property: String, at position: Double, default base: Double) -> Double {
        guard let options = keys[property], let first = options.first else { return base }
        if position <= first.position { return first.value }
        var previous = first
        for current in options.dropFirst() {
            if position <= current.position {
                let weight = (position-previous.position)/max(0.000001,current.position-previous.position)
                return previous.value + (current.value-previous.value)*weight
            }
            previous = current
        }
        return previous.value
    }

    func place(_ image: CIImage, at seconds: Double, in frame: CGRect) throws -> CIImage {
        let progress = (seconds-start)/duration
        let source = image.transformed(by:orientation)
        var oriented = try cutout?.apply(source,at:seconds) ?? source
        if smartCrop {
            let request=VNDetectHumanRectanglesRequest()
            if (try? VNImageRequestHandler(ciImage:source,options:[:]).perform([request])) != nil,
               let person=request.results?.max(by:{$0.boundingBox.width*$0.boundingBox.height < $1.boundingBox.width*$1.boundingBox.height}) {
                let box=person.boundingBox
                let bounds=source.extent
                let aspect=frame.width/frame.height
                let width=min(bounds.width,bounds.height*aspect)
                let height=min(bounds.height,bounds.width/aspect)
                let x=max(bounds.minX,min(bounds.maxX-width,bounds.minX+box.midX*bounds.width-width/2))
                let y=max(bounds.minY,min(bounds.maxY-height,bounds.minY+box.midY*bounds.height-height/2))
                oriented=oriented.cropped(to:CGRect(x:x,y:y,width:width,height:height))
            }
        }
        let image = crop.map { oriented.cropped(to:$0.rect(in:oriented.extent)) } ?? oriented
        let bounds = image.extent
        let target = box.map { normalized in
            CGRect(x:frame.minX+normalized.minX*frame.width,
                   y:frame.minY+normalized.minY*frame.height,
                   width:normalized.width*frame.width,
                   height:normalized.height*frame.height)
        } ?? frame
        guard target.width > 0, target.height > 0 else { return CIImage(color:.clear).cropped(to:frame) }
        let center = CGAffineTransform(translationX:-bounds.midX,y:-bounds.midY)
        let sx = target.width/bounds.width, sy = target.height/bounds.height
        let fit = widthFraction.map { sx * $0 } ?? (fill ? max(sx,sy) : min(sx,sy))
        let zoom = fit * value("scale",at:progress,default:scale) * stabilizationZoom
        let rotation = CGAffineTransform(rotationAngle:-angle * .pi/180)
        let translation = CGAffineTransform(
            translationX:target.midX+target.width*(value("offsetX",at:progress,default:x)+value("stabilizeX",at:progress,default:0)),
            y:target.midY-target.height*(value("offsetY",at:progress,default:y)+value("stabilizeY",at:progress,default:0)))
        let matrix = center.concatenating(CGAffineTransform(scaleX:zoom,y:zoom)).concatenating(rotation).concatenating(translation)
        let elapsed = seconds-start
        let fading = min(1,fadeIn > 0 ? elapsed/fadeIn : 1,fadeOut > 0 ? (duration-elapsed)/fadeOut : 1)
        let alpha = min(1,max(0,value("opacity",at:progress,default:opacity)*fading))
        var result = image.transformed(by:matrix)
        if brightness != 0 || contrast != 1 || saturation != 1 {
            result = result.applyingFilter("CIColorControls",parameters:["inputBrightness":brightness,"inputContrast":contrast,"inputSaturation":saturation])
        }
        switch filter {
        case "warm":
            result = result.applyingFilter("CITemperatureAndTint",parameters:["inputNeutral":CIVector(x:6500,y:0),"inputTargetNeutral":CIVector(x:7800,y:0)])
        case "cool":
            result = result.applyingFilter("CITemperatureAndTint",parameters:["inputNeutral":CIVector(x:6500,y:0),"inputTargetNeutral":CIVector(x:4800,y:0)])
        case "mono":
            result = result.applyingFilter("CIColorControls",parameters:["inputSaturation":0])
        case "film":
            result = result.applyingFilter("CIColorControls",parameters:["inputSaturation":0.68,"inputContrast":1.12])
        default: break
        }
        if sharpness > 0 {
            result = result.applyingFilter("CISharpenLuminance",parameters:["inputSharpness":sharpness])
        }
        if maskShape == "circle" {
            let radius = min(target.width,target.height)*maskSize/2
            if let mask = CIFilter(name:"CIRadialGradient",parameters:["inputCenter":CIVector(x:target.midX,y:target.midY),
              "inputRadius0":max(0,radius-1),"inputRadius1":radius,"inputColor0":CIColor.white,"inputColor1":CIColor.black])?.outputImage {
                result = result.applyingFilter("CIBlendWithMask",parameters:[
                    kCIInputBackgroundImageKey:CIImage(color:.clear).cropped(to:target),
                    kCIInputMaskImageKey:mask.cropped(to:target)])
            }
        } else if maskShape == "rectangle" {
            result = result.cropped(to:target.insetBy(dx:target.width*(1-maskSize)/2,dy:target.height*(1-maskSize)/2))
        }
        if alpha < 1 {
            result = result.applyingFilter("CIColorMatrix",parameters:[
                "inputAVector":CIVector(x:0,y:0,z:0,w:alpha)
            ])
        }
        return result.cropped(to:target)
    }
}

private final class LayersInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = true
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let drawings: [Drawing]

    init(duration: Double, drawings: [Drawing], tracks: [AVCompositionTrack]) {
        timeRange = CMTimeRange(start:.zero,duration:time(duration))
        requiredSourceTrackIDs = tracks.map { NSNumber(value:$0.trackID) }
        self.drawings = drawings
    }
}

private final class LocalCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA
    ]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA
    ]
    #if targetEnvironment(simulator)
    private let context = CIContext(options:[.cacheIntermediates:false,.useSoftwareRenderer:true])
    #else
    private let context = CIContext(options:[.cacheIntermediates:false])
    #endif
    private let images = NSCache<NSURL, CIImage>()

    override init() {
        super.init()
        images.totalCostLimit = 40 * 1024 * 1024
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        autoreleasepool {
            guard let instruction = request.videoCompositionInstruction as? LayersInstruction,
                  let buffer = request.renderContext.newPixelBuffer() else {
                request.finish(with:LocalError("无法分配视频画面。"))
                return
            }
            let frame = CGRect(origin:.zero,size:request.renderContext.size)
            let seconds = request.compositionTime.seconds
            var picture = CIImage(color:.black).cropped(to:frame)
            for clip in instruction.drawings where seconds >= clip.start && seconds < clip.start+clip.duration {
                if let region = clip.erase {
                    picture = removeText(from:picture,region:region,in:frame)
                    continue
                }
                let image: CIImage?
                if let track = clip.track {
                    image = request.sourceFrame(byTrackID:track).map { CIImage(cvPixelBuffer:$0) }
                } else if let file = clip.file {
                    image = still(file,maxSize:Int(max(frame.width,frame.height)))
                } else {
                    image = clip.raster
                }
                if let image {
                    do { picture = try clip.place(image,at:seconds,in:frame).composited(over:picture).cropped(to:frame) }
                    catch { request.finish(with:error); return }
                }
            }
            context.render(picture,to:buffer,bounds:frame,colorSpace:CGColorSpace(name:CGColorSpace.itur_709))
            request.finish(withComposedVideoFrame:buffer)
        }
    }

    private func removeText(from picture: CIImage, region: CGRect, in frame: CGRect) -> CIImage {
        let rect = CGRect(x:region.minX*frame.width,y:region.minY*frame.height,
                          width:region.width*frame.width,height:region.height*frame.height).integral.intersection(frame)
        guard rect.width >= 1, rect.height >= 1, rect.height+2 < frame.height else { return picture }
        let low = max(frame.minY,min(rect.minY-1,frame.maxY-1))
        let high = max(frame.minY,min(rect.maxY,frame.maxY-1))
        func strip(_ y: CGFloat) -> CIImage {
            picture.cropped(to:CGRect(x:rect.minX,y:y,width:rect.width,height:1))
                .clampedToExtent().cropped(to:rect)
        }
        let fill: CIImage
        if rect.minY == frame.minY {
            fill = strip(high)
        } else if rect.maxY == frame.maxY {
            fill = strip(low)
        } else {
            let gradient = CIFilter(name:"CILinearGradient",parameters:[
                "inputPoint0":CIVector(x:0,y:rect.minY),"inputPoint1":CIVector(x:0,y:rect.maxY),
                "inputColor0":CIColor.black,"inputColor1":CIColor.white
            ])?.outputImage?.cropped(to:rect) ?? CIImage(color:.white).cropped(to:rect)
            fill = strip(high).applyingFilter("CIBlendWithMask",parameters:[
                kCIInputBackgroundImageKey:strip(low),kCIInputMaskImageKey:gradient
            ])
        }
        return fill.composited(over:picture).cropped(to:frame)
    }

    private func still(_ url: URL, maxSize: Int) -> CIImage? {
        if let image = images.object(forKey:url as NSURL) { return image }
        guard let decoder = CGImageSourceCreateWithURL(url as CFURL,nil),
              let bitmap = CGImageSourceCreateThumbnailAtIndex(decoder,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:maxSize
              ] as CFDictionary) else { return nil }
        let image = CIImage(cgImage:bitmap)
        images.setObject(image,forKey:url as NSURL,cost:bitmap.bytesPerRow*bitmap.height)
        return image
    }
}

private final class TimelineBuilder {
    let content = AVMutableComposition()
    private(set) var audio: [AVAudioMixInputParameters] = []
    private(set) var drawings: [Drawing] = []
    let size: CGSize
    let fps: Int32
    private var temporaryVideos: [URL] = []

    init(size: CGSize, fps: Int32) { self.size = size; self.fps = fps }

    deinit {
        for url in temporaryVideos { try? FileManager.default.removeItem(at:url) }
    }

    func stabilize(_ url: URL, duration: Double, offset: Double, speed: Double, strength: Double) async throws -> (x:[Key],y:[Key],zoom:Double) {
        let asset=AVURLAsset(url:url)
        let length=try await asset.load(.duration).seconds
        guard length>0 else { throw LocalError("无法分析防抖画面。") }
        let generator=AVAssetImageGenerator(asset:asset)
        generator.appliesPreferredTrackTransform=true
        generator.maximumSize=CGSize(width:320,height:320)
        generator.requestedTimeToleranceBefore=time(0.08)
        generator.requestedTimeToleranceAfter=time(0.08)
        let count=max(2,min(601,Int(ceil(duration*5))+1))
        var previous: CIImage?
        var path=[CGPoint]()
        var position=CGPoint.zero
        for index in 0..<count {
            try Task.checkCancellation()
            let at=min(max(0,length-0.04),offset+Double(index)/Double(count-1)*duration*speed)
            let bitmap=try await generator.image(at:time(at))
            let image=CIImage(cgImage:bitmap.image)
            if let prior=previous {
                let request=VNTranslationalImageRegistrationRequest(targetedCIImage:prior)
                try VNImageRequestHandler(ciImage:image,options:[:]).perform([request])
                if let transform=request.results?.first?.alignmentTransform {
                    position.x += transform.tx/image.extent.width
                    position.y += transform.ty/image.extent.height
                }
            }
            path.append(position)
            previous=image
        }
        var x=[Key](),y=[Key]()
        for index in path.indices {
            let window=path[max(0,index-3)...min(path.count-1,index+3)]
            let average=window.reduce(CGPoint.zero){ CGPoint(x:$0.x+$1.x,y:$0.y+$1.y) }
            let correction=CGPoint(x:(path[index].x-average.x/CGFloat(window.count))*strength,
                y:(path[index].y-average.y/CGFloat(window.count))*strength)
            let at=Double(index)/Double(count-1)
            x.append(Key(position:at,value:max(-0.07,min(0.07,correction.x))))
            y.append(Key(position:at,value:max(-0.07,min(0.07,-correction.y))))
        }
        return (x,y,1+0.16*strength)
    }

    func reverseVideo(_ url: URL, duration: Double, offset: Double, speed: Double) async throws -> URL {
        let asset = AVURLAsset(url:url)
        let sourceDuration=try await asset.load(.duration).seconds
        guard sourceDuration>0, let track=try await asset.loadTracks(withMediaType:.video).first else {
            throw LocalError("素材没有可倒放的画面。")
        }
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let oriented = CGRect(origin:.zero,size:natural).applying(transform).standardized.size
        let scale = min(1,max(size.width,size.height)/max(oriented.width,oriented.height))
        let width=max(2,Int(oriented.width*scale/2)*2), height=max(2,Int(oriented.height*scale/2)*2)
        let output=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mp4")
        temporaryVideos.append(output)
        let writer=try AVAssetWriter(outputURL:output,fileType:.mp4)
        let input=AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:width,AVVideoHeightKey:height])
        let adaptor=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:width,kCVPixelBufferHeightKey as String:height])
        guard writer.canAdd(input) else { throw LocalError("无法创建倒放视频。") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? LocalError("无法开始倒放。") }
        writer.startSession(atSourceTime:.zero)
        let generator=AVAssetImageGenerator(asset:asset)
        generator.appliesPreferredTrackTransform=true
        generator.maximumSize=CGSize(width:width,height:height)
        generator.requestedTimeToleranceBefore=time(0.04)
        generator.requestedTimeToleranceAfter=time(0.04)
        let context=CIContext(options:[.cacheIntermediates:false])
        let frameCount=max(1,Int(ceil(duration*Double(fps))))
        let begin=max(0,min(offset,sourceDuration-0.01))
        let end=min(sourceDuration,begin+duration*speed)
        do {
            for index in 0..<frameCount {
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData {
                    try Task.checkCancellation()
                    if writer.status == .failed { throw writer.error ?? LocalError("倒放合成失败。") }
                    try await Task.sleep(nanoseconds:5_000_000)
                }
                let position=max(begin,end-(Double(index)+1)/Double(fps)*speed)
                let frame=try await generator.image(at:time(position))
                guard let pool=adaptor.pixelBufferPool else { throw LocalError("无法分配倒放画面。") }
                var buffer: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&buffer)==kCVReturnSuccess, let buffer else {
                    throw LocalError("无法分配倒放画面。")
                }
                var image=CIImage(cgImage:frame.image)
                image=image.transformed(by:CGAffineTransform(scaleX:CGFloat(width)/image.extent.width,y:CGFloat(height)/image.extent.height))
                context.render(image,to:buffer,bounds:CGRect(x:0,y:0,width:width,height:height),colorSpace:CGColorSpaceCreateDeviceRGB())
                guard adaptor.append(buffer,withPresentationTime:CMTime(value:Int64(index),timescale:fps)) else {
                    throw writer.error ?? LocalError("倒放视频写入失败。")
                }
            }
            input.markAsFinished()
            writer.endSession(atSourceTime:time(duration))
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? LocalError("倒放视频生成失败。") }
            return output
        } catch {
            writer.cancelWriting()
            throw error
        }
    }

    func video(_ url: URL, start: Double, duration: Double, offset: Double, speed: Double = 1) async throws -> (CMPersistentTrackID,CGAffineTransform) {
        let asset = AVURLAsset(url:url)
        guard let track = try await asset.loadTracks(withMediaType:.video).first else { throw LocalError("素材没有可用画面。") }
        let range = try await track.load(.timeRange)
        guard let dest = content.addMutableTrack(withMediaType:.video,preferredTrackID:kCMPersistentTrackID_Invalid) else {
            throw LocalError("无法创建视频轨道。")
        }
        try insert(track,in:dest,range:range,start:start,duration:duration,offset:offset,loop:true,speed:speed)
        return try await (dest.trackID,track.load(.preferredTransform))
    }

    private func denoisedAudio(_ url: URL, offset: Double, duration: Double, strength: Double) async throws -> URL {
        let asset=AVURLAsset(url:url)
        let length=try await asset.load(.duration).seconds
        let start=max(0,min(offset,length-0.01))
        guard let exporter=AVAssetExportSession(asset:asset,presetName:AVAssetExportPresetAppleM4A),length>start else {
            throw LocalError("无法读取需要降噪的音频。")
        }
        let extracted=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".m4a")
        let output=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".caf")
        temporaryVideos.append(extracted)
        temporaryVideos.append(output)
        exporter.outputURL=extracted
        exporter.outputFileType = .m4a
        exporter.timeRange=CMTimeRange(start:time(start),duration:time(min(duration,length-start)))
        await withTaskCancellationHandler(operation:{ await exporter.export() },onCancel:{ exporter.cancelExport() })
        guard exporter.status == .completed else { throw exporter.error ?? LocalError("音频提取失败。") }
        let input=try AVAudioFile(forReading:extracted,commonFormat:.pcmFormatFloat32,interleaved:false)
        let format=input.processingFormat
        let file=try AVAudioFile(forWriting:output,settings:format.settings,commonFormat:.pcmFormatFloat32,interleaved:false)
        guard let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:2048) else { throw LocalError("无法处理音频。") }
        let channels=Int(format.channelCount)
        let alpha=Float(1/(1+2*Double.pi*(60+90*strength)/format.sampleRate))
        let gate=Float(0.004+strength*0.025)
        var previous=[Float](repeating:0,count:channels)
        var filtered=[Float](repeating:0,count:channels)
        var envelope=[Float](repeating:0,count:channels)
        while input.framePosition<input.length {
            try Task.checkCancellation()
            try input.read(into:buffer,frameCount:buffer.frameCapacity)
            guard buffer.frameLength>0, let data=buffer.floatChannelData else { break }
            for channel in 0..<channels {
                let samples=data[channel]
                for index in 0..<Int(buffer.frameLength) {
                    let sample=samples[index]
                    let value=alpha*(filtered[channel]+sample-previous[channel])
                    previous[channel]=sample
                    filtered[channel]=value
                    envelope[channel]=max(abs(value),envelope[channel]*0.999)
                    let gain=max(Float(1-strength*0.9),min(1,envelope[channel]/gate))
                    samples[index]=value*gain
                }
            }
            try file.write(from:buffer)
        }
        return output
    }

    func sound(_ url: URL, start: Double, duration: Double, offset: Double, volume: Double, loop: Bool, speed: Double = 1, denoise: Double = 0) async throws {
        guard volume > 0 else { return }
        let original=AVURLAsset(url:url)
        guard !(try await original.loadTracks(withMediaType:.audio)).isEmpty else { return }
        let processed=denoise>0 ? try await denoisedAudio(url,offset:offset,duration:duration*speed,strength:denoise) : url
        let asset = AVURLAsset(url:processed)
        guard let track = try await asset.loadTracks(withMediaType:.audio).first,
              let dest = content.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid) else { return }
        let range = try await track.load(.timeRange)
        try insert(track,in:dest,range:range,start:start,duration:duration,offset:denoise>0 ? 0 : offset,loop:loop,speed:speed)
        let adjustment = AVMutableAudioMixInputParameters(track:dest)
        adjustment.setVolume(Float(volume),at:time(start))
        audio.append(adjustment)
    }

    private func insert(_ track: AVAssetTrack, in dest: AVMutableCompositionTrack, range: CMTimeRange,
                        start: Double, duration: Double, offset: Double, loop: Bool, speed: Double = 1) throws {
        let sourceLength = range.duration.seconds
        guard sourceLength.isFinite, sourceLength > 0 else { throw LocalError("素材时长无效。") }
        var remaining = duration
        var cursor = start
        var source = min(max(0,offset),max(0,sourceLength-0.05))
        var count = 0
        while remaining > 0.00005 {
            let length = min(remaining*speed,sourceLength-source)
            try dest.insertTimeRange(CMTimeRange(start:range.start+time(source),duration:time(length)),of:track,at:time(cursor))
            if speed != 1 {
                dest.scaleTimeRange(CMTimeRange(start:time(cursor),duration:time(length)),toDuration:time(length/speed))
            }
            if !loop { break }
            cursor += length/speed
            remaining -= length/speed
            source = 0
            count += 1
            if count > 800 { throw LocalError("素材太短，请更换视频。") }
        }
    }

    func add(_ drawing: Drawing) { drawings.append(drawing) }

    func addTitle(_ caption: String, style: JSON, drawing: Drawing) {
        guard !caption.isEmpty else { return }
        let maxWidth = max(48,size.width * number(style["maxWidth"],0.86))
        let fontSize = max(8,size.height * number(style["fontSize"],0.053))
        let weight = number(style["fontWeight"],700) >= 600
        let family = text(style["fontFamily"])
        let namedFont: UIFont? = UIFont(name:family,size:fontSize) ?? (family.hasPrefix("Songti") ?
            UIFont(name:weight ? "STSongti-TC-Bold" : "STSongti-TC-Regular",size:fontSize) : nil)
        let font = namedFont ?? .systemFont(ofSize:fontSize,weight:weight ? .bold : .regular)
        let line = NSMutableParagraphStyle()
        line.alignment = text(style["align"]) == "left" ? .left : text(style["align"]) == "right" ? .right : .center
        line.lineHeightMultiple = number(style["lineHeight"],1.1)
        let color = UIColor(localHex:text(style["color"]))
        var attributes: [NSAttributedString.Key:Any] = [
            .font:font,.paragraphStyle:line,.foregroundColor:color,
            .kern:number(style["tracking"])*size.height
        ]
        if style["outline"] as? Bool == true {
            attributes[.strokeColor] = UIColor.black
            attributes[.strokeWidth] = -3
        }
        if style["referenceLine"] as? Bool == true {
            guard let cg = referenceGlyphs(caption,attributes:attributes,target:CGSize(width:maxWidth,height:fontSize)) else { return }
            var title = drawing
            title.raster = CIImage(cgImage:cg)
            title.widthFraction = CGFloat(cg.width)/size.width
            add(title)
            return
        }
        let string = NSAttributedString(string:caption,attributes:attributes)
        let bounds = string.boundingRect(with:CGSize(width:maxWidth,height:size.height),
                                        options:[.usesLineFragmentOrigin,.usesFontLeading],context:nil)
        let titleSize = CGSize(width:ceil(maxWidth),height:ceil(bounds.height)+8)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bitmap = UIGraphicsImageRenderer(size:titleSize,format:format).image { _ in
            string.draw(with:CGRect(x:0,y:4,width:titleSize.width,height:titleSize.height-4),
                        options:[.usesLineFragmentOrigin,.usesFontLeading],context:nil)
        }
        guard let cg = bitmap.cgImage else { return }
        var title = drawing
        title.raster = CIImage(cgImage:cg)
        title.widthFraction = maxWidth/size.width
        add(title)
    }
}

// Keep each recognized line centered on its source box, even if the replacement is longer.
private func referenceGlyphs(_ caption: String, attributes: [NSAttributedString.Key:Any], target: CGSize) -> CGImage? {
    let lines = caption.components(separatedBy:"\n").map { value in
        let line = CTLineCreateWithAttributedString(NSAttributedString(string:value,attributes:attributes))
        let bounds = CTLineGetBoundsWithOptions(line,.useGlyphPathBounds)
        return (line,bounds.isNull ? CGRect.zero : bounds)
    }
    let width = lines.map { $0.1.width }.max() ?? 0
    let lineHeight = lines.map { $0.1.height }.max() ?? 0
    guard width > 0, lineHeight > 0 else { return nil }
    let height = lineHeight*(1+CGFloat(lines.count-1)*1.12)
    let scale = min(target.width/width,target.height/height)
    let size = CGSize(width:ceil(width*scale)+4,height:ceil(height*scale)+4)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size:size,format:format).image { renderer in
        let context = renderer.cgContext
        for (index,(line,ink)) in lines.enumerated() where ink.width > 0 {
            let centerY = (size.height-height*scale)/2 + (CGFloat(index)*1.12+0.5)*lineHeight*scale
            context.saveGState()
            context.translateBy(x:(size.width-ink.width*scale)/2-ink.minX*scale,y:centerY+ink.midY*scale)
            context.scaleBy(x:scale,y:-scale)
            CTLineDraw(line,context)
            context.restoreGState()
        }
    }.cgImage
}

private extension UIColor {
    convenience init(localHex hex: String) {
        let value = UInt32(hex.trimmingCharacters(in:CharacterSet(charactersIn:"#")),radix:16) ?? 0xffffff
        self.init(red:Double(value >> 16 & 255)/255,green:Double(value >> 8 & 255)/255,blue:Double(value & 255)/255,alpha:1)
    }
}

private final class ReferenceTitleSampler {
    private static let serifFont: UIFont? = {
        guard let url = Bundle.main.url(forResource:"NousCutSerif-Regular",withExtension:"ttf",subdirectory:"Fonts") else { return nil }
        CTFontManagerRegisterFontsForURL(url as CFURL,.process,nil)
        return UIFont(name:"NousCutSerif-Regular",size:44)
    }()

    private let generator: AVAssetImageGenerator
    private let request = VNRecognizeTextRequest()
    private var lastTime: Double?
    private var lastFrame: CGImage?

    init(url: URL) {
        generator = AVAssetImageGenerator(asset:AVURLAsset(url:url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width:960,height:960)
        generator.requestedTimeToleranceBefore = time(0.06)
        generator.requestedTimeToleranceAfter = time(0.06)
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans","zh-Hant","en-US"]
    }

    func appearance(of title: JSON, at seconds: Double) async throws -> (CGRect,JSON) {
        try Task.checkCancellation()
        let stored = (title["bounds"] as? [NSNumber]).flatMap { values -> CGRect? in
            guard values.count == 4 else { return nil }
            let box = CGRect(x:values[0].doubleValue,y:1-values[1].doubleValue-values[3].doubleValue,
                             width:values[2].doubleValue,height:values[3].doubleValue)
            return box.width > 0 && box.height > 0 ? box : nil
        }
        let center = stored.map { CGPoint(x:$0.midX,y:$0.midY) } ??
            CGPoint(x:0.5+number(title["x"]),y:0.5-number(title["y"]))
        let height = stored?.height ?? number(title["fontSize"],0.04)/0.98
        let width = stored?.width ?? number(title["maxWidth"],0.8)/1.2
        var bounds = stored ?? CGRect(x:center.x-width/2,y:center.y-height/2,width:width,height:height)
        let original = text(title["text"])
        if lastTime != seconds {
            lastTime = seconds
            lastFrame = try? await generator.image(at:time(seconds)).image
            if let frame = lastFrame { try? VNImageRequestHandler(cgImage:frame).perform([request]) }
        }
        var style: JSON = ["fontSize":height,"maxWidth":width,"fontWeight":400,"referenceLine":true]
        guard let image = lastFrame else { return (bounds,style) }
        if let observation = request.results?.filter({ observation in
            let box = observation.boundingBox
            return observation.topCandidates(1).first?.string == original &&
                abs(box.midX-center.x) < 0.04 && abs(box.midY-center.y) < 0.03
        }).min(by:{ abs($0.boundingBox.midY-center.y) < abs($1.boundingBox.midY-center.y) }) {
            if stored == nil { bounds = observation.boundingBox }
        }
        let rect = CGRect(x:bounds.minX*CGFloat(image.width),y:(1-bounds.maxY)*CGFloat(image.height),
                          width:bounds.width*CGFloat(image.width),height:bounds.height*CGFloat(image.height)).integral
        guard let crop = image.cropping(to:rect), let photo = Self.pixels(crop) else { return (bounds,style) }
        let light = stride(from:0,to:photo.count,by:4).map { index -> Int in
            let red = Int(photo[index]), green = Int(photo[index+1]), blue = Int(photo[index+2])
            return (red*2+green*5+blue)/8
        }
        let sorted = light.sorted()
        let middle = sorted[sorted.count/2]
        let low = sorted[sorted.count/20], high = sorted[sorted.count*19/20]
        let isLight = high-middle >= middle-low
        let contrast = isLight ? high-middle : middle-low
        if contrast >= 20 {
            let foreground = light.map { (isLight ? $0-middle : middle-$0) > contrast/2 }
            let indices = light.indices.filter { (isLight ? light[$0] >= high : light[$0] <= low) }
            let color = (0..<3).map { channel in
                indices.reduce(0) { $0+Int(photo[$1*4+channel]) }/indices.count
            }
            style["color"] = String(format:"%02x%02x%02x",color[0],color[1],color[2])
            let candidates: [(UIFont?,String,Int)] = [
                (Self.serifFont,"NousCutSerif-Regular",400),
                (UIFont.systemFont(ofSize:44),"",400),
                (UIFont.boldSystemFont(ofSize:44),"",700),
                (UIFont(name:"STSongti-TC-Bold",size:44),"SongtiTC-Bold",700),
                (UIFont(name:"Georgia-Italic",size:44),"Georgia-Italic",400)
            ]
            var best = Int.max
            for (font,family,weight) in candidates {
                guard let font, family != "Georgia-Italic" || original.utf8.count == original.count else { continue }
                let ratio = CGFloat(crop.width)/CGFloat(crop.height)
                let measured = NSAttributedString(string:original,attributes:[.font:font])
                let ink = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(measured),.useGlyphPathBounds)
                guard ink.height > 0 else { continue }
                let distance = (ratio*ink.height-ink.width)/CGFloat(max(1,original.count-1))
                let kern = max(-ink.height*0.10,min(ink.height*0.32,distance))
                guard let bitmap = referenceGlyphs(original,attributes:[.font:font,.foregroundColor:UIColor.white,.kern:kern],
                                                   target:CGSize(width:1024,height:60)),
                      let pixels = Self.pixels(bitmap) else { continue }
                var mismatch = 0
                for index in foreground.indices where foreground[index] != (pixels[index*4+3] > 96) {
                    mismatch += 1
                }
                if mismatch < best {
                    best = mismatch
                    style["fontFamily"] = family
                    style["fontWeight"] = weight
                    style["tracking"] = kern/ink.height*bounds.height
                }
            }
        }
        style["fontSize"] = bounds.height
        style["maxWidth"] = bounds.width
        return (bounds,style)
    }

    // Compare the visible strokes of the original OCR line with locally available fonts.
    private static func pixels(_ image: CGImage) -> [UInt8]? {
        let width = 96, height = 24
        var bytes = [UInt8](repeating:0,count:width*height*4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data:buffer.baseAddress,width:width,height:height,
                                          bitsPerComponent:8,bytesPerRow:width*4,space:CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
            return true
        }
        return drawn ? bytes : nil
    }
}

enum LocalRender {
    private static var previewKey: UInt8 = 0
    private static func prepare(project: JSON, sources: [RenderSource], template: LocalTemplate?, referenceSource: URL?,
                                referenceTitles: [JSON], options: JSON) async throws -> (TimelineBuilder,AVMutableVideoComposition,CGSize,Int32) {
        let canvas = project["canvas"] as? JSON ?? [:]
        let width = number(canvas["width"],720), height = number(canvas["height"],1280)
        let resolution = number(options["resolution"],1080)
        let fps = Int32(number(options["fps"],30))
        guard width.isFinite, height.isFinite, min(width,height) > 0, max(width,height)/min(width,height) <= 4,
              [480,720,1080,1440,2160].contains(resolution), [24,25,30,50,60,120].contains(fps) else {
            throw LocalError("导出参数无效。")
        }
        let size = CGSize(width:(width/min(width,height)*resolution/2).rounded()*2,
                          height:(height/min(width,height)*resolution/2).rounded()*2)
        let assets = Dictionary(sources.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
        let builder = TimelineBuilder(size:size,fps:fps)
        let duration: Double
        if let referenceSource {
            duration = try await fromReference(referenceSource,project:project,originalTitles:referenceTitles,assets:assets,builder:builder)
        } else if let template {
            duration = try await fromTemplate(template,project:project,assets:assets,builder:builder)
        } else {
            duration = try await sequence(project,assets:assets,builder:builder)
        }
        let limit: Double = project["reference"] as? Bool == true ? ReferenceScan.durationLimit + 1 : 121
        guard duration.isFinite, duration > 0, duration <= limit else { throw LocalError("作品超出时长限制。") }
        guard let black = Bundle.main.url(forResource:"blank",withExtension:"mp4") else {
            throw LocalError("本机视频资源缺失。")
        }
        _ = try await builder.video(black,start:0,duration:duration,offset:0)
        let videoTracks = builder.content.tracks(withMediaType:.video)
        let composition = AVMutableVideoComposition()
        composition.customVideoCompositorClass = LocalCompositor.self
        composition.instructions = [LayersInstruction(duration:duration,drawings:builder.drawings,tracks:videoTracks)]
        composition.renderSize = size
        composition.frameDuration = CMTime(value:1,timescale:fps)
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        return (builder,composition,size,fps)
    }

    @MainActor
    static func preview(project: JSON, sources: [RenderSource], template: LocalTemplate?, referenceSource: URL?,
                        referenceTitles: [JSON], options: JSON) async throws -> AVPlayerItem {
        let (builder,composition,_,_) = try await prepare(project:project,sources:sources,template:template,
            referenceSource:referenceSource,referenceTitles:referenceTitles,options:options)
        let item = AVPlayerItem(asset:builder.content)
        item.videoComposition = composition
        if !builder.audio.isEmpty {
            let mix = AVMutableAudioMix()
            mix.inputParameters = builder.audio
            item.audioMix = mix
        }
        // Keep intermediate audio/video files alive for the lifetime of the preview item.
        objc_setAssociatedObject(item,&previewKey,builder,.OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return item
    }

    static func run(project: JSON, sources: [RenderSource], template: LocalTemplate?, referenceSource: URL?,
                    referenceTitles: [JSON] = [], options: JSON, output: URL) async throws {
        let (builder,composition,size,fps) = try await prepare(project:project,sources:sources,template:template,
            referenceSource:referenceSource,referenceTitles:referenceTitles,options:options)
        let factor: Double
        switch text(options["bitrate"]) {
        case "low","lower": factor = 0.67
        case "high","higher": factor = 1.45
        default: factor = 1
        }
        let bitrate = Int(min(95_000_000,max(850_000,size.width*size.height*Double(fps)*0.145*factor)))
        do {
            try await write(content:builder.content,composition:composition,audio:builder.audio,output:output,bitrate:bitrate,fps:fps)
        } catch {
            try? FileManager.default.removeItem(at:output)
            if error is CancellationError { throw LocalError("导出已暂停，请回到 App 后重新导出。") }
            throw error
        }
    }

    private static func slotBox(_ value: Any?) -> CGRect? {
        guard let values = value as? [NSNumber], values.count == 4 else { return nil }
        let x = values[0].doubleValue, top = values[1].doubleValue
        let width = values[2].doubleValue, height = values[3].doubleValue
        guard width > 0, height > 0, width <= 1.001, height <= 1.001 else { return nil }
        let box = CGRect(x:max(0,min(1,x)),y:max(0,min(1,1-top-height)),
                         width:min(width,1-max(0,x)),height:min(height,1-max(0,top)))
        return box.width > 0 && box.height > 0 ? box : nil
    }

    private static func fromReference(_ url: URL, project: JSON, originalTitles: [JSON], assets: [String:RenderSource],
                                      builder: TimelineBuilder) async throws -> Double {
        let shots = jsonItems(project["shots"])
        let shotDuration = shots.reduce(0) { $0+number($1["duration"])/1000 }
        let duration = number(project["sourceDuration"],shotDuration)
        guard duration > 0, duration <= ReferenceScan.durationLimit + 0.001 else {
            throw LocalError("参考模板时长无效。")
        }
        var original = Drawing(start:0,duration:duration,fill:true)
        (original.track,original.orientation) = try await builder.video(url,start:0,duration:duration,offset:0)
        builder.add(original)
        try await builder.sound(url,start:0,duration:duration,offset:0,volume:1,loop:false)
        let originals = Dictionary(originalTitles.map { (text($0["id"]),$0) },uniquingKeysWith:{ first,_ in first })
        var elapsed = 0.0
        for shot in shots {
            try Task.checkCancellation()
            let fallbackStart = elapsed
            let length = number(shot["duration"])/1000
            elapsed += length
            let begin = number(shot["sourceStart"],fallbackStart*1000)/1000
            let finish = number(shot["sourceEnd"],elapsed*1000)/1000
            let id = text(shot["asset"])
            guard !id.isEmpty, finish > begin + 0.01 else { continue }
            guard let source = assets[id] else { throw LocalError("替换素材已移除。") }
            var layer = Drawing(start:begin,duration:finish-begin,fill:true,crop:SourceCrop(shot["crop"]),
                                box:slotBox(shot["box"]))
            if source.kind == "image" {
                layer.file = source.url
            } else {
                (layer.track,layer.orientation) = try await builder.video(source.url,start:begin,duration:finish-begin,offset:0)
            }
            builder.add(layer)
        }
        let sampler = ReferenceTitleSampler(url:url)
        for title in jsonItems(project["titles"]) {
            try Task.checkCancellation()
            let id = text(title["id"])
            let originalTitle = originals[id]
            let changed = originalTitle.map { text($0["text"]) != text(title["text"]) } ?? false
            guard changed else { continue }
            let begin = number(title["start"])
            let finish = number(title["end"])
            guard finish > begin else { continue }
            let (bounds,style) = try await sampler.appearance(of:originalTitle ?? title,at:(begin+finish)/2)
            builder.add(Drawing(start:begin,duration:finish-begin,erase:bounds.insetBy(dx:-0.004,dy:-0.006)))
            let drawing = Drawing(start:begin,duration:finish-begin,x:bounds.midX-0.5,y:0.5-bounds.midY)
            builder.addTitle(text(title["text"]),style:style,drawing:drawing)
        }
        return duration
    }

    private static func fromTemplate(_ template: LocalTemplate, project: JSON, assets: [String:RenderSource],
                                     builder: TimelineBuilder) async throws -> Double {
        let timeline = template.timeline
        let tracks = jsonItems(timeline["tracks"])
        let positions = Dictionary(tracks.enumerated().map { (text($0.element["id"]),$0.offset) },uniquingKeysWith:{ first,_ in first })
        let clips = jsonItems(timeline["clips"]).sorted {
            (positions[text($0["trackId"])] ?? 0) < (positions[text($1["trackId"])] ?? 0)
        }
        let media = Dictionary(jsonItems(template.document["media"]).map { (text($0["id"]),$0) },uniquingKeysWith:{ first,_ in first })
        let shots = Dictionary(jsonItems(project["shots"]).map { (text($0["id"]),$0) },uniquingKeysWith:{ first,_ in first })
        let titles = Dictionary(jsonItems(project["titles"]).map { (text($0["id"]),text($0["text"])) },uniquingKeysWith:{ first,_ in first })
        var end = 0.0
        for clip in clips {
            try Task.checkCancellation()
            let start = number(clip["start"]), duration = number(clip["duration"])
            let offset = number(clip["sourceStart"])
            let kind = text(clip["kind"]), id = text(clip["id"]), mediaId = text(clip["mediaId"])
            guard duration > 0, start+duration <= 121 else { throw LocalError("模板中的片段时长无效。") }
            end = max(end,start+duration)
            var drawing = Drawing(start:start,duration:duration,scale:number(clip["scale"],1),
                                  x:number(clip["offsetX"]),y:number(clip["offsetY"]),
                                  opacity:number(clip["opacity"],1),angle:number(clip["rotation"]))
            for entry in jsonItems(clip["keys"]) {
                let property = text(entry["property"])
                drawing.keys[property,default:[]].append(Key(position:number(entry["at"]),value:number(entry["value"])))
            }
            drawing.keys = drawing.keys.mapValues { $0.sorted { $0.position < $1.position } }
            if kind == "text" {
                let style = clip["text"] as? JSON ?? [:]
                builder.addTitle(titles[id] ?? text(style["content"]),style:style,drawing:drawing)
                continue
            }
            guard let item = media[mediaId] else { throw LocalError("模板中的素材已丢失。") }
            let source: RenderSource
            if item["placeholder"] as? Bool == true {
                guard let slot = shots[mediaId], let replacement = assets[text(slot["asset"])] else {
                    throw LocalError("请填好所有素材槽。")
                }
                source = replacement
                drawing.crop = SourceCrop(slot["crop"])
            } else {
                let path = text(item["path"])
                guard path.hasPrefix("assets/"), !path.components(separatedBy:"/").contains("..") else {
                    throw LocalError("模板素材路径无效。")
                }
                source = RenderSource(id:mediaId,kind:kind,url:template.url.appendingPathComponent(path))
            }
            if source.kind == "audio" {
                try await builder.sound(source.url,start:start,duration:duration,offset:offset,volume:number(clip["volume"],1),loop:false)
            } else if source.kind == "video" {
                (drawing.track,drawing.orientation) = try await builder.video(source.url,start:start,duration:duration,offset:offset)
                builder.add(drawing)
            } else {
                drawing.file = source.url
                builder.add(drawing)
            }
        }
        return end
    }

    private static func sequence(_ project: JSON, assets: [String:RenderSource], builder: TimelineBuilder) async throws -> Double {
        var start = 0.0
        for shot in jsonItems(project["shots"]) {
            try Task.checkCancellation()
            let duration = number(shot["duration"])/1000
            let offset = number(shot["offset"])/1000
            guard let source = assets[text(shot["asset"])], duration > 0, start+duration <= ReferenceScan.durationLimit + 1 else {
                throw LocalError("请填好所有镜头。")
            }
            let crop = SourceCrop(shot["crop"])
            let hasFraming = crop != nil || number(shot["zoom"],1) != 1 ||
                number(shot["x"],50) != 50 || number(shot["y"],50) != 50 ||
                !jsonItems(shot["keyframes"]).isEmpty || shot["smartCrop"] as? Bool == true
            var layer = Drawing(start:start,duration:duration,scale:number(shot["zoom"],1),fill:hasFraming,crop:crop)
            layer.opacity=number(shot["opacity"],100)/100
            layer.brightness=number(shot["brightness"])
            layer.contrast=number(shot["contrast"],1)
            layer.saturation=number(shot["saturation"],1)
            let cutout = shot["cutout"] as? JSON ?? (shot["personCutout"] as? Bool == true ? ["mode":"person"] : ["mode":"none"])
            if text(cutout["mode"]) != "none" { layer.cutout = CutoutEngine(settings:cutout,still:source.kind == "image" || shot["freezeAt"] != nil) }
            layer.smartCrop=shot["smartCrop"] as? Bool == true
            layer.filter=text(shot["filter"])
            layer.sharpness=number(shot["sharpness"])
            let mask=shot["mask"] as? JSON
            layer.maskShape=text(mask?["shape"])
            layer.maskSize=number(mask?["size"],80)/100
            layer.fadeIn=number(shot["fadeIn"])
            layer.fadeOut=number(shot["fadeOut"])
            let speed=max(0.25,min(4,number(shot["speed"],1)))
            layer.x = (number(shot["x"],50)-50)/100
            layer.y = (number(shot["y"],50)-50)/100
            for key in jsonItems(shot["keyframes"]) {
                let position = number(key["at"])/duration
                layer.keys["scale",default:[]].append(Key(position:position,value:number(key["zoom"],1)))
                layer.keys["offsetX",default:[]].append(Key(position:position,value:(number(key["x"],50)-50)/100))
                layer.keys["offsetY",default:[]].append(Key(position:position,value:(number(key["y"],50)-50)/100))
            }
            if source.kind == "video", number(shot["stabilize"])>0, shot["freezeAt"]==nil, shot["reverse"] as? Bool != true {
                let correction=try await builder.stabilize(source.url,duration:duration,offset:offset,speed:speed,strength:number(shot["stabilize"]))
                layer.keys["stabilizeX"]=correction.x
                layer.keys["stabilizeY"]=correction.y
                layer.stabilizationZoom=correction.zoom
            }
            if source.kind == "image" {
                layer.file = source.url
            } else if let frozen = shot["freezeAt"] as? NSNumber {
                let generator=AVAssetImageGenerator(asset:AVURLAsset(url:source.url))
                generator.appliesPreferredTrackTransform=true
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
                generator.maximumSize=builder.size
                let frame=try await generator.image(at:time(frozen.doubleValue))
                layer.raster=CIImage(cgImage:frame.image)
            } else if shot["reverse"] as? Bool == true {
                let reversed=try await builder.reverseVideo(source.url,duration:duration,offset:offset,speed:speed)
                (layer.track,layer.orientation)=try await builder.video(reversed,start:start,duration:duration,offset:0)
            } else {
                (layer.track,layer.orientation) = try await builder.video(source.url,start:start,duration:duration,offset:offset,speed:speed)
                try await builder.sound(source.url,start:start,duration:duration,offset:offset,volume:number(shot["volume"],100)/100,loop:false,speed:speed,denoise:number(shot["denoise"]))
            }
            builder.add(layer)
            if let inset = shot["pictureInPicture"] as? JSON, let small = assets[text(inset["asset"])] {
                let insetStart = start+number(inset["start"])
                let insetLength = number(inset["end"])-number(inset["start"])
                let insetSize = number(inset["size"],30)/100
                let x = (number(inset["x"],96)/100-0.5)*(1-insetSize)
                let y = (number(inset["y"],94)/100-0.5)*(1-insetSize)
                var picture = Drawing(start:insetStart,duration:insetLength,scale:insetSize,x:x,y:y)
                if small.kind == "image" {
                    picture.file = small.url
                } else {
                    (picture.track,picture.orientation) = try await builder.video(small.url,start:insetStart,duration:insetLength,offset:0)
                }
                builder.add(picture)
            }
            builder.addTitle(text(shot["caption"]),style:[:],drawing:Drawing(start:start,duration:duration,y:0.32))
            start += duration
        }
        for clip in jsonItems(project["audioClips"]) {
            guard let source=assets[text(clip["asset"])] else { continue }
            let begin=number(clip["start"])/1000
            let duration=min(number(clip["duration"])/1000,start-begin)
            guard duration>0 else { continue }
            try await builder.sound(source.url,start:begin,duration:duration,offset:number(clip["offset"])/1000,
                volume:number(clip["volume"],100)/100,loop:false,speed:number(clip["speed"],1),denoise:number(clip["denoise"]))
        }
        if let setting = project["music"] as? JSON, let track = assets[text(setting["asset"])] {
            try await builder.sound(track.url,start:0,duration:start,offset:0,volume:number(setting["volume"],25)/100,loop:true)
        }
        return start
    }

    private static func write(content: AVMutableComposition, composition: AVMutableVideoComposition,
                              audio: [AVAudioMixInputParameters], output: URL, bitrate: Int, fps: Int32) async throws {
        let reader = try AVAssetReader(asset:content)
        let video = AVAssetReaderVideoCompositionOutput(videoTracks:content.tracks(withMediaType:.video),
            videoSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        video.videoComposition = composition
        let writer = try AVAssetWriter(outputURL:output,fileType:.mp4)
        writer.shouldOptimizeForNetworkUse = true
        let frameSize = composition.renderSize
        let codec: AVVideoCodecType = max(frameSize.width,frameSize.height) > 4096 ? .hevc : .h264
        let videoInput = AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:codec,AVVideoWidthKey:Int(frameSize.width),AVVideoHeightKey:Int(frameSize.height),
            AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:bitrate,AVVideoExpectedSourceFrameRateKey:fps],
            AVVideoColorPropertiesKey:[
                AVVideoColorPrimariesKey:AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey:AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey:AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ])
        var streams = [(output: video as AVAssetReaderOutput, input: videoInput)]
        if !audio.isEmpty {
            let mux = AVMutableAudioMix()
            mux.inputParameters = audio
            let sound = AVAssetReaderAudioMixOutput(audioTracks:content.tracks(withMediaType:.audio),
                                                    audioSettings:[AVFormatIDKey:kAudioFormatLinearPCM])
            sound.audioMix = mux
            let input = AVAssetWriterInput(mediaType:.audio,outputSettings:[
                AVFormatIDKey:kAudioFormatMPEG4AAC,AVNumberOfChannelsKey:2,AVSampleRateKey:44_100,AVEncoderBitRateKey:160_000
            ])
            streams.append((sound,input))
        }
        for (stream,input) in streams {
            guard reader.canAdd(stream), writer.canAdd(input) else { throw LocalError("设备不支持此导出配置。") }
            stream.alwaysCopiesSampleData = false
            reader.add(stream)
            writer.add(input)
        }
        guard reader.startReading(), writer.startWriting() else {
            throw writer.error ?? reader.error ?? LocalError("无法开始导出。")
        }
        writer.startSession(atSourceTime:.zero)
        do {
            var pending = Set(streams.indices)
            while !pending.isEmpty {
                try Task.checkCancellation()
                if writer.status == .failed || reader.status == .failed { throw writer.error ?? reader.error ?? LocalError("导出中断。") }
                var changed = false
                for index in pending {
                    let stream = streams[index]
                    if !stream.input.isReadyForMoreMediaData { continue }
                    if let sample = stream.output.copyNextSampleBuffer() {
                        guard stream.input.append(sample) else { throw writer.error ?? LocalError("无法编码视频。") }
                    } else {
                        stream.input.markAsFinished()
                        pending.remove(index)
                    }
                    changed = true
                }
                if !changed { try await Task.sleep(nanoseconds:4_000_000) }
            }
            if reader.status == .failed { throw reader.error ?? LocalError("读取画面失败。") }
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? LocalError("导出失败。") }
        } catch {
            reader.cancelReading()
            writer.cancelWriting()
            throw error
        }
    }
}

struct ReferenceScan {
    enum Progress {
        case scenes
        case slots
        case text(completed: Int, total: Int)
    }

    static let durationLimit = 300.0
    struct Shot {
        let duration: Double
        let image: CGImage
        let keyframe: Double
        let labels: [String]
    }

    struct Slot {
        let start: Double
        let end: Double
        let box: CGRect
        let image: CGImage
    }

    let width: Int
    let height: Int
    let duration: Double
    let shots: [Shot]
    let slots: [Slot]
    let titles: [JSON]

    private struct Reading {
        let text: String
        let bounds: CGRect
        let start: Double
        var end: Double

        func matches(_ next: Reading) -> Bool {
            text == next.text && abs(end-next.start) < 0.001 &&
                abs(bounds.midX-next.bounds.midX) < 0.035 && abs(bounds.midY-next.bounds.midY) < 0.025
        }
    }

    private static func titles(using generator: AVAssetImageGenerator, shots: [Shot],
                               progress: (Progress) async -> Void) async throws -> [JSON] {
        generator.maximumSize = shots.reduce(0) { $0+$1.duration } > 60 ? CGSize(width:480,height:480) : CGSize(width:720,height:720)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let supported = try request.supportedRecognitionLanguages()
        request.recognitionLanguages = ["zh-Hans","zh-Hant","en-US"].filter { supported.contains($0) }
        var result: [JSON] = []
        var start = 0.0
        for (index,shot) in shots.enumerated() {
            await progress(.text(completed:index,total:shots.count))
            var readings: [Reading] = []
            let end = start+shot.duration
            let window = shot.duration/ceil(shot.duration/1.25)
            var from = start
            while end-from > 0.01 {
                try Task.checkCancellation()
                let until = min(end,from+window)
                if let image = try? await generator.image(at:time((from+until)/2)).image {
                    let current: [Reading] = autoreleasepool {
                        guard (try? VNImageRequestHandler(cgImage:image).perform([request])) != nil else { return [] }
                        return (request.results ?? []).compactMap { observation in
                            guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.5,
                                  candidate.string.count <= 100, observation.boundingBox.height >= 0.012 else { return nil }
                            return Reading(text:candidate.string,bounds:observation.boundingBox,start:from,end:until)
                        }
                    }
                    for reading in current {
                        if let previous = readings.lastIndex(where: { $0.matches(reading) }) {
                            readings[previous].end = until
                        } else {
                            readings.append(reading)
                        }
                    }
                }
                from = until
            }
            for reading in readings {
                let box = reading.bounds
                let width = min(1.0,2*min(box.midX,1-box.midX),max(box.width*1.2,0.22))
                result.append(["id":UUID().uuidString,"label":"镜头 \(index+1) · \(reading.text.prefix(18))",
                               "text":reading.text,"start":reading.start,"end":reading.end,"shotIndex":index,
                               "x":box.midX-0.5,"y":0.5-box.midY,"maxWidth":width,"fontSize":box.height*0.98,
                               "bounds":[box.minX,1-box.maxY,box.width,box.height]])
            }
            start = end
        }
        return result
    }

    private static func overlap(_ first: CGRect, _ second: CGRect) -> CGFloat {
        let joined = first.intersection(second)
        guard !joined.isNull else { return 0 }
        let area = joined.width*joined.height
        let union = first.width*first.height + second.width*second.height - area
        return union > 0 ? area/union : 0
    }

    private static func mergeRectangles(_ input: [CGRect]) -> [CGRect] {
        var rectangles = input.filter { box in
            let area = box.width*box.height
            return area >= 0.02 && area <= 0.68 && box.width >= 0.09 && box.height >= 0.09
        }.sorted { $0.width*$0.height > $1.width*$1.height }
        var changed = true
        while changed {
            changed = false
            outer: for first in rectangles.indices {
                for second in rectangles.indices where second > first {
                    let a = rectangles[first], b = rectangles[second]
                    let joined = a.intersection(b)
                    let joinedArea = joined.isNull ? 0 : joined.width*joined.height
                    let overlapRatio = joinedArea/max(0.0001,min(a.width*a.height,b.width*b.height))
                    let verticalStack = abs(a.minX-b.minX) < 0.06 &&
                        abs(a.width-b.width) < 0.08 && b.minY <= a.maxY+0.1
                    let horizontalStack = abs(a.minY-b.minY) < 0.07 &&
                        abs(a.height-b.height) < 0.1 && b.minX <= a.maxX+0.08
                    if overlapRatio > 0.12 || verticalStack || horizontalStack {
                        let union = a.union(b)
                        if union.width*union.height <= 0.7 {
                            rectangles[first] = union
                            rectangles.remove(at:second)
                            changed = true
                            break outer
                        }
                    }
                }
            }
        }
        var output: [CGRect] = []
        for rectangle in rectangles {
            let area = rectangle.width*rectangle.height
            guard area >= 0.035, area <= 0.62, rectangle.width >= 0.12, rectangle.height >= 0.12 else { continue }
            if output.contains(where:{ overlap($0,rectangle) > 0.86 }) { continue }
            output.append(rectangle)
        }
        return output
    }

    private static func brightnessBox(_ image: CGImage) -> CGRect? {
        let width = 80, height = 45
        var bytes = [UInt8](repeating:0,count:width*height)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data:buffer.baseAddress,width:width,height:height,
                                          bitsPerComponent:8,bytesPerRow:width,space:CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo:CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
            return true
        }
        guard drawn else { return nil }
        let values = bytes.map { Int($0) }
        let sorted = values.sorted()
        let median = Double(sorted[sorted.count/2])
        let high = Double(sorted[sorted.count*95/100])
        let threshold = median + max(10,(high-median)*0.55)
        func longestRun(_ flags: [Bool]) -> ClosedRange<Int>? {
            var best: ClosedRange<Int>?
            var start: Int?
            for index in flags.indices {
                if flags[index] {
                    if start == nil { start = index }
                } else if let first = start {
                    let run = first...index-1
                    if best == nil || run.count > best!.count { best = run }
                    start = nil
                }
            }
            if let first = start {
                let run = first...flags.count-1
                if best == nil || run.count > best!.count { best = run }
            }
            return best
        }
        let columns = (0..<width).map { x in
            let total = (0..<height).reduce(0) { $0+values[$1*width+x] }
            return Double(total)/Double(height) > threshold
        }
        let rows = (0..<height).map { y in
            let total = (0..<width).reduce(0) { $0+values[y*width+$1] }
            return Double(total)/Double(width) > threshold
        }
        guard let cols = longestRun(columns), let lines = longestRun(rows) else { return nil }
        let box = CGRect(x:Double(cols.lowerBound)/Double(width),
                         y:Double(lines.lowerBound)/Double(height),
                         width:Double(cols.count)/Double(width),
                         height:Double(lines.count)/Double(height))
        let area = box.width*box.height
        guard area >= 0.04, area <= 0.62, box.width >= 0.14, box.height >= 0.18,
              box.width <= 0.55, box.height <= 0.95 else { return nil }
        return box
    }

    private static func slotCrop(_ image: CGImage, box: CGRect) -> [UInt8]? {
        let width = 20, height = 24
        let pixels = CGFloat(image.width), lines = CGFloat(image.height)
        let source = CGRect(x:box.minX*pixels,y:(1-box.maxY)*lines,
                            width:box.width*pixels,height:box.height*lines).integral
        guard source.width > 1, source.height > 1, let crop = image.cropping(to:source) else { return nil }
        var bytes = [UInt8](repeating:0,count:width*height)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data:buffer.baseAddress,width:width,height:height,
                                          bitsPerComponent:8,bytesPerRow:width,space:CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo:CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(crop,in:CGRect(x:0,y:0,width:width,height:height))
            return true
        }
        return drawn ? bytes : nil
    }

    private static func contrast(_ values: [UInt8]) -> Double {
        guard !values.isEmpty else { return 0 }
        var total = 0.0
        for value in values { total += Double(value) }
        let mean = total/Double(values.count)
        var variance = 0.0
        for value in values {
            let delta = Double(value)-mean
            variance += delta*delta
        }
        return (variance/Double(values.count)).squareRoot()
    }

    private static func difference(_ first: [UInt8], _ second: [UInt8]) -> Double {
        guard first.count == second.count, !first.isEmpty else { return 0 }
        var total = 0
        for index in first.indices { total += abs(Int(first[index])-Int(second[index])) }
        return Double(total)/Double(first.count)
    }

    private static func photoSlots(using generator: AVAssetImageGenerator, duration: Double) async throws -> [Slot] {
        struct Observation { let time: Double; let boxes: [CGRect] }
        struct Zone { var box: CGRect; var first: Double; var last: Double; var count: Int }
        let request = VNDetectRectanglesRequest()
        request.minimumConfidence = 0.3
        request.minimumAspectRatio = 0.2
        request.maximumAspectRatio = 5
        request.minimumSize = 0.04
        request.maximumObservations = 20
        request.quadratureTolerance = 35
        generator.maximumSize = duration > 30 ? CGSize(width:320,height:320) : CGSize(width:480,height:480)
        generator.requestedTimeToleranceBefore = time(0.02)
        generator.requestedTimeToleranceAfter = time(0.02)
        let interval = duration > 30 ? 1.0 : 0.35
        var observations: [Observation] = []
        var point = 0.0
        while point < duration {
            try Task.checkCancellation()
            if let image = try? await generator.image(at:time(point)).image {
                try? VNImageRequestHandler(cgImage:image).perform([request])
                let detected = (request.results ?? []).map { result -> CGRect in
                    let box = result.boundingBox
                    return CGRect(x:box.minX,y:1-box.maxY,width:box.width,height:box.height)
                }
                var boxes = mergeRectangles(detected)
                if let bright = brightnessBox(image) {
                    if boxes.isEmpty {
                        boxes = [bright]
                    } else if boxes.count == 1, overlap(boxes[0],bright) > 0.2,
                              bright.width*bright.height > boxes[0].width*boxes[0].height*1.25,
                              bright.contains(CGPoint(x:boxes[0].midX,y:boxes[0].midY)) {
                        boxes = [bright]
                    }
                }
                observations.append(Observation(time:point,boxes:boxes))
            }
            point += interval
        }
        var zones: [Zone] = []
        for observation in observations {
            var unused = observation.boxes
            for index in zones.indices {
                guard observation.time-zones[index].last < 1.3 else { continue }
                guard let match = unused.enumerated().max(by:{ overlap($0.element,zones[index].box) < overlap($1.element,zones[index].box) }),
                      overlap(match.element,zones[index].box) > 0.5 else { continue }
                let old = zones[index].box
                let weight: CGFloat = 0.3
                zones[index].box = CGRect(x:old.minX*(1-weight)+match.element.minX*weight,
                                          y:old.minY*(1-weight)+match.element.minY*weight,
                                          width:old.width*(1-weight)+match.element.width*weight,
                                          height:old.height*(1-weight)+match.element.height*weight)
                zones[index].last = observation.time
                zones[index].count += 1
                unused.remove(at:match.offset)
            }
            for box in unused where box.width*box.height >= 0.035 {
                zones.append(Zone(box:box,first:observation.time,last:observation.time,count:1))
            }
        }
        var combined: [Zone] = []
        for zone in zones.sorted(by:{ $0.first < $1.first }) {
            if let index = combined.indices.last,
               zone.first-combined[index].last < 1.5,
               overlap(combined[index].box,zone.box) > 0.6 {
                combined[index].last = max(combined[index].last,zone.last)
                combined[index].count += zone.count
                continue
            }
            combined.append(zone)
        }
        var uniqueZones: [Zone] = []
        for zone in combined.sorted(by:{ $0.box.width*$0.box.height > $1.box.width*$1.box.height }) {
            if let index = uniqueZones.firstIndex(where: { existing in
                let timeOverlap = min(existing.last,zone.last)-max(existing.first,zone.first)
                return overlap(existing.box,zone.box) > 0.5 && timeOverlap > 0.3
            }) {
                uniqueZones[index].first = min(uniqueZones[index].first,zone.first)
                uniqueZones[index].last = max(uniqueZones[index].last,zone.last)
                uniqueZones[index].count += zone.count
                continue
            }
            uniqueZones.append(zone)
        }
        var orderedZones = uniqueZones.filter { $0.last-$0.first >= 0.7 && $0.count >= 2 }
        orderedZones.sort { $0.count > $1.count || ($0.count == $1.count && $0.box.width*$0.box.height > $1.box.width*$1.box.height) }
        orderedZones = Array(orderedZones.prefix(20)).sorted { $0.first < $1.first }
        var slots: [Slot] = []
        for detectedZone in orderedZones {
            guard detectedZone.box.width*detectedZone.box.height >= 0.035,
                  detectedZone.box.width*detectedZone.box.height <= 0.62 else { continue }
            var zone = detectedZone
            let earliest = max(0,detectedZone.first-2.5)
            var earlier = zone.first-0.25
            while earlier >= earliest {
                var found: Double?
                var probe = earlier
                for _ in 0..<5 {
                    if let image = try? await generator.image(at:time(probe)).image,
                       let crop = slotCrop(image,box:zone.box), contrast(crop) > 12 {
                        found = probe
                        break
                    }
                    probe -= duration > 30 ? 0.4 : 0.25
                    if probe < 0 { break }
                }
                guard let found else { break }
                zone.first = found
                earlier = found-0.25
            }
            let latest = min(duration,detectedZone.last+2.5)
            var later = zone.last+0.25
            while later <= latest+0.001 {
                var found: Double?
                var probe = later
                for _ in 0..<5 {
                    if probe <= duration,
                       let image = try? await generator.image(at:time(probe)).image,
                       let crop = slotCrop(image,box:zone.box), contrast(crop) > 12 {
                        found = probe
                        break
                    }
                    probe += duration > 30 ? 0.4 : 0.25
                    if probe > duration { break }
                }
                guard let found else { break }
                zone.last = min(duration,found)
                later = found+0.25
            }
            var boundaries = [zone.first]
            var previous: [UInt8]?
            var transitioning = false
            var cursor = zone.first
            while cursor <= zone.last+0.001 {
                try Task.checkCancellation()
                if let image = try? await generator.image(at:time(cursor)).image,
                   let crop = slotCrop(image,box:zone.box) {
                    if let previous {
                        let distance = difference(previous,crop)
                        let waited = cursor-boundaries[boundaries.count-1]
                        if distance > 16, waited > 0.55, !transitioning || waited > 2.4 {
                            boundaries.append(cursor-0.12)
                            transitioning = true
                        } else if distance < 7 {
                            transitioning = false
                        }
                    }
                    previous = crop
                }
                cursor += duration > 30 ? 0.4 : 0.25
            }
            boundaries.append(zone.last)
            var index = 0
            while index+1 < boundaries.count {
                let begin = max(0,boundaries[index])
                let finish = min(duration,boundaries[index+1])
                index += 1
                guard finish-begin >= 0.35 else { continue }
                let middle = (begin+finish)/2
                guard let image = try? await generator.image(at:time(middle)).image else { continue }
                slots.append(Slot(start:begin,end:finish,box:zone.box,image:image))
            }
        }
        slots.sort {
            if abs($0.start-$1.start) > 0.2 { return $0.start < $1.start }
            return $0.box.minX < $1.box.minX
        }
        var distinct: [Slot] = []
        for slot in slots.sorted(by:{ $0.box.width*$0.box.height > $1.box.width*$1.box.height }) {
            if let index = distinct.firstIndex(where: { existing in
                let timeOverlap = min(existing.end,slot.end)-max(existing.start,slot.start)
                return overlap(existing.box,slot.box) > 0.5 && timeOverlap > 0.3
            }) {
                let old = distinct[index]
                distinct[index] = Slot(start:min(old.start,slot.start),end:max(old.end,slot.end),
                                       box:old.box,image:old.image)
                continue
            }
            distinct.append(slot)
        }
        return distinct.sorted {
            if abs($0.start-$1.start) > 0.2 { return $0.start < $1.start }
            return $0.box.minX < $1.box.minX
        }
    }

    private static func pixels(_ image: CGImage) -> [UInt8]? {
        var bytes = [UInt8](repeating:0,count:32*24*4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data:buffer.baseAddress,width:32,height:24,bitsPerComponent:8,bytesPerRow:32*4,
                                          space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image,in:CGRect(x:0,y:0,width:32,height:24))
            return true
        }
        return drawn ? bytes : nil
    }

    private static func change(_ previous: [UInt8], _ current: [UInt8]) -> Double {
        // Compare the two most changed tiles so a photo inside a static layout can still mark a cut.
        var strongest = 0
        var second = 0
        for tileY in stride(from:0,to:24,by:8) {
            for tileX in stride(from:0,to:32,by:8) {
                var difference = 0
                for y in tileY..<(tileY+8) {
                    for x in tileX..<(tileX+8) {
                        let offset = (y*32+x)*4
                        for channel in offset..<(offset+3) {
                            difference += abs(Int(current[channel])-Int(previous[channel]))
                        }
                    }
                }
                if difference > strongest {
                    second = strongest
                    strongest = difference
                } else if difference > second {
                    second = difference
                }
            }
        }
        return Double(strongest+second)/Double(2*8*8*3)
    }

    private static func cutTimes(_ differences: [(time: Double, score: Double)], duration: Double) -> [Double] {
        func median(_ range: Range<Int>) -> Double {
            let scores = differences[range].map(\.score).sorted()
            guard !scores.isEmpty else { return 0 }
            return (scores[(scores.count-1)/2]+scores[scores.count/2])/2
        }
        let peaks = differences.indices.compactMap { index -> (time: Double, score: Double)? in
            let frame = differences[index]
            guard frame.time >= 0.3, duration-frame.time >= 0.25, frame.score >= 12 else { return nil }
            let before = median(max(0,index-4)..<index)
            let after = median((index+1)..<min(differences.count,index+5))
            let nearby = max(0,index-2)..<min(differences.count,index+3)
            // Reject ordinary motion and choose one boundary for a group of adjacent changes.
            guard frame.score >= max(before,after)*2+2,
                  nearby.first(where: { differences[$0].score >= frame.score }) == index else { return nil }
            return frame
        }
        return [0]+peaks.sorted { $0.score > $1.score }.prefix(59).map(\.time).sorted()
    }

    static func run(_ url: URL, progress: (Progress) async -> Void = { _ in }) async throws -> ReferenceScan {
        await progress(.scenes)
        let asset = AVURLAsset(url:url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration >= 0.2, duration <= durationLimit,
              let track = try await asset.loadTracks(withMediaType:.video).first else {
            throw LocalError("请选取 0.2 至 \(Int(durationLimit)) 秒的视频。")
        }
        let transform = try await track.load(.preferredTransform)
        let rawSize = try await track.load(.naturalSize)
        let size = CGRect(origin:.zero,size:rawSize).applying(transform).size
        let generator = AVAssetImageGenerator(asset:asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = time(0.045)
        generator.requestedTimeToleranceAfter = time(0.045)
        generator.maximumSize = CGSize(width:96,height:96)
        var differences: [(time: Double, score: Double)] = []
        var previous: [UInt8]?
        let sceneStep = duration > 30 ? 0.5 : 0.1
        for point in stride(from:0.0,to:duration,by:sceneStep) {
            try Task.checkCancellation()
            guard let sample = try? await generator.image(at:time(point)), let current = pixels(sample.image) else { continue }
            if let previous {
                differences.append((sample.actualTime.seconds,change(previous,current)))
            }
            previous = current
        }
        guard previous != nil else { throw LocalError("无法读取参考视频画面。") }
        let cuts = cutTimes(differences,duration:duration)
        generator.maximumSize = CGSize(width:360,height:360)
        var shots: [Shot] = []
        let classifier = VNClassifyImageRequest()
        #if targetEnvironment(simulator)
        // The simulator's default scene-classification backend can fail to initialize.
        classifier.usesCPUOnly = true
        #endif
        for (start,end) in zip(cuts,cuts.dropFirst()+[duration]) {
            try Task.checkCancellation()
            let length = end-start
            let frame = try await generator.image(at:time(start+min(0.4,length/2)))
            let handler = VNImageRequestHandler(cgImage:frame.image,options:[:])
            let labels: [String]
            do {
                try handler.perform([classifier])
                labels = (classifier.results ?? []).filter { $0.confidence >= 0.35 }.prefix(3).map(\.identifier)
            } catch {
                labels = []
            }
            let keyframe = frame.actualTime.seconds.isFinite ? frame.actualTime.seconds : start+min(0.4,length/2)
            shots.append(Shot(duration:length,image:frame.image,keyframe:keyframe,labels:labels))
        }
        await progress(.slots)
        let detected = try await photoSlots(using:generator,duration:duration)
        let slots: [Slot]
        if detected.isEmpty {
            var offset = 0.0
            slots = shots.map { shot in
                defer { offset += shot.duration }
                return Slot(start:offset,end:offset+shot.duration,box:CGRect(x:0,y:0,width:1,height:1),image:shot.image)
            }
        } else {
            slots = detected
        }
        let recognized = try await titles(using:generator,shots:shots,progress:progress)
        return ReferenceScan(width:Int(abs(size.width)),height:Int(abs(size.height)),duration:duration,
                             shots:shots,slots:slots,titles:recognized)
    }
}
