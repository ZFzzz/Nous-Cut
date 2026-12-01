import SwiftUI
import UIKit

struct NativeHoldToTalk: UIViewRepresentable {
    let active: Bool
    let processing: Bool
    let begin: () -> Void
    let finish: () -> Void
    let cancel: () -> Void
    let updateCancellation: (Bool) -> Void

    final class HoldButton: UIButton {
        var owner: NativeHoldToTalk?
        private var origin = CGPoint.zero
        private var holding = false
        private var cancellation = false

        override init(frame: CGRect) {
            super.init(frame:frame)
            tintColor = .white
            accessibilityIdentifier = "editor.voice"
            let press = UILongPressGestureRecognizer(target:self,action:#selector(pressed(_:)))
            press.minimumPressDuration = 0.18
            press.allowableMovement = 18
            addGestureRecognizer(press)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        @objc private func pressed(_ gesture: UILongPressGestureRecognizer) {
            guard let owner else { return }
            let point = gesture.location(in:window)
            switch gesture.state {
            case .began:
                guard !owner.processing else { return }
                holding = true
                cancellation = false
                origin = point
                UIImpactFeedbackGenerator(style:.light).impactOccurred()
                owner.begin()
            case .changed:
                guard holding else { return }
                let next = point.y < origin.y-60
                if next != cancellation {
                    cancellation = next
                    UISelectionFeedbackGenerator().selectionChanged()
                    owner.updateCancellation(next)
                }
            case .ended:
                guard holding else { return }
                holding = false
                if cancellation { owner.cancel() } else { owner.finish() }
            case .cancelled,.failed:
                if holding { holding = false; owner.cancel() }
            default: break
            }
        }
        override func accessibilityActivate() -> Bool {
            guard let owner, !owner.processing else { return false }
            if owner.active { owner.finish() } else { owner.begin() }
            return true
        }
    }
    func makeUIView(context: Context) -> HoldButton { HoldButton(frame:.zero) }
    func updateUIView(_ button: HoldButton,context: Context) {
        button.owner = self
        button.setImage(UIImage(systemName:active ? "waveform" : "mic",withConfiguration:UIImage.SymbolConfiguration(pointSize:18,weight:.medium)),for:.normal)
        button.alpha = processing ? 0.45 : 1
        button.accessibilityLabel = L(active ? "结束语音输入" : "长按语音输入")
        button.accessibilityHint = L("长按说话，松开转为文字，上滑取消。辅助功能下点按开始，再点按结束。")
    }
    static func dismantleUIView(_ button: HoldButton,coordinator: ()) {
        button.owner?.cancel()
        button.owner = nil
    }
}

struct NativeRecordingBubble: View {
    @ObservedObject var studio: NativeStudio
    private var title: String {
        if studio.dictationProcessing { return "正在转成文字" }
        if studio.dictationAuthorizing { return "正在请求麦克风权限" }
        return studio.dictationCancelPending ? "松开取消" : "松开转文字 · 上滑取消"
    }
    var body: some View {
        VStack(spacing:13) {
            HStack(spacing:4) {
                ForEach(0..<19,id:\.self) { index in
                    let taper = 1-abs(Double(index)-9)/12
                    Capsule().fill(.white.opacity(studio.dictationCancelPending ? 0.35 : 0.9))
                        .frame(width:3,height:CGFloat(5+studio.dictationLevel*30*taper))
                }
            }.frame(height:38).animation(.easeOut(duration:0.08),value:studio.dictationLevel)
            Text(L(title)).font(StudioTheme.font(12,.semibold)).foregroundStyle(.white)
            if !studio.dictationTranscript.isEmpty && !studio.dictationCancelPending {
                Text(studio.dictationTranscript).font(StudioTheme.font(11)).foregroundStyle(.white.opacity(0.65)).lineLimit(2)
            }
        }.frame(maxWidth:280).padding(.horizontal,20).padding(.vertical,18)
            .background(Color(white:0.12),in:RoundedRectangle(cornerRadius:20))
            .overlay(RoundedRectangle(cornerRadius:20).stroke(.white.opacity(studio.dictationCancelPending ? 0.12 : 0.27),lineWidth:0.7))
            .overlay(alignment:.bottom) { RoundedRectangle(cornerRadius:2).fill(Color(white:0.12)).frame(width:12,height:12).rotationEffect(.degrees(45)).offset(y:5) }
            .shadow(color:.black.opacity(0.5),radius:20,y:8)
            .accessibilityIdentifier("editor.voiceBubble")
    }
}

struct NativePageGestures: UIViewRepresentable {
    var enabled = true
    var dismissKeyboard: () -> Void = {}
    var onBack: (() -> Void)? = nil

    final class Probe: UIView, UIGestureRecognizerDelegate {
        var owner: NativePageGestures?
        private weak var installedWindow: UIWindow?
        private lazy var tap = UITapGestureRecognizer(target:self,action:#selector(tapped))
        private lazy var edge = UIScreenEdgePanGestureRecognizer(target:self,action:#selector(swipedBack(_:)))

        override func didMoveToWindow() {
            super.didMoveToWindow()
            removeGestures()
            installedWindow = window
            tap.cancelsTouchesInView = false
            tap.delegate = self
            edge.edges = .left
            edge.cancelsTouchesInView = false
            edge.delegate = self
            window?.addGestureRecognizer(tap)
            if owner?.onBack != nil { window?.addGestureRecognizer(edge) }
        }
        func removeGestures() {
            installedWindow?.removeGestureRecognizer(tap)
            installedWindow?.removeGestureRecognizer(edge)
        }
        @objc private func tapped() {
            owner?.dismissKeyboard()
            window?.endEditing(true)
        }
        @objc private func swipedBack(_ gesture: UIScreenEdgePanGestureRecognizer) {
            let distance = gesture.translation(in:self)
            if gesture.state == .ended && distance.x > 65 && abs(distance.y) < distance.x*0.6 { owner?.onBack?() }
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,shouldReceive touch: UITouch) -> Bool {
            guard owner?.enabled == true, bounds.contains(touch.location(in:self)) else { return false }
            var view = touch.view
            while let current = view {
                if current is UITextField || current is UITextView { return false }
                view = current.superview
            }
            return true
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
    }
    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.owner = self
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: Probe,context: Context) { view.owner = self }
    static func dismantleUIView(_ view: Probe,coordinator: ()) { view.removeGestures(); view.owner = nil }
}
