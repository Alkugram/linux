import AlkuCalls
import Foundation
import LoomCore
import LoomUI
import LoomUICore

/// The group call window's animated icons (GroupCallToolbarLayers.swift): one of the Mac's .tgs at a time, resting on
/// its first or last frame or played once to the end, all in white when `white`.
final class GroupCallIconLayer: LoomHostedLayer {
    enum Step: Equatable { case first(String), last(String), play(String) }

    let layer = LoomCALayer()
    private let inner = LoomCALayer()
    private let inset: CGFloat
    private let white: Bool
    private var size = CGSize.zero, scale: CGFloat = 2
    private var name = ""
    private var source: FrameSource?
    private var started: CFTimeInterval?
    private var shown = -1
    private var after: (() -> Void)?
    var onFrame: (() -> Void)?

    init(inset: CGFloat = 0, white: Bool = false) {
        self.inset = inset
        self.white = white
        inner.contentsGravity = .resizeAspect
        layer.addSublayer(inner)
    }

    deinit { MediaClock.shared.remove(self) }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        guard size != self.size || scale != self.scale else { return }
        self.size = size
        self.scale = scale
        inner.frame = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
        inner.contentsScale = scale
        if shown >= 0 { render(shown) }
    }

    /// `after` runs when a played one has reached its end.
    func show(_ step: Step, after: (() -> Void)? = nil) {
        let next: String
        switch step { case let .first(n), let .last(n), let .play(n): next = n }
        if next != name || source == nil {
            guard let path = AuthAnimationLayer.path(next), let source = FrameSource(path: path), source.frames > 0 else { return }
            name = next
            self.source = source
        }
        guard let source else { return }
        self.after = after
        MediaClock.shared.remove(self)
        started = nil
        switch step {
        case .first: render(0)
        case .last: render(source.frames - 1)
        case .play:
            started = MediaClock.now()
            render(0)
            MediaClock.shared.add(self) { [weak self] now in self?.tick(now) }
        }
    }

    private func tick(_ now: CFTimeInterval) {
        guard let source, let started else { MediaClock.shared.remove(self); return }
        let frame = min(source.frames - 1, Int((now - started) * source.fps))
        if frame != shown { render(frame) }
        guard frame == source.frames - 1 else { return }
        MediaClock.shared.remove(self)
        self.started = nil
        let after = after
        self.after = nil
        after?()
    }

    private func render(_ frame: Int) {
        shown = frame
        let box = inner.bounds.size
        guard let source, box.width > 0 else { return }
        let (w, h) = source.pixelSize(for: box, scale: scale, fill: false)
        var pixels = source.render(frame: frame, width: w, height: h)
        if white { for i in stride(from: 0, to: pixels.count - 3, by: 4) { pixels[i] = pixels[i + 3]; pixels[i + 1] = pixels[i + 3]; pixels[i + 2] = pixels[i + 3] } }
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        inner.contents = LoomCGImage.bgra(pixels, width: w, height: h)
        LoomCATransaction.commit()
        onFrame?()
    }
}

/// Which animation the round button shows (GroupCallSpeakAnimation.swift).
struct GroupCallSpeakIcon: Equatable {
    var scheduled = false, reminds = false
    var canManage = false
    var isMuted = true
    /// The user may not speak: the button raises their hand.
    var raisesHand = false
    var isStream = false, isFullScreen = false

    var initial: GroupCallIconLayer.Step {
        if isStream, !scheduled { return .last(isFullScreen ? "group_call_maxmin" : "group_call_minmax") }
        if scheduled {
            return canManage ? .first("voice_chat_start_chat_to_mute") : .last(reminds ? "voice_chat_cancel_reminder" : "voice_chat_set_reminder")
        }
        if raisesHand { return .last("voice_chat_hand_off") }
        return .last(isMuted ? "voice_chat_mute" : "voice_chat_unmute")
    }

    func change(from old: GroupCallSpeakIcon) -> GroupCallIconLayer.Step? {
        guard self != old else { return nil }
        if isStream, !scheduled { return .play(isFullScreen ? "group_call_maxmin" : "group_call_minmax") }
        if scheduled != old.scheduled {
            guard !scheduled else { return initial }
            if canManage { return .play("voice_chat_start_chat_to_mute") }
            return .play((old.reminds ? "voice_chat_cancel_reminder_to_" : "voice_chat_set_reminder_to_") + (raisesHand ? "raise_hand" : "mute"))
        }
        if scheduled { return reminds != old.reminds ? .play(reminds ? "voice_chat_cancel_reminder" : "voice_chat_set_reminder") : nil }
        if raisesHand != old.raisesHand {
            return .play(raisesHand ? (old.isMuted ? "voice_chat_hand_on_muted" : "voice_chat_hand_on_unmuted") : "voice_chat_hand_off")
        }
        return isMuted != old.isMuted ? .play(isMuted ? "voice_chat_mute" : "voice_chat_unmute") : nil
    }
}

/// The still picture beside the names of who speaks.
final class GroupCallStillLayer: LoomHostedLayer {
    let layer = LoomCALayer()
    private let picture = LoomCALayer()
    init(_ image: LoomCGImage?) {
        picture.contents = image
        picture.contentsGravity = .resizeAspect
        layer.addSublayer(picture)
    }
    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        picture.contentsScale = scale
        picture.frame = CGRect(x: (size.width - 16) / 2, y: (size.height - 16) / 2, width: 16, height: 16)
    }
}
