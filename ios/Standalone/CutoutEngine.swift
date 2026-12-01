import Foundation
import CoreGraphics
import CoreImage
import CoreVideo
import Vision

struct CutoutFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// Each clip owns a session so Vision can retain temporal state. Seeking resets it.
final class CutoutEngine {
    let settings: [String:Any]
    private let still: Bool
    private let lock = NSLock()
    private let context = CIContext(options:[.cacheIntermediates:false])
    private var personRequest: VNGeneratePersonSegmentationRequest?
    private var sequence = VNSequenceRequestHandler()
    private var lastTime: Double?
    private var cachedMask: CIImage?
    private var cachedExtent = CGRect.zero
    private var brushMasks: [CIImage]?
    private var previousSubject: [UInt8]?
    private var previousSubjectSize = CGSize.zero

    init(settings: [String:Any], still: Bool = false) {
        self.settings = settings
        self.still = still
    }

    func apply(_ image: CIImage, at seconds: Double = 0) throws -> CIImage {
        lock.lock()
        defer { lock.unlock() }
        let mode = settings["mode"] as? String ?? "none"
        if mode == "none" { return image }
        if mode == "chroma" { return try chroma(image) }
        if let lastTime,seconds < lastTime || seconds-lastTime > 0.5 {
            personRequest = nil
            sequence = VNSequenceRequestHandler()
            previousSubject = nil
        }
        lastTime = seconds
        let extent = image.extent
        var mask: CIImage
        if still, let cachedMask, cachedExtent == extent {
            mask = cachedMask
        } else {
            let base = mode == "custom" ? settings["base"] as? String ?? "empty" : mode
            switch base {
            case "person": mask = try personMask(image,at:seconds)
            case "subject": mask = try subjectMask(image)
            case "full": mask = CIImage(color:.white).cropped(to:extent)
            case "empty": mask = CIImage(color:.black).cropped(to:extent)
            default: throw CutoutFailure(message:"不支持的抠像方式，请重新选择。")
            }
            if still { cachedMask = mask; cachedExtent = extent }
        }
        mask = try paint(mask,in:extent)
        let feather = (settings["feather"] as? Double ?? 0.0)*max(extent.width,extent.height)/1080
        if feather > 0 { mask = mask.clampedToExtent().applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:feather]).cropped(to:extent) }
        return image.applyingFilter("CIBlendWithMask",parameters:[
            kCIInputBackgroundImageKey:CIImage(color:.clear).cropped(to:extent),kCIInputMaskImageKey:mask
        ]).cropped(to:extent)
    }

    private func personMask(_ image: CIImage, at seconds: Double) throws -> CIImage {
        let request = personRequest ?? VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        personRequest = request
        try sequence.perform([request],on:image)
        lastTime = seconds
        guard let buffer = request.results?.first?.pixelBuffer else {
            throw CutoutFailure(message:"人物分割没有返回结果，请换一帧重试或使用自定义抠像。")
        }
        let mask = fitted(CIImage(cvPixelBuffer:buffer),to:image.extent)
        let maximum = mask.applyingFilter("CIAreaMaximum",parameters:[kCIInputExtentKey:CIVector(cgRect:image.extent)])
        var pixel = [UInt8](repeating:0,count:4)
        context.render(maximum,toBitmap:&pixel,rowBytes:4,bounds:CGRect(x:0,y:0,width:1,height:1),format:.RGBA8,colorSpace:CGColorSpaceCreateDeviceRGB())
        guard pixel[0] > 0 else { throw CutoutFailure(message:"这一帧没有识别到人物。可尝试智能主体或自定义画笔。") }
        return mask
    }

    private func subjectMask(_ image: CIImage) throws -> CIImage {
        guard #available(iOS 17.0,macOS 14.0,*) else {
            throw CutoutFailure(message:"智能主体抠像需要 iOS 17 或更新版本。当前系统可使用人物、画笔和色度抠像。")
        }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(ciImage:image,options:[:])
        try handler.perform([request])
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
            throw CutoutFailure(message:"未识别到可分离的主体，请用自定义画笔标出保留区域。")
        }
        var instances = observation.allInstances
        let buffer = observation.instanceMask
        CVPixelBufferLockBaseAddress(buffer,.readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard let address = CVPixelBufferGetBaseAddress(buffer) else { throw CutoutFailure(message:"无法读取主体选区。") }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let indices = (0..<height).flatMap { row in
            Array(UnsafeBufferPointer(start:address.advanced(by:row*rowBytes).assumingMemoryBound(to:UInt8.self),count:width))
        }
        if !still,let previousSubject,previousSubjectSize == CGSize(width:width,height:height) {
            var sizes = [Int:Int](), overlaps = [Int:Int]()
            var previousCount = 0
            for (index,label) in indices.enumerated() {
                if label > 0 { sizes[Int(label),default:0] += 1 }
                if previousSubject[index] > 0 {
                    previousCount += 1
                    if label > 0 { overlaps[Int(label),default:0] += 1 }
                }
            }
            func score(_ instance: Int) -> Double {
                let overlap = overlaps[instance,default:0]
                return Double(overlap)/Double(max(1,previousCount+sizes[instance,default:0]-overlap))
            }
            guard let candidate = instances.max(by:{score($0)<score($1)}),score(candidate)>0 else {
                throw CutoutFailure(message:"主体跟随丢失，请分割这段视频后重新选择主体。")
            }
            instances = IndexSet(integer:candidate)
        } else if let point = settings["point"] as? [String:Double] {
            let x = max(0,min(width-1,Int((point["x"] ?? 50)/100*Double(width))))
            let y = max(0,min(height-1,Int((point["y"] ?? 50)/100*Double(height))))
            let index = Int(indices[y*width+x])
            guard index > 0, instances.contains(index) else { throw CutoutFailure(message:"你点到的是背景，请点选要保留的主体。") }
            instances = IndexSet(integer:index)
        } else if instances.count > 1 {
            throw CutoutFailure(message:"识别到多个主体，请在智能抠像预览中点选要保留的主体。")
        }
        let scaledBuffer = try observation.generateScaledMaskForImage(forInstances:instances,from:handler)
        previousSubject = indices.map { instances.contains(Int($0)) ? 255 : 0 }
        previousSubjectSize = CGSize(width:width,height:height)
        return fitted(CIImage(cvPixelBuffer:scaledBuffer),to:image.extent)
    }

    private func fitted(_ image: CIImage,to extent: CGRect) -> CIImage {
        image.transformed(by:CGAffineTransform(translationX:-image.extent.minX,y:-image.extent.minY))
            .transformed(by:CGAffineTransform(scaleX:extent.width/image.extent.width,y:extent.height/image.extent.height))
            .transformed(by:CGAffineTransform(translationX:extent.minX,y:extent.minY)).cropped(to:extent)
    }

    private func paint(_ input: CIImage,in extent: CGRect) throws -> CIImage {
        let strokes = settings["strokes"] as? [[String:Any]] ?? []
        if strokes.isEmpty { return input }
        if brushMasks == nil || cachedExtent != extent {
            brushMasks = try strokes.map { try brush($0,in:extent) }
            cachedExtent = extent
        }
        var mask = input
        for (index,stroke) in strokes.enumerated() {
            let color: CIColor = stroke["mode"] as? String == "remove" ? .black : .white
            mask = CIImage(color:color).cropped(to:extent).applyingFilter("CIBlendWithMask",parameters:[
                kCIInputBackgroundImageKey:mask,kCIInputMaskImageKey:brushMasks![index]
            ])
        }
        return mask
    }

    private func brush(_ stroke: [String:Any],in extent: CGRect) throws -> CIImage {
        let scale = min(1,1024/max(extent.width,extent.height))
        let width = max(1,Int(extent.width*scale)), height = max(1,Int(extent.height*scale))
        guard let bitmap = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width,
                                     space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else {
            throw CutoutFailure(message:"无法创建画笔选区。")
        }
        let points = stroke["points"] as? [[String:Double]] ?? []
        guard let first = points.first else { throw CutoutFailure(message:"画笔选区为空。") }
        func position(_ point: [String:Double]) -> CGPoint {
            CGPoint(x:(point["x"] ?? 0)/100*Double(width),y:(1-(point["y"] ?? 0)/100)*Double(height))
        }
        let diameter = (stroke["size"] as? Double ?? 6)/100*Double(min(width,height))
        bitmap.setFillColor(gray:0,alpha:1)
        bitmap.fill(CGRect(x:0,y:0,width:width,height:height))
        bitmap.setStrokeColor(gray:1,alpha:1)
        bitmap.setFillColor(gray:1,alpha:1)
        bitmap.setLineWidth(diameter)
        bitmap.setLineCap(.round)
        bitmap.setLineJoin(.round)
        if points.count == 1 {
            let center = position(first)
            bitmap.fillEllipse(in:CGRect(x:center.x-diameter/2,y:center.y-diameter/2,width:diameter,height:diameter))
        } else {
            bitmap.move(to:position(first))
            for point in points.dropFirst() { bitmap.addLine(to:position(point)) }
            bitmap.strokePath()
        }
        guard let image = bitmap.makeImage() else { throw CutoutFailure(message:"无法生成画笔选区。") }
        var mask = fitted(CIImage(cgImage:image),to:extent)
        let hardness = stroke["hardness"] as? Double ?? 0.8
        let blur = (1-hardness)*diameter/scale/5
        if blur > 0 { mask = mask.clampedToExtent().applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:blur]).cropped(to:extent) }
        return mask
    }

    private static let chromaKernel = CIColorKernel(source:"""
        kernel vec4 cutoutChroma(__sample sample, vec3 keyColor, float tolerance, float softness, float spill) {
            vec4 color = unpremultiply(sample);
            vec2 uv = vec2(dot(color.rgb,vec3(-0.168736,-0.331264,0.5)),dot(color.rgb,vec3(0.5,-0.418688,-0.081312)));
            vec2 keyUV = vec2(dot(keyColor,vec3(-0.168736,-0.331264,0.5)),dot(keyColor,vec3(0.5,-0.418688,-0.081312)));
            float distance = length(uv-keyUV);
            float alpha = smoothstep(tolerance,tolerance+max(softness,0.001),distance);
            vec3 dominant = step(vec3(max(max(keyColor.r,keyColor.g),keyColor.b)-0.001),keyColor);
            vec3 rest = vec3(max(color.g,color.b),max(color.r,color.b),max(color.r,color.g));
            color.rgb -= max(color.rgb-rest,vec3(0.0))*dominant*spill*(1.0-alpha);
            color.a *= alpha;
            return premultiply(color);
        }
        """)

    private func chroma(_ image: CIImage) throws -> CIImage {
        let hex = (settings["key_color"] as? String ?? "#00ff00").replacingOccurrences(of:"#",with:"")
        guard let rgb = UInt32(hex,radix:16),let kernel = Self.chromaKernel else {
            throw CutoutFailure(message:"色度抠像初始化失败，请重新取色。")
        }
        let key = CIVector(x:Double((rgb>>16)&255)/255,y:Double((rgb>>8)&255)/255,z:Double(rgb&255)/255)
        guard let result = kernel.apply(extent:image.extent,arguments:[image,key,
            settings["tolerance"] as? Double ?? 0.16,settings["softness"] as? Double ?? 0.08,settings["spill"] as? Double ?? 0.5]) else {
            throw CutoutFailure(message:"无法处理当前色度选区。")
        }
        return result
    }
}
