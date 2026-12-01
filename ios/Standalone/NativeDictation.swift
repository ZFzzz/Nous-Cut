import AVFoundation
import Speech
import UIKit

@MainActor
final class NativeSpeech {
    enum CancellationReason { case requested, background, audioInterruption }
    struct Update {
        let phase: NativeDictationState.Phase
        let transcript: String
        let level: Double
    }
    private struct AudioSettings {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let options: AVAudioSession.CategoryOptions
    }
    private var state = NativeDictationState()
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var authorizing: Task<Void,Never>?
    private var timeout: Task<Void,Never>?
    private var recordingLimit: Task<Void,Never>?
    private var observers: [NSObjectProtocol] = []
    private var tapInstalled = false
    private var audioSettings: AudioSettings?
    private var update: ((Update) -> Void)?
    private var cancellation: ((CancellationReason) -> Void)?
    private var completion: ((Result<String,Error>) -> Void)?
    private var level: Double = 0
    private var lastMeterUpdate: TimeInterval = 0
    private var recognitionFinal = false

    func begin(onUpdate: @escaping (Update) -> Void = { _ in }, onCancel: @escaping (CancellationReason) -> Void = { _ in }, completion: @escaping (Result<String,Error>) -> Void) throws {
        try begin(UUID(),onUpdate:onUpdate,onCancel:onCancel,completion:completion)
    }

    private func begin(_ id: UUID, onUpdate: @escaping (Update) -> Void, onCancel: @escaping (CancellationReason) -> Void, completion: @escaping (Result<String,Error>) -> Void) throws {
        guard state.begin(id:id) != nil else { throw LocalError("已有语音输入正在进行。") }
        self.update = onUpdate
        self.cancellation = onCancel
        self.completion = completion
        level = 0
        recognitionFinal = false
        emit()
        observers.append(NotificationCenter.default.addObserver(forName:UIApplication.didEnterBackgroundNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in self?.cancel(id,reason:.background) }
        })
        authorizing = Task { [weak self] in
            guard let self, self.state.owns(id), self.state.phase == .authorizing else { return }
            do {
                let authorized = await withCheckedContinuation { continuation in
                    SFSpeechRecognizer.requestAuthorization { continuation.resume(returning:$0) }
                }
                guard self.state.owns(id), self.state.phase == .authorizing else { return }
                guard authorized == .authorized else { throw LocalError("请在系统设置中允许语音识别。") }
                let permitted = await withCheckedContinuation { continuation in
                    AVAudioSession.sharedInstance().requestRecordPermission { continuation.resume(returning:$0) }
                }
                guard self.state.owns(id), self.state.phase == .authorizing else { return }
                guard permitted else { throw LocalError("请在系统设置中允许麦克风。") }
                try self.startCapture(id)
            } catch {
                self.complete(id,result:.failure(error))
            }
        }
    }

    func finish() {
        guard let id = state.token else { return }
        switch state.finish(id) {
        case .none: return
        case .cancelPermission:
            complete(id,result:.success(""))
        case .recognize:
            stopCapture()
            request?.endAudio()
            level = 0
            emit()
            if recognitionFinal { complete(id,result:.success(state.finalText)); return }
            // Keep the recognizer alive for its final result after endAudio.
            // Silence can close quickly, while actual speech gets a finalization window.
            let delay: UInt64 = state.hasSignal ? 3_000_000_000 : 400_000_000
            timeout = Task { [weak self] in
                try? await Task.sleep(nanoseconds:delay)
                guard !Task.isCancelled, let self, self.state.owns(id) else { return }
                self.complete(id,result:.success(self.state.finalText))
            }
        }
    }

    func cancel() {
        guard let id = state.token else { return }
        cancel(id,reason:.requested)
    }

    private func cancel(_ id: UUID, reason: CancellationReason) {
        complete(id,result:.success(""),cancelledBy:reason)
    }

    // Compatibility for the existing JavaScript bridge's dictate/stopDictation pair.
    func stop() { finish() }
    func dictate() async throws -> String {
        try Task.checkCancellation()
        let id = UUID()
        return try await withTaskCancellationHandler(operation:{
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                do { try begin(id,onUpdate:{ _ in },onCancel:{ _ in }) { continuation.resume(with:$0) } }
                catch { continuation.resume(throwing:error) }
            }
        },onCancel:{ [weak self] in Task { @MainActor in self?.cancel(id,reason:.requested) } })
    }

    private func startCapture(_ id: UUID) throws {
        guard state.owns(id), state.phase == .authorizing else { return }
        guard let recognizer = SFSpeechRecognizer(locale:NativeLocalization.speechLocale), recognizer.isAvailable else {
            throw LocalError(L("语音识别服务暂不可用。"))
        }
        let session = AVAudioSession.sharedInstance()
        audioSettings = AudioSettings(category:session.category,mode:session.mode,options:session.categoryOptions)
        try session.setCategory(.record,mode:.measurement,options:[])
        try session.setActive(true)
        let audio = AVAudioEngine()
        engine = audio
        let buffer = SFSpeechAudioBufferRecognitionRequest()
        buffer.shouldReportPartialResults = true
        buffer.taskHint = .dictation
        request = buffer
        let input = audio.inputNode
        let format = input.outputFormat(forBus:0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw LocalError("麦克风暂不可用。") }
        guard state.permissionGranted(id) else { return }
        lastMeterUpdate = 0
        input.installTap(onBus:0,bufferSize:1024,format:format) { [weak self] pcm,_ in
            buffer.append(pcm)
            let frames = Int(pcm.frameLength)
            guard frames > 0, let channel = pcm.floatChannelData?[0] else { return }
            var sum: Double = 0
            for index in 0..<frames { let value = Double(channel[index]); sum += value*value }
            let rms = sqrt(sum/Double(frames))
            let duration = Double(frames)/pcm.format.sampleRate
            Task { @MainActor in self?.receiveMeter(id,rms:rms,duration:duration) }
        }
        tapInstalled = true
        recognition = recognizer.recognitionTask(with:buffer) { [weak self] result,error in
            Task { @MainActor in
                guard let self, self.state.owns(id) else { return }
                if let result, self.state.recognize(id,text:result.bestTranscription.formattedString) {
                    self.emit()
                    if result.isFinal {
                        self.recognitionFinal = true
                        self.stopCapture()
                        self.level = 0
                        self.emit()
                        if self.state.phase == .finishing { self.complete(id,result:.success(self.state.finalText)) }
                        return
                    }
                }
                if let error {
                    if self.state.phase == .recording, !self.state.finalText.isEmpty {
                        self.recognitionFinal = true
                        self.stopCapture()
                        self.level = 0
                        self.emit()
                    } else if !self.state.hasSignal || !self.state.finalText.isEmpty {
                        self.complete(id,result:.success(self.state.finalText))
                    } else {
                        self.complete(id,result:.failure(LocalError("语音识别失败："+error.localizedDescription)))
                    }
                }
            }
        }
        audio.prepare()
        try audio.start()
        observers.append(NotificationCenter.default.addObserver(forName:AVAudioSession.interruptionNotification,object:session,queue:.main) { [weak self] notification in
            guard let kind = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  kind == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in self?.cancel(id,reason:.audioInterruption) }
        })
        recordingLimit = Task { [weak self] in
            try? await Task.sleep(nanoseconds:60_000_000_000)
            guard !Task.isCancelled, let self, self.state.owns(id) else { return }
            self.finish()
        }
        emit()
    }

    private func receiveMeter(_ id: UUID, rms: Double, duration: Double) {
        guard state.audio(id,rms:rms,duration:duration) else { return }
        let decibels = 20*log10(max(rms,0.0000001))
        level = state.phase == .recording ? max(0,min(1,(decibels+60)/45)) : 0
        let now = Date.timeIntervalSinceReferenceDate
        if now-lastMeterUpdate >= 0.05 { lastMeterUpdate = now; emit() }
    }

    private func emit() { update?(Update(phase:state.phase,transcript:state.transcript,level:level)) }

    private func stopCapture() {
        engine?.stop()
        if tapInstalled { engine?.inputNode.removeTap(onBus:0); tapInstalled = false }
    }

    private func complete(_ id: UUID, result: Result<String,Error>, cancelledBy reason: CancellationReason? = nil) {
        guard state.end(id) else { return }
        authorizing?.cancel(); authorizing = nil
        timeout?.cancel(); timeout = nil
        recordingLimit?.cancel(); recordingLimit = nil
        stopCapture()
        request?.endAudio()
        recognition?.cancel()
        recognition = nil; request = nil; engine = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        if let previous = audioSettings {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false,options:.notifyOthersOnDeactivation)
            try? session.setCategory(previous.category,mode:previous.mode,options:previous.options)
            audioSettings = nil
        }
        level = 0
        emit()
        let cancelled = cancellation
        let callback = completion
        completion = nil; update = nil; cancellation = nil
        if let reason { cancelled?(reason) }
        callback?(result)
    }
}
