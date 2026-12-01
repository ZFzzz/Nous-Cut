import CoreImage
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
import Vision

// Vision and the preview use the display orientation. The editor's JPEG
// decoder uses encoded pixel order, so return the mask to that orientation.
func targetMaskPNG(_ mask: CGImage, exifOrientation: Int, decoderOrientation: Int = 1) throws -> Data {
    let inverse = [1:1,2:2,3:3,4:4,5:5,6:8,7:7,8:6][exifOrientation] ?? 1
    let image = CIImage(cgImage:mask).oriented(forExifOrientation:Int32(inverse)).oriented(forExifOrientation:Int32(decoderOrientation))
    guard let output = CIContext().createCGImage(image,from:image.extent) else { throw LocalError("无法生成目标选区。") }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else { throw LocalError("无法保存目标选区。") }
    CGImageDestinationAddImage(destination,output,nil)
    guard CGImageDestinationFinalize(destination) else { throw LocalError("无法保存目标选区。") }
    return data as Data
}

@available(iOS 17.0,macOS 14.0,*)
func targetInstanceMask(_ image: CGImage,x: Double,y: Double) throws -> CGImage {
    func detect(_ image: CGImage,_ x: Double,_ y: Double) throws -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage:image,options:[:])
        try handler.perform([request])
        guard let observation = request.results?.first else { return nil }
        let buffer = observation.instanceMask
        CVPixelBufferLockBaseAddress(buffer,.readOnly)
        let width = CVPixelBufferGetWidth(buffer),height = CVPixelBufferGetHeight(buffer)
        guard let address = CVPixelBufferGetBaseAddress(buffer) else {
            CVPixelBufferUnlockBaseAddress(buffer,.readOnly)
            throw LocalError("无法读取主体选区。")
        }
        let px = min(width-1,max(0,Int(x*Double(width))))
        let py = min(height-1,max(0,Int(y*Double(height))))
        let label = Int(address.advanced(by:py*CVPixelBufferGetBytesPerRow(buffer)+px).assumingMemoryBound(to:UInt8.self).pointee)
        CVPixelBufferUnlockBaseAddress(buffer,.readOnly)
        guard label > 0,observation.allInstances.contains(label) else { return nil }
        let selected = try observation.generateScaledMaskForImage(forInstances:IndexSet(integer:label),from:handler)
        let ci = CIImage(cvPixelBuffer:selected)
        return CIContext().createCGImage(ci,from:ci.extent)
    }
    if let mask = try detect(image,x,y) { return mask }
    // A small background figure can be missed at full-frame scale. Retry on
    // the tapped neighbourhood and place the result back in source coordinates.
    let width = Double(image.width),height = Double(image.height)
    let cropWidth = max(1,Int(width*0.4)),cropHeight = max(1,Int(height*0.4))
    let left = max(0,min(image.width-cropWidth,Int(x*width)-cropWidth/2))
    let top = max(0,min(image.height-cropHeight,Int(y*height)-cropHeight/2))
    let rect = CGRect(x:left,y:top,width:cropWidth,height:cropHeight)
    guard let crop = image.cropping(to:rect),
          let selected = try detect(crop,(x*width-Double(left))/Double(cropWidth),(y*height-Double(top))/Double(cropHeight)) else {
        throw LocalError("这里没有可识别的主体，请点选主体或使用画笔。")
    }
    let extent = CGRect(x:0,y:0,width:image.width,height:image.height)
    let inset = CIImage(cgImage:selected).transformed(by:CGAffineTransform(translationX:CGFloat(left),y:CGFloat(image.height-top-cropHeight)))
    let output = inset.composited(over:CIImage(color:.black).cropped(to:extent))
    guard let mask = CIContext().createCGImage(output,from:extent) else { throw LocalError("无法生成目标选区。") }
    return mask
}
