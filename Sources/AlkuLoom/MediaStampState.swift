import AlkuCore
import AlkuTheme
import Foundation
import LoomCore

/// The state of an outgoing message on a stamp over its picture, sticker or map: the clock, one or two checks, or the
/// failed mark, in white (chatReadMarkOverlayBubble1 and 2, chatSendingOverlay).
struct StampState {
    /// How much wider the stamp is with it.
    var width: CGFloat = 0
    fileprivate var icons: [(name: String, frame: CGRect)] = []

    /// The marks for a stamp whose time ends at `x`, 18 tall from `y`. `ink`: in this colour instead of white.
    func marks(x: CGFloat, y: CGFloat, ink: RGBA? = nil) -> [Value] {
        icons.map { .record(["n": .string(ink == nil || $0.name == "icon.bubbleFailed" ? $0.name : "\($0.name)@\(ink!.hex)"), "x": .num(x + $0.frame.minX), "y": .num(y + $0.frame.minY), "w": .num($0.frame.width), "h": .num($0.frame.height)]) }
    }
}

extension ChatHistoryLibrary {
    func stampState(_ message: HistoryMessage) -> StampState {
        guard !message.isIncoming else { return StampState() }
        func icon(_ name: String, _ x: CGFloat) -> (String, CGRect) { (name, CGRect(x: x, y: 3, width: 12, height: 12)) }
        switch message.delivery {
        case .pending: return StampState(width: 14, icons: [icon("icon.overlaySending", 2)])
        case .failed: return StampState(width: 15, icons: [icon("icon.bubbleFailed", 3)])
        default:
            // The second check 4 to the right of the first (rightFrames).
            let read = message.id <= (account.store.chats[message.chatId]?.lastReadOutboxId ?? 0)
            return StampState(width: read ? 18 : 14, icons: [icon("icon.overlaySent", 2)] + (read ? [icon("icon.overlayRead", 6)] : []))
        }
    }

    /// A pinned message's pin, 11 points and 2 in: how much further right all else of the stamp stands.
    func pinLead(_ message: HistoryMessage) -> CGFloat { message.pinned == true ? 13 : 0 }

    /// The pin at the start of a stamp 16 tall (ChatCompactMediaItem.pin). `overlay`: over a picture or the wallpaper, in white.
    func pinMark(_ message: HistoryMessage, x: CGFloat, y: CGFloat, overlay: Bool, ink: RGBA? = nil) -> [Value] {
        guard message.pinned == true else { return [] }
        let name = overlay ? "icon.bubblePinOverlay" + (ink.map { "@" + $0.hex } ?? "") : message.isIncoming ? "icon.bubblePinIn" : "icon.bubblePinOut"
        return [.record(["n": .string(name), "x": .num(x + 2), "y": .num(y + 2), "w": .num(11), "h": .num(11)])]
    }

    /// How far what has no bubble stands from the chat's side: a bubble's 13 and the 6 its tail takes (ChatCompactStickerGeometry).
    static let freeInset: CGFloat = 19

    /// The stamp of a message without a bubble: a pill 16 tall with its left or right end given, all in the service text's
    /// colour (chatReadMarkServiceOverlayBubble1), which is dark on a light plain background.
    func freePill(_ message: HistoryMessage, _ time: HostTexts.Shaped, left: CGFloat? = nil, right: CGFloat = 0, y: CGFloat, hit: Bool) -> (pill: Value, frame: CGRect) {
        let state = stampState(message), lead = pinLead(message), h: CGFloat = 16
        let w = lead + time.size.width + state.width + 12
        let frame = CGRect(x: left ?? right - w, y: y, width: w, height: h)
        if hit { stampHit(message, frame) }
        return (.record([
            "x": .num(0), "y": .num(0), "w": .num(w), "h": .num(h), "r": .num(h / 2), "c": .string(visualPillColor), "blur": .bool(false),
            "ww": .num(w), "wh": .num(h), "ox": .num(frame.minX), "oy": .num(y), "id": .string("pill\(message.id)"),
            "parts": .list([.record(["s": time.spans, "x": .num(6 + lead), "y": .num((h - time.size.height) / 2)])]),
            "marks": .list(pinMark(message, x: 2, y: 0, overlay: true, ink: serviceText) + state.marks(x: 6 + lead + time.size.width, y: -1, ink: serviceText)),
        ]), frame)
    }

    /// A click on a failed message's stamp asks to resend it. Goes before the picture's own click.
    func stampHit(_ message: HistoryMessage, _ stamp: CGRect) {
        guard !message.isIncoming, message.delivery == .failed else { return }
        pendingHits.insert(HistoryHit(rect: stamp.insetBy(dx: -4, dy: -4), target: "failed:\(message.chatId):\(message.id)"), at: 0)
    }
}
