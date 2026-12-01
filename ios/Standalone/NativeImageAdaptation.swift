import Foundation
import ImageIO
import UniformTypeIdentifiers

struct NativeImageAdaptation {
    let file: URL
    let changed: Bool
    let originalWidth: Int
    let originalHeight: Int
    let width: Int
    let height: Int

    static func prepare(_ file: URL, target: URL? = nil, replacingOrphan: Bool = false) throws -> NativeImageAdaptation? {
        if let type = UTType(filenameExtension:file.pathExtension), type.conforms(to:.movie) || type.conforms(to:.video) { return nil }
        let rawExtensions: Set<String> = ["dng","raw","cr2","cr3","nef","nrw","arw","rw2","orf","raf","pef","srw"]
        let rawExtension = rawExtensions.contains(file.pathExtension.lowercased())
        guard let source = CGImageSourceCreateWithURL(file as CFURL,nil) else {
            if rawExtension { throw LocalError("无法解码这张 RAW 照片，请尝试导出为普通图片后重新导入。") }
            return nil
        }
        let type = (CGImageSourceGetType(source) as String?).flatMap(UTType.init)
        if type?.conforms(to:.image) != true && !rawExtension { return nil }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0,height > 0 else { throw LocalError("无法读取图片尺寸，请尝试重新导入。") }
        let raw = rawExtension || type?.conforms(to:.rawImage) == true
        // FFmpeg can expose individual tiles as video streams for HEIF grids.
        // Decode the complete, oriented image before handing it to the engine.
        let heif = ["heic", "heif", "heics", "heifs"].contains(file.pathExtension.lowercased()) ||
            ["public.heic", "public.heif", "public.heics"].contains(type?.identifier ?? "")
        let limit = 16_777_216.0
        let scale = min(1,8192.0/Double(width),8192.0/Double(height),sqrt(limit/Double(width)/Double(height)))
        guard raw || heif || scale < 1 else {
            return NativeImageAdaptation(file:file,changed:false,originalWidth:width,originalHeight:height,width:width,height:height)
        }
        var maxPixel = max(1,Int((Double(max(width,height))*scale).rounded(.down)))
        var decoded: CGImage?
        while maxPixel > 0 {
            let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:maxPixel,
                kCGImageSourceShouldCacheImmediately:true]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary) else {
                throw LocalError("无法解码这张图片，请尝试导出为普通图片后重新导入。")
            }
            if image.width <= 8192 && image.height <= 8192 && Double(image.width)*Double(image.height) <= limit {
                decoded = image
                break
            }
            maxPixel -= 1
        }
        guard let image = decoded else { throw LocalError("图片尺寸无法适配，请尝试重新导入。") }
        let target = target ?? file.deletingPathExtension().appendingPathExtension("png")
        if target != file && FileManager.default.fileExists(atPath:target.path) && !replacingOrphan {
            throw LocalError("图片适配文件已存在，请重新导入。")
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else {
            throw LocalError("无法创建适配图片，请检查设备存储空间。")
        }
        CGImageDestinationAddImage(destination,image,nil)
        guard CGImageDestinationFinalize(destination) else { throw LocalError("无法生成适配图片，请检查设备存储空间。") }
        do { try (data as Data).write(to:target,options:.atomic) }
        catch { throw LocalError("无法保存适配图片，请检查设备存储空间。") }
        return NativeImageAdaptation(file:target,changed:true,originalWidth:width,originalHeight:height,width:image.width,height:image.height)
    }
}
