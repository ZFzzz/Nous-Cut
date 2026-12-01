import AVFoundation
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

/// Converts the finished timeline render into formats supported by Photos.
enum NativeMediaExport {
    static func convert(_ source: URL, type: String, quality: String) async throws -> (URL, URL?, Int, Int, Int) {
        if type == "gif" { return try await gif(source, quality:quality) }
        if type == "live" { return try await live(source) }
        return (source,nil,0,0,0)
    }

    private static func gif(_ source: URL, quality: String) async throws -> (URL, URL?, Int, Int, Int) {
        let levels = ["sd":(480,12),"hd":(720,15),"uhd":(1080,20)]
        guard let (side,fps) = levels[quality] else { throw LocalError("无法识别 GIF 画质。") }
        let asset = AVURLAsset(url:source)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw LocalError("无法读取视频时长。") }
        let output = source.deletingPathExtension().appendingPathExtension("gif")
        let count = max(1,Int(ceil(duration * Double(fps))))
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL,UTType.gif.identifier as CFString,count,nil) else { throw LocalError("无法创建 GIF。") }
        let generator = AVAssetImageGenerator(asset:asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width:side,height:side)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        CGImageDestinationSetProperties(destination,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFLoopCount:0]] as CFDictionary)
        var width = 0, height = 0
        do {
            for index in 0..<count {
                try Task.checkCancellation()
                let image = try generator.copyCGImage(at:CMTime(seconds:Double(index)/Double(fps),preferredTimescale:60000),actualTime:nil)
                width = image.width; height = image.height
                let startCentiseconds = (Double(index) * 100 / Double(fps)).rounded()
                let endCentiseconds = (min(duration,Double(index+1)/Double(fps)) * 100).rounded()
                let delay = max(1,endCentiseconds-startCentiseconds)/100
                CGImageDestinationAddImage(destination,image,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFUnclampedDelayTime:delay,kCGImagePropertyGIFDelayTime:delay]] as CFDictionary)
            }
            guard CGImageDestinationFinalize(destination) else { throw LocalError("GIF 写入失败。") }
            return (output,nil,width,height,fps)
        } catch { try? FileManager.default.removeItem(at:output); throw error }
    }

    private static func live(_ source: URL) async throws -> (URL, URL?, Int, Int, Int) {
        let asset = AVURLAsset(url:source)
        let duration = try await asset.load(.duration)
        guard duration.seconds.isFinite, duration.seconds > 0 else { throw LocalError("无法读取实况时长。") }
        let id = UUID().uuidString
        let still = source.deletingPathExtension().appendingPathExtension("jpg")
        let movie = source.deletingPathExtension().appendingPathExtension("mov")
        let requestedTime = CMTimeMultiplyByFloat64(duration,multiplier:0.5)
        do {
            let generator = AVAssetImageGenerator(asset:asset)
            generator.appliesPreferredTrackTransform = true
            var keyTime = CMTime.zero
            let image = try generator.copyCGImage(at:requestedTime,actualTime:&keyTime)
            guard let destination = CGImageDestinationCreateWithURL(still as CFURL,UTType.jpeg.identifier as CFString,1,nil) else { throw LocalError("无法创建实况封面。") }
            let properties: [CFString:Any] = [kCGImagePropertyMakerAppleDictionary:["17":id],kCGImageDestinationLossyCompressionQuality:0.95]
            CGImageDestinationAddImage(destination,image,properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw LocalError("实况封面写入失败。") }
            try await writeMovie(asset:asset,output:movie,id:id,keyTime:keyTime)
            _ = try await recognizeLive(still:still,movie:movie)
            return (movie,still,image.width,image.height,0)
        } catch {
            try? FileManager.default.removeItem(at:still)
            try? FileManager.default.removeItem(at:movie)
            throw error
        }
    }

    static func recognizeLive(still: URL, movie: URL) async throws -> PHLivePhoto {
        try await withCheckedThrowingContinuation { continuation in
            PHLivePhoto.request(withResourceFileURLs:[still,movie],placeholderImage:nil,targetSize:.zero,contentMode:.aspectFit) { live,info in
                if (info[PHLivePhotoInfoIsDegradedKey] as? Bool) == true { return }
                if let error = info[PHLivePhotoInfoErrorKey] as? Error { continuation.resume(throwing:error) }
                else if let live { continuation.resume(returning:live) }
                else { continuation.resume(throwing:LocalError("系统无法识别生成的实况照片。")) }
            }
        }
    }

    private static func writeMovie(asset: AVAsset, output: URL, id: String, keyTime: CMTime) async throws {
        let reader = try AVAssetReader(asset:asset)
        let writer = try AVAssetWriter(outputURL:output,fileType:.mov)
        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        let identifier = AVMutableMetadataItem()
        identifier.keySpace = .quickTimeMetadata
        identifier.key = "com.apple.quicktime.content.identifier" as NSString
        identifier.value = id as NSString
        identifier.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [identifier]
        var pairs: [(AVAssetReaderTrackOutput,AVAssetWriterInput)] = []
        for type in [AVMediaType.video,.audio] {
            for track in try await asset.loadTracks(withMediaType:type) {
                let descriptions = try await track.load(.formatDescriptions)
                guard let format = descriptions.first else { continue }
                let input = AVAssetWriterInput(mediaType:type,outputSettings:nil,sourceFormatHint:format)
                input.transform = try await track.load(.preferredTransform)
                let trackOutput = AVAssetReaderTrackOutput(track:track,outputSettings:nil)
                guard reader.canAdd(trackOutput), writer.canAdd(input) else { throw LocalError("当前素材无法封装为实况。") }
                reader.add(trackOutput); writer.add(input); pairs.append((trackOutput,input))
            }
        }
        guard !pairs.isEmpty else { throw LocalError("实况视频没有画面。") }
        let spec: NSDictionary = [kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String:"mdta/com.apple.quicktime.still-image-time",kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String:kCMMetadataBaseDataType_SInt8 as String]
        var format: CMFormatDescription?
        let status = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator:kCFAllocatorDefault,metadataType:kCMMetadataFormatType_Boxed,metadataSpecifications:[spec] as CFArray,formatDescriptionOut:&format)
        guard status == noErr, let format else { throw LocalError("无法创建实况元数据。") }
        let metadataInput = AVAssetWriterInput(mediaType:.metadata,outputSettings:nil,sourceFormatHint:format)
        guard writer.canAdd(metadataInput) else { throw LocalError("无法写入实况元数据。") }
        writer.add(metadataInput)
        let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput:metadataInput)
        guard writer.startWriting(), reader.startReading() else { throw writer.error ?? reader.error ?? LocalError("无法开始实况封装。") }
        writer.startSession(atSourceTime:.zero)
        let stillTime = AVMutableMetadataItem()
        stillTime.keySpace = .quickTimeMetadata
        stillTime.key = "com.apple.quicktime.still-image-time" as NSString
        stillTime.value = NSNumber(value:Int8(0))
        stillTime.dataType = kCMMetadataBaseDataType_SInt8 as String
        let group = AVTimedMetadataGroup(items:[stillTime],timeRange:CMTimeRange(start:keyTime,duration:CMTime(value:1,timescale:600)))
        guard adaptor.append(group) else { throw writer.error ?? LocalError("无法写入实况封面时间。") }
        metadataInput.markAsFinished()
        var active = Array(repeating:true,count:pairs.count)
        while active.contains(true) {
            try Task.checkCancellation()
            var advanced = false
            for index in pairs.indices where active[index] && pairs[index].1.isReadyForMoreMediaData {
                if let sample = pairs[index].0.copyNextSampleBuffer() {
                    guard pairs[index].1.append(sample) else { throw writer.error ?? LocalError("实况视频写入失败。") }
                } else { pairs[index].1.markAsFinished(); active[index] = false }
                advanced = true
            }
            if !advanced { try await Task.sleep(nanoseconds:5_000_000) }
        }
        guard reader.status == .completed else { throw reader.error ?? LocalError("实况视频读取失败。") }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? LocalError("实况视频封装失败。") }
    }
}
