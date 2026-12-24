import Foundation
import AlkuCore
import AlkuTheme
import LoomCore
import LoomUI
import LoomUICore
import LoomLinux
import TDClient

/// Where a media message's row is made. Each group of media lives in its own file (MediaVisual, MediaFiles,
/// MediaCards) and answers nil for content it does not draw, so the history falls back to a text bubble.
struct MediaRowContext {
    var showsAvatar: Bool
    var showsName: Bool
    var group: Bool
    var neighbors: BubbleNeighbors
    /// The messages of the album this row draws, for files and songs; empty or one message otherwise.
    var album: [HistoryMessage] = []
}

extension ChatHistoryLibrary {
    func mediaRow(_ message: HistoryMessage, _ context: MediaRowContext) -> (CGFloat, Value)? {
        visualMediaRow(message, context) ?? fileMediaRow(message, context) ?? cardMediaRow(message, context)
    }

    /// Images the media rows name: "media:visual:…", "media:files:…", "media:cards:…" (main.swift sends every
    /// "media" name here through appTheme.generated).
    /// String.durationTransformed on the Mac: "mm:ss", or "h:mm:ss" from an hour.
    static func duration(_ seconds: Int) -> String {
        let h = seconds / 3600, m = (seconds / 60) % 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    /// The media viewer's pictures ("media:viewer:…", MediaViewer.image).
    public static var viewerImages: ((String) -> LoomCGImage?)?

    func mediaImage(_ name: String) -> LoomCGImage? {
        if name.hasPrefix("media:gifts:") { return gifts?.art.image(String(name.dropFirst(12))) }
        if name.hasPrefix("media:visual:") { return visualImage(name) }
        if name.hasPrefix("media:viewer:") { return Self.viewerImages?(name) }
        if name.hasPrefix("media:files:") { return fileImage(name) }
        if name.hasPrefix("media:cards:") { return cardImage(name) }
        if name.hasPrefix("media:quote:") { return quoteImage(name) }
        if name.hasPrefix("media:look:") { return lookImage(name) }
        return nil
    }
}

/// The time in a bubble's bottom right corner and what stands around it: a channel post's views and signature, the
/// message's effect, the checks or the failed mark.
struct BubbleStamp {
    var message: HistoryMessage
    var time: HostTexts.Shaped
    var right: ChatHistoryLibrary.RightFrames
    var channel: ChatHistoryLibrary.ChannelStamp?
    var effect: TDObject?
}

extension ChatHistoryLibrary {
    func bubbleStamp(_ message: HistoryMessage) -> BubbleStamp {
        let incoming = message.isIncoming, listed = message.listed == true
        let gray = palette[listed ? "grayText" : incoming ? "grayTextBubble_incoming" : "grayTextBubble_outgoing"]
        let time = texts.shape("t\(message.chatId):\(message.id)", [TextPiece(stampText(message), listed ? LoomShapedFont.systemFont(ofSize: 12) : timeFont, gray)], maxWidth: 1000)
        let read = message.delivery == .sent && message.id <= readOutbox(message.chatId)
        let delivers = message.showsDelivery && (listed || !incoming)
        let channel = channelStamp(message, incoming: incoming)
        // The emoji of the message's effect stands before the time, 14 wide (ChatCompactRowGeometry.rightFrames).
        let effect = message.effectId.flatMap { effects?.effect($0) }
        if let effect { effects?.shown(message, effect) }
        let right = rightFrames(dateWidth: time.size.width, dateHeight: time.size.height, incoming: !delivers,
                                state: delivers && message.delivery != .failed, read: read, lead: pinLead(message) + (channel?.lead ?? 0) + (effect == nil ? 0 : 16), listed: listed)
        return BubbleStamp(message: message, time: time, right: right, channel: channel, effect: effect)
    }

    /// The stamp's pieces with its corner at a point of the row, the time first. `state` false leaves the checks out, for a row
    /// with fields of its own for them.
    func placeStamp(_ stamp: BubbleStamp, _ origin: CGPoint, state: Bool = true) -> (parts: [Value], marks: [Value]) {
        let message = stamp.message, right = stamp.right
        func part(_ key: String, _ text: HostTexts.Shaped, _ x: CGFloat, _ y: CGFloat) -> Value {
            .record(["k": .string(key), "s": text.spans, "x": .num(x), "y": .num(y), "f": .record([:])])
        }
        func mark(_ name: String, _ frame: CGRect) -> Value {
            .record(["n": .string(name), "x": .num(origin.x + frame.minX), "y": .num(origin.y + frame.minY), "w": .num(frame.width), "h": .num(frame.height)])
        }
        var parts = [part("time", stamp.time, origin.x + right.date.minX, origin.y + right.date.minY)], marks = pinMark(message, x: origin.x, y: origin.y, overlay: false)
        let pin = pinLead(message)
        if let channel = stamp.channel {
            for (key, value) in zip(["views", "signature"], channel.parts(x: origin.x + pin, y: origin.y)) {
                guard case var .record(fields) = value else { continue }
                fields["k"] = .string(key)
                fields["f"] = .record([:])
                parts.append(.record(fields))
            }
            marks += channel.marks(x: origin.x + pin, y: origin.y)
        }
        if let effect = stamp.effect {
            let ink = palette[message.isIncoming ? "textBubble_incoming" : "textBubble_outgoing"]
            let emoji = texts.shape("ef\(message.chatId):\(message.id)", [TextPiece(effect.string("emoji") ?? "✨", LoomShapedFont.systemFont(ofSize: 10), ink)], maxWidth: 40)
            let slot = CGRect(x: origin.x + pin + (stamp.channel?.lead ?? 0) + 1, y: origin.y + 2, width: 14, height: 14)
            parts.append(part("effect", emoji, slot.midX - emoji.size.width / 2, slot.midY - emoji.size.height / 2))
            pendingHits.append(HistoryHit(rect: slot.insetBy(dx: -2, dy: -2), target: "effect:\(message.chatId):\(message.id)"))
        }
        if message.delivery == .failed {
            pendingHits.append(HistoryHit(rect: CGRect(x: origin.x, y: origin.y - 4, width: right.width + 20, height: 24), target: "failed:\(message.chatId):\(message.id)"))
            marks.append(mark("icon.bubbleFailed", CGRect(x: right.width + 2, y: 2, width: 12, height: 12)))
        }
        if state {
            if let frame = right.state { marks.append(mark(message.delivery == .pending ? "icon.bubbleSending" : "icon.bubbleSent", frame)) }
            if let frame = right.read { marks.append(mark("icon.bubbleRead", frame)) }
        }
        return (parts, marks)
    }

    /// A message's text (or its caption, put into `text`) with its entities, and AlkuGram's edit history under it
    /// (ChatCompactAlkuGram.alkuGramApplyEditHistory): earlier texts, newest first, grey, struck through, in
    /// max(11, floor(13 × 0.88)) points.
    func messageBody(_ message: HistoryMessage, incoming: Bool, maxWidth: CGFloat) -> HostTexts.Shaped {
        let gray = palette[incoming ? "grayTextBubble_incoming" : "grayTextBubble_outgoing"]
        let styled = messageText(message, incoming: incoming, font: bodyFont)
        var pieces = styled.pieces(message.text, entities: MessageText.entities(message, shown: message.text),
                                   revealed: revealedSpoilers.contains("\(message.chatId):\(message.id)"))
        // AlkuGram's edit history: earlier texts under the message, grey, struck through, in max(11, floor(13 × 0.88)) points.
        if !message.edits.isEmpty {
            pieces = EditHistory.apply(pieces, message: message, isBot: isFromBot(message), font: bodyFont, historyFont: historyFont, limit: Self.maxEditVersions,
                                       gray: gray, accent: palette[incoming ? "linkBubble_incoming" : "linkBubble_outgoing"])
        }
        return texts.shape("m\(message.chatId):\(message.id)", pieces, maxWidth: maxWidth)
    }

    /// The sender's photo in the row's left column.
    func avatarFace(_ message: HistoryMessage, y: CGFloat) -> Value {
        .record(["n": .string(senderAvatar(message)), "p": .num(Double(message.senderId)), "x": .num(avatarX), "y": .num(y),
                 "w": .num(36), "h": .num(36), "bw": .num(0), "bc": .null])
    }

    /// A fact check's record at a point of the row, with its clicks.
    func placeFactCheck(_ check: FactCheckBlock, _ message: HistoryMessage, _ origin: CGPoint) -> Value {
        pendingHits.append(HistoryHit(rect: check.what.offsetBy(dx: origin.x, dy: origin.y), target: "factcheck:what:\(message.chatId):\(message.id)"))
        pendingHits += check.reveal.map { HistoryHit(rect: $0.offsetBy(dx: origin.x, dy: origin.y), target: "factcheck:reveal:\(message.chatId):\(message.id)") }
        return check.record(origin)
    }
}
