import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// A video message that plays with its sound goes on in a corner of the window when its row is not wholly in sight, or
/// another chat or page is open (InstantVideoPIP). A click pauses it, a drag moves it to another corner, and one over the
/// window's side ends it.
func installRoundPip(_ app: AppContext, voice: VoicePlayback) {
    let view = makeView("alkugram.roundpip"), layer = FloatingHost(view) { CGRect(origin: .zero, size: $0) }
    view.hostedLayers = { mediaPlayback.hostedLayer($0) }
    layer.isHidden = true
    app.shell.overlays += [layer]
    var place = RoundPipPlace(), at = CGPoint.zero, shown = false, turn = 0
    var drag: (pointer: CGPoint, from: CGPoint, moved: Bool, opacity: CGFloat)?

    func move(_ point: CGPoint, animated: Bool, opacity: CGFloat = 1) {
        at = point
        view.runtime.set("moving", .bool(animated))
        view.runtime.set("x", .double(Double(point.x)))
        view.runtime.set("y", .double(Double(point.y)))
        view.runtime.set("opacity", .double(Double(opacity)))
        LoomTransaction.flush()
    }
    func note() -> HistoryMessage? {
        guard let track = voice.track, voice.status != .loading,
              let message = app.account.history.messages(track.chatId).first(where: { $0.id == track.messageId }), message.contentType == "messageVideoNote" else { return nil }
        return message
    }
    /// shouldShow(for:in:): its row is not wholly in sight; one with its transcription open counts as out of sight.
    func isOutOfSight(_ message: HistoryMessage) -> Bool {
        guard app.shell.detail == nil, app.history.chatId == message.chatId, let viewport = historyViewport(),
              let row = viewport.messageFrames().first(where: { $0.id == message.id }) else { return true }
        // (A one-time video stays covered in its row; the Mac plays it in a viewer of its own.)
        if message.isOnce || app.history.transcriptions?.isOpen(message) == true { return true }
        return row.minY < viewport.top - 1 || row.maxY > viewport.height - viewport.bottom + 1
    }
    func hide() {
        guard shown else { return }
        shown = false
        drag = nil
        turn += 1
        let own = turn
        move(place.outside(of: app.shell.bounds.size), animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard own == turn else { return }
            layer.isHidden = true
            view.runtime.set("player", .string(""))
        }
    }
    func update() {
        guard let message = note(), let player = app.history.roundPlayer(message), isOutOfSight(message) else { hide(); return }
        view.runtime.set("player", .string(player))
        view.runtime.set("ring", .double(voice.progress))
        view.runtime.set("paused", .bool(!voice.isPlaying))
        guard !shown else { return }
        shown = true
        turn += 1
        if layer.isHidden {
            layer.isHidden = false
            layer.frame = app.shell.bounds
            layer.relayout()
            move(place.outside(of: app.shell.bounds.size), animated: false)
        }
        move(place.point(in: app.shell.bounds.size), animated: true)
        print("alkugram: round video in the corner")
    }

    let changed = voice.onChange
    voice.onChange = { changed?(); update() }
    let scrolled = historyView.onScroll
    historyView.onScroll = { element in scrolled?(element); if voice.track != nil { update() } }
    app.onChatLayout { if voice.track != nil { update() } }
    let sized = app.shell.onChatSize
    app.shell.onChatSize = { sized?($0); if shown, drag == nil { move(place.point(in: app.shell.bounds.size), animated: false) } }

    let before = app.window.onDivider
    app.window.onDivider = { event in
        let point = app.shell.convert(event.locationInWindow, from: nil), size = app.shell.bounds.size
        switch event.type {
        case .leftMouseDown where shown && !app.modals.isOpen && hypot(point.x - at.x - 100, point.y - at.y - 100) <= 100:
            drag = (point, at, false, 1)
            return true
        case .leftMouseDragged:
            guard var held = drag else { break }
            let next = CGPoint(x: held.from.x + point.x - held.pointer.x, y: held.from.y + point.y - held.pointer.y)
            held.moved = held.moved || next != held.from
            held.opacity = RoundPipPlace.opacity(x: next.x, in: size.width)
            drag = held
            move(next, animated: false, opacity: held.opacity)
            return true
        case .leftMouseUp:
            guard let held = drag else { break }
            drag = nil
            if !held.moved { voice.togglePause(); return true }
            if held.opacity < 0.5 { voice.stop(); return true }
            place = .nearest(to: at, in: size)
            move(place.point(in: size), animated: true)
            return true
        default: break
        }
        return before?(event) ?? false
    }
}
