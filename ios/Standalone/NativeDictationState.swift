import Foundation

// The session token is checked after every permission wait and audio callback.
// This type also runs without iOS frameworks in the focused state regression.
struct NativeDictationState {
    enum Phase { case idle, authorizing, recording, finishing }
    enum FinishAction { case none, cancelPermission, recognize }
    private(set) var phase = Phase.idle
    private(set) var token: UUID?
    private(set) var transcript = ""
    private(set) var signalDuration: Double = 0
    var hasSignal: Bool { signalDuration >= 0.04 }
    var finalText: String { hasSignal ? transcript.trimmingCharacters(in:.whitespacesAndNewlines) : "" }

    mutating func begin(id: UUID = UUID()) -> UUID? {
        guard phase == .idle else { return nil }
        token = id
        transcript = ""
        signalDuration = 0
        phase = .authorizing
        return id
    }

    func owns(_ id: UUID) -> Bool { token == id && phase != .idle }

    mutating func permissionGranted(_ id: UUID) -> Bool {
        guard owns(id), phase == .authorizing else { return false }
        phase = .recording
        return true
    }

    mutating func finish(_ id: UUID) -> FinishAction {
        guard owns(id) else { return .none }
        let action: FinishAction
        switch phase {
        case .authorizing: action = .cancelPermission
        case .recording: action = .recognize
        case .idle, .finishing: return .none
        }
        phase = .finishing
        return action
    }

    mutating func audio(_ id: UUID, rms: Double, duration: Double) -> Bool {
        guard owns(id), phase == .recording || phase == .finishing else { return false }
        if rms.isFinite, duration.isFinite, rms > 0.001, duration > 0 { signalDuration += duration }
        return true
    }

    mutating func recognize(_ id: UUID, text: String) -> Bool {
        guard owns(id), phase == .recording || phase == .finishing else { return false }
        transcript = text
        return true
    }

    mutating func end(_ id: UUID) -> Bool {
        guard owns(id) else { return false }
        token = nil
        phase = .idle
        transcript = ""
        signalDuration = 0
        return true
    }
}
