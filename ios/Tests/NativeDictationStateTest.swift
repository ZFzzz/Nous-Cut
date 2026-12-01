import Foundation

@main
struct NativeDictationStateTest {
    static func main() {
        var state = NativeDictationState()
        let bridgeSession = UUID()
        let permission = state.begin(id:bridgeSession)!
        precondition(permission == bridgeSession)
        precondition(state.begin() == nil)
        precondition(state.finish(permission) == .cancelPermission)
        precondition(!state.permissionGranted(permission))
        precondition(state.end(permission))
        precondition(!state.permissionGranted(permission))
        precondition(!state.recognize(permission,text:"迟到结果"))

        let silent = state.begin()!
        precondition(state.permissionGranted(silent))
        precondition(state.audio(silent,rms:0,duration:2))
        precondition(state.recognize(silent,text:"静音中的无效识别"))
        precondition(state.finish(silent) == .recognize)
        precondition(state.finalText.isEmpty)
        precondition(state.begin() == nil)
        precondition(state.end(silent))

        let spoken = state.begin()!
        precondition(state.permissionGranted(spoken))
        precondition(state.audio(spoken,rms:0.03,duration:0.1))
        precondition(state.recognize(spoken,text:"初步文字"))
        precondition(state.finish(spoken) == .recognize)
        precondition(state.finish(spoken) == .none)
        precondition(state.recognize(spoken,text:"  最终文字  "))
        precondition(state.finalText == "最终文字")
        precondition(state.end(spoken))
        precondition(!state.end(spoken))

        let cancelled = state.begin()!
        precondition(state.permissionGranted(cancelled))
        precondition(state.audio(cancelled,rms:0.1,duration:1))
        precondition(state.recognize(cancelled,text:"不要写入"))
        precondition(state.end(cancelled))
        let next = state.begin()!
        precondition(!state.recognize(cancelled,text:"旧会话晚到结果"))
        precondition(!state.audio(cancelled,rms:1,duration:1))
        precondition(!state.permissionGranted(cancelled))
        precondition(state.transcript.isEmpty)
        precondition(!state.hasSignal)
        precondition(state.phase == .authorizing)
        precondition(state.end(next))
        print("NativeDictationState passed permission release, silence, final text, busy and stale callback regressions")
    }
}
