import AlkuCore
import Foundation
import LoomPlatform
import TDClient

/// What the pointer does to a recording (ChatInputView+Recording): hold the button and a recording starts; let go over
/// the circle and it is sent, elsewhere and it is thrown away; go up and it locks. A short click switches between voice
/// and round messages. Once locked, a click on the circle sends and one outside asks before it throws away.
public final class RecordingPointer {
    let ui: RecordingUI
    private var controller: RecordingController { ui.controller }
    /// How long the button is held before it records.
    public static let hold = 0.2
    /// Starts a recording: the host asks whether it may (`RecordingRules`) and calls `controller.start`.
    public var onStart: (() -> Void)?
    public var onSend: (() -> Void)?
    /// A click outside of a locked recording: ask, then throw away.
    public var onDiscard: (() -> Void)?
    public var onToggle: (() -> Void)?

    private var pressed: CGPoint?
    private var timer: Timer?
    /// This press has started a recording, so letting go ends it.
    private var held = false

    public init(ui: RecordingUI) { self.ui = ui }
    deinit { timer?.invalidate() }

    /// `onButton`: the composer's button is under the pointer. True takes the event from the window.
    public func down(at point: CGPoint, onButton: Bool) -> Bool {
        if controller.isActive {
            if ui.sends(at: point) { onSend?(); pressed = point; return true }
            if ui.controls(at: point) { return false }
            onDiscard?()
            pressed = point
            return true
        }
        guard onButton else { return false }
        pressed = point
        held = false
        timer?.invalidate()
        let timer = Timer.after(Self.hold) { [weak self] _ in self?.fire() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        return true
    }

    private func fire() {
        timer = nil
        guard pressed != nil, !controller.isActive else { return }
        held = true
        onStart?()
    }

    public func dragged(to point: CGPoint) -> Bool {
        guard let pressed else { return false }
        if held { ui.moved(to: point, from: pressed) }
        return true
    }

    public func up(at point: CGPoint) -> Bool {
        guard let start = pressed else { return false }
        pressed = nil
        if let timer {
            timer.invalidate()
            self.timer = nil
            onToggle?()
            return true
        }
        guard held else { return true }
        held = false
        guard controller.isActive, !controller.locked else { return true }
        ui.moved(to: point, from: start)
        if controller.locked { return true }
        if ui.pointerInside { onSend?() } else { controller.cancel() }
        return true
    }

    /// The press is over without a release (the window lost the pointer, another chat came).
    public func reset() {
        timer?.invalidate()
        timer = nil
        pressed = nil
        held = false
    }
}

/// Whether voice and round messages may be sent to a chat, and what to say when not.
public enum RecordingRules {
    /// The text for the user, nil when the recording may start. `privacy`: the other person takes no such messages.
    public static func refusal(_ kind: RecordingController.Kind, chat: ChatSummary, status: TDObject?, privacy: Bool, slowMode: Double = 0, strings: Strings) -> String? {
        if privacy { return strings("Chat.SendVoice.PrivacyError").replacingOccurrences(of: "%@", with: chat.title) }
        let type = chat.raw.object("type")
        guard type?.type == "chatTypeSupergroup" || type?.type == "chatTypeBasicGroup", type?.bool("is_channel") != true else { return nil }
        if status?.type == "chatMemberStatusCreator" || status?.type == "chatMemberStatusAdministrator" { return nil }
        let right = kind == .voice ? "can_send_voice_notes" : "can_send_video_notes", name = kind == .voice ? "SendVoice" : "SendInstantVideo"
        if status?.type == "chatMemberStatusRestricted", status?.object("permissions")?.fields[right] as? Bool == false {
            return strings("Channel.Persmission.Denied.\(name).Forever")
        }
        if chat.raw.object("permissions")?.fields[right] as? Bool == false { return strings("Channel.Persmission.Denied.\(name).DefaultRestrictedText") }
        // Seconds until slow mode lets the next message through.
        if slowMode > 0 { return strings("ChatSend.Failure.SlowModeWait").replacingOccurrences(of: "%1$@", with: ChatSendFailure.clock(Int(slowMode.rounded(.up)))) }
        return nil
    }
}

/// Holds the circle's document over the window. Only its round buttons take clicks: the circle's empty frame reaches
/// over the bar's end, and its clicks are RecordingPointer's.
public final class RecordingOverlayHost: LoomCoreView {
    private let content: LoomCoreView
    private unowned let ui: RecordingUI

    public init(_ content: LoomCoreView, ui: RecordingUI) {
        self.content = content
        self.ui = ui
        super.init(frame: .zero)
        addSubview(content)
    }

    public required init?(coder: NSCoder) { nil }

    public override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        content.frame = CGRect(origin: .zero, size: newSize)
    }

    public override func hitTest(_ point: CGPoint) -> LoomCoreView? { ui.onRound(point) ? super.hitTest(point) : nil }
}
