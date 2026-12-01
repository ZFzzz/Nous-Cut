import AVFoundation
import Foundation

#if NOUS_CONCAT
// Called on Concat's speech worker. The main thread remains available for the
// synthesizer's callbacks while Rust waits for the completed WAV segment.
func nousCutConcatSpeak(
    _ input: UnsafePointer<CChar>?, _ output: UnsafePointer<CChar>?, _ speed: Float,
    _ cancelled: (@convention(c) (UnsafeRawPointer?) -> Int32)?, _ context: UnsafeRawPointer?
) -> Int32 {
    guard let input, let output, !Thread.isMainThread else { return -1 }
    let content=String(cString:input), path=String(cString:output)
    let finished=DispatchSemaphore(value:0)
    let result=VoiceResult()
    DispatchQueue.main.async {
        result.lock.lock()
        guard !result.cancelled else {
            result.lock.unlock()
            finished.signal()
            return
        }
        let writer=ConcatVoiceWriter(content:content,path:path,speed:speed,isCancelled: {
            result.lock.lock(); defer { result.lock.unlock() }
            return result.cancelled
        }) { success in
            result.lock.lock(); result.success=success; result.writer=nil; result.lock.unlock()
            finished.signal()
        }
        result.writer=writer
        result.lock.unlock()
        writer.start()
    }
    let deadline=Date().addingTimeInterval(120)
    while finished.wait(timeout:.now()+0.05) == .timedOut {
        if (cancelled?(context) ?? 0) != 0 || Date() >= deadline {
            result.lock.lock(); result.cancelled=true; result.lock.unlock()
            DispatchQueue.main.async {
                result.lock.lock(); let writer=result.writer; result.lock.unlock()
                writer?.cancel()
            }
            // The writer closes its file before acknowledging cancellation.
            _ = finished.wait(timeout:.now()+2)
            return -1
        }
    }
    result.lock.lock(); defer { result.lock.unlock() }
    return result.success ? 0 : -1
}

private final class VoiceResult {
    let lock=NSLock()
    var writer: ConcatVoiceWriter?
    var success=false
    var cancelled=false
}

private final class ConcatVoiceWriter: NSObject {
    private let synth=AVSpeechSynthesizer()
    private let content: String
    private let path: String
    private let speed: Float
    private let isCancelled: () -> Bool
    private let lock=NSLock()
    private var file: AVAudioFile?
    private var frames: AVAudioFramePosition=0
    private var completion: ((Bool)->Void)?
    init(content: String,path: String,speed: Float,isCancelled: @escaping () -> Bool,completion: @escaping (Bool)->Void) {
        self.content=content; self.path=path; self.speed=speed
        self.isCancelled=isCancelled; self.completion=completion
    }
    func start() {
        let utterance=AVSpeechUtterance(string:content)
        utterance.voice=AVSpeechSynthesisVoice(language:"zh-CN")
        utterance.rate=min(AVSpeechUtteranceMaximumSpeechRate,max(AVSpeechUtteranceMinimumSpeechRate,AVSpeechUtteranceDefaultSpeechRate*speed))
        synth.write(utterance) { [self] buffer in
            lock.lock()
            guard completion != nil else { lock.unlock(); return }
            var outcome: Bool?
            if isCancelled() {
                outcome=false
            } else if let pcm=buffer as? AVAudioPCMBuffer {
                if pcm.frameLength == 0 {
                    outcome=frames > 0
                } else {
                    do {
                        if file == nil { file=try AVAudioFile(forWriting:URL(fileURLWithPath:path),settings:pcm.format.settings) }
                        try file?.write(from:pcm)
                        frames+=AVAudioFramePosition(pcm.frameLength)
                    } catch { outcome=false }
                }
            } else {
                outcome=false
            }
            let callback=outcome == nil ? nil : completion
            if outcome != nil { completion=nil; file=nil }
            lock.unlock()
            if let outcome { callback?(outcome) }
        }
    }
    func cancel() {
        synth.stopSpeaking(at:.immediate)
        lock.lock()
        let callback=completion
        completion=nil
        file=nil
        lock.unlock()
        callback?(false)
    }
}
#endif
