import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import LoomLinux
import TDClient

/// The colours of a reply's or a quote's bar (PeerNameColors.Colors): one tone, or two and three as dashes.
struct BarTones: Equatable {
    var main: RGBA
    var secondary: RGBA?
    var tertiary: RGBA?

    /// A block in these colours: a faint box, 4 round, with the bar inside at its left.
    func box(_ frame: CGRect) -> Value {
        .record(["x": .num(frame.minX), "y": .num(frame.minY), "w": .num(frame.width), "h": .num(frame.height), "r": .num(4), "c": .string(main.withAlpha(0.1).hex),
                 "bi": .string("media:look:bar:\(Int(frame.height)):" + signature), "bw": .num(3), "bh": .num(frame.height), "bx": .num(0), "by": .num(0)])
    }

    var signature: String { [main, secondary, tertiary].compactMap { $0?.hex }.joined(separator: "-") }

    /// drawBlockQuoteLine (LoomNative/BlockQuoteLine.swift): the dashes' forms, from the bar's top. A second tone at a
    /// fifth of its strength means one colour: a faint bar with full dashes; else a full bar with dashes in the others.
    struct Dashes: Equatable {
        var base: RGBA
        var runs: [(color: RGBA, offset: CGFloat)] = []
        var height: CGFloat = 0

        static func == (a: Dashes, b: Dashes) -> Bool {
            a.base == b.base && a.height == b.height && a.runs.map(\.offset) == b.runs.map(\.offset) && a.runs.map(\.color) == b.runs.map(\.color)
        }
    }

    static let step: CGFloat = 18

    var dashes: Dashes {
        guard let secondary else { return Dashes(base: main) }
        let mono = abs(secondary.a - 0.2) < 0.01
        let height: CGFloat = tertiary == nil ? 9 : 6
        let offset: CGFloat = tertiary == nil ? (mono ? -4 : 5) : (mono ? -2 : 0)
        var dashes = Dashes(base: mono ? main.withAlpha(0.2 * main.a) : main, height: height)
        dashes.runs.append((mono ? main : secondary, offset))
        if let tertiary { dashes.runs.append((mono ? main.withAlpha(0.4) : tertiary, offset + height)) }
        return dashes
    }

    /// The bar drawn at `rect`'s left edge, 3 wide; the caller clips the corners.
    func draw(_ rect: CGRect, in context: LoomCGContext) {
        let bar = CGRect(x: rect.minX, y: rect.minY, width: 3, height: rect.height)
        let dashes = self.dashes
        context.saveGState()
        context.clip(to: bar)
        context.setFillColor(dashes.base.loom)
        context.fill(bar)
        for run in dashes.runs {
            context.setFillColor(run.color.loom)
            var y = bar.minY + run.offset
            while y < bar.maxY {
                context.move(to: CGPoint(x: bar.minX, y: y + 3))
                context.addLine(to: CGPoint(x: bar.maxX, y: y))
                context.addLine(to: CGPoint(x: bar.maxX, y: y + dashes.height))
                context.addLine(to: CGPoint(x: bar.minX, y: y + dashes.height + 3))
                context.closePath()
                context.fillPath()
                y += Self.step
            }
        }
        context.restoreGState()
    }
}

/// The block of the message a message replies to (ReplyModel, ChatCompactReply): its author and first line beside a
/// 3-point bar, after a 30-point picture of the message when it has one.
extension ChatHistoryLibrary {
    struct Reply {
        var name: HostTexts.Shaped
        var text: HostTexts.Shaped
        var width: CGFloat
        var tones: BarTones
        /// The replied message's picture, 30 × 30 at (8, 4), and the 36 points it moves the text by.
        var image: String?
        /// Its author's emoji behind it, and their collectible (ReplyPattern.swift).
        var marks: (pattern: Int64?, gift: Int64?) = (nil, nil)
        /// The block over a summary (MessageSummaries.swift).
        var isSummary = false
        var inset: CGFloat { image == nil ? 0 : 36 }
        var main: RGBA { tones.main }

        static let height: CGFloat = 38
        /// `ChatCompactReply.contentInset`: how much lower the content under it is.
        static let contentInset: CGFloat = 38 + 7 + 1

        /// `ChatCompactReply.place`: the block's top in the row, under a header `headerHeight` tall.
        static func top(headerHeight: CGFloat) -> CGFloat { 10 + (headerHeight > 0 ? -2 + headerHeight + 7 : 3) }
    }

    /// A peer's name colours, for its replies and quotes; one tone for the seven basic colours.
    func nameTones(_ peer: Int64) -> BarTones? {
        let raw = account.store.users[peer]?.raw ?? account.store.chats[peer]?.raw
        if let gift = raw?.object("upgraded_gift_colors") { // a collectible chosen as the name's colour
            let tones = AccountColors.numbers(gift, palette.isDark ? "dark_theme_colors" : "light_theme_colors").map { RGBA(hex: UInt32(truncatingIfNeeded: $0) & 0xffffff) }
            if let main = tones.first { return BarTones(main: main, secondary: tones.count > 1 ? tones[1] : nil, tertiary: tones.count > 2 ? tones[2] : nil) }
        }
        guard let accent = raw?.int("accent_color_id") else { return nil }
        if accent >= 0, accent < 7 {
            let names = ["Red", "Orange", "Violet", "Green", "Cyan", "Blue", "LightBlue"]
            return BarTones(main: palette["groupPeerName\(names[Int(accent)])"])
        }
        let tones = AccountColors(account.store).name(Int(accent), dark: palette.isDark).map { RGBA(hex: $0) }
        guard let main = tones.first else { return nil }
        return BarTones(main: main, secondary: tones.count > 1 ? tones[1] : nil, tertiary: tones.count > 2 ? tones[2] : nil)
    }

    /// TelegramChatColors.replyTitle: the author's own colours in an incoming bubble of a coloured theme, else the
    /// theme's one colour.
    func replyTones(author: Int64, incoming: Bool) -> BarTones {
        if incoming, !palette.isMonochrome, let tones = nameTones(author) { return tones }
        return BarTones(main: palette["chatReplyTitleBubble_\(incoming ? "incoming" : "outgoing")"])
    }

    /// ReplyModel.updatedMedia: photos, videos, stickers and pictures sent as files; nothing of a secret message.
    func replyImage(_ original: HistoryMessage, anyFile: Bool = false) -> String? {
        if case .secret? = cover(original) { return nil }
        if original.isLocked || Lockdown.waits(original, account.store) { return nil }
        let content = original.content
        var source: String?
        switch original.contentType {
        case "messagePhoto", "messageVideo", "messageAnimation": source = pictureImage(original)
        case "messageVideoNote": source = content?.object("video_note").flatMap { visualThumbnail($0, key: "\(original.chatId):\(original.id)") }
        case "messageSticker":
            guard let sticker = content?.object("sticker"), sticker.object("format")?.type != "stickerFormatWebm" else { return nil }
            source = visualThumbnail(sticker, key: "\(original.chatId):\(original.id)")
        case "messageDocument":
            guard let document = content?.object("document"), anyFile || document.string("mime_type")?.hasPrefix("image/") == true else { return nil }
            source = visualThumbnail(document, key: "\(original.chatId):\(original.id)")
        default: return nil
        }
        guard let source else { return nil }
        let blurred = content?.bool("has_spoiler") == true
        return Self.thumbnailName(source, blurred: blurred, round: original.contentType == "messageVideoNote")
    }

    /// The name of another picture filling a 30-point square, its corners rounded by 2 (or to a circle).
    static func thumbnailName(_ source: String, blurred: Bool = false, round: Bool = false) -> String {
        "media:look:thumb:\(round ? "o" : "r"):" + (blurred ? "media:cards:blur:" : "") + source
    }

    /// ChatAccessoryModel for a reply: the author in 13 medium and one line of the text in 13, at (8, 2), in a box
    /// 8 + max(name, text) + 6 wide.
    func replyBlock(_ message: HistoryMessage, incoming: Bool, maxWidth: CGFloat, side: Bool = false) -> Reply? {
        if let summary = summaryBlock(message, incoming: incoming, maxWidth: maxWidth) { return summary }
        let foreign = message.repliedElsewhere // mac8-select, with the quotes (ReplyQuotes.swift)
        guard let replyId = message.replyTo ?? foreign?.id else { return nil }
        // In a thread, replies to its first message (the post) show no reply block, as on the Mac.
        if let thread, thread.chatId == message.chatId, thread.rootIds.contains(replyId) { return nil }
        guard let original = foreign ?? account.history.messages(message.chatId).first(where: { $0.id == replyId }).map({ display?($0) ?? $0 }) else {
            let key = "\(message.chatId):\(replyId)"
            if loadsFromServer, replyRequested.insert(key).inserted {
                // A read: fetches the replied message into TDLib's cache; nothing is marked seen.
                account.client.send(TDObject("getMessage", ["chat_id": message.chatId, "message_id": replyId])) { [weak self] result in
                    guard let self, result.type == "message" else { return }
                    self.account.history.insert([result])
                    self.setNeedsUpdate()
                }
            }
            return nil
        }
        let tones = side && !(incoming && !palette.isMonochrome && nameTones(original.senderId) != nil) ? BarTones(main: palette["chatReplyTitle"])
            : replyTones(author: original.senderId, incoming: incoming)
        // ReplyModel: a forwarded message is named after its first author.
        let quote = message.replyQuote, shown = quotedPart(quote, of: original)
        let mark = quote == nil ? 0 : Self.quoteMark
        let author = (quote == nil ? forwardSource(original)?.title : nil) ?? account.store.users[original.senderId]?.name ?? account.store.chats[original.senderId]?.title ?? original.senderName ?? ""
        let image = replyImage(original)
        let avail = max(20, maxWidth - 8 - 6 - mark - (image == nil ? 0 : 36))
        let name = texts.shape("rn\(message.chatId):\(message.id)", [TextPiece(Self.oneLine(author, nameFont, avail), nameFont, tones.main)], maxWidth: 10_000)
        let body = shown.text.isEmpty ? (shown.photo != nil ? strings("Message.Photo", fallback: "Photo") : " ") : shown.text
        let line = Self.oneLine(body.replacingOccurrences(of: "\n", with: " "), bodyFont, avail), whole = body.utf16.count == line.utf16.count
        let pieces = MessageText(palette: palette, incoming: incoming || side, font: bodyFont, copyLabel: "")
            .pieces(line, entities: MessageText.quoted(shown, all: quote != nil, limit: line.utf16.count - (whole ? 0 : 1)))
        let text = texts.shape("rt\(message.chatId):\(message.id)", pieces, maxWidth: 10_000)
        return Reply(name: name, text: text, width: min(maxWidth, max(name.size.width, text.size.width) + 8 + 6 + mark + (image == nil ? 0 : 36)), tones: tones, image: image, marks: replyMarks(author: original.senderId))
    }

    /// The record `DrawnReply` draws, and what a click on it does.
    func placeReply(_ reply: Reply, _ message: HistoryMessage, _ frame: CGRect) -> Value {
        if let target = reply.isSummary ? "summary:\(message.chatId):\(message.id)" : message.replyTarget { pendingHits.append(HistoryHit(rect: frame, target: target)) }
        let x = 8 + reply.inset
        var images: [Value] = []
        func image(_ id: String, _ name: String, _ r: CGRect) {
            images.append(.record(["id": .string(id), "name": .string(name), "x": .num(r.minX), "y": .num(r.minY), "w": .num(r.width), "h": .num(r.height)]))
        }
        var bar: Value = .null
        if reply.tones.secondary == nil { bar = .record(["x": .num(0), "y": .num(0), "w": .num(3), "h": .num(frame.height)]) }
        else { image("bar", "media:look:bar:\(Int(frame.height)):" + reply.tones.signature, CGRect(x: 0, y: 0, width: 3, height: frame.height)) }
        if let name = reply.image { image("thumb", name, CGRect(x: 8, y: 4, width: 30, height: 30)) }
        if !reply.isSummary, let mark = quoteMark(message, in: CGRect(origin: .zero, size: frame.size), color: reply.main) { images.append(mark) }
        func text(_ id: String, _ shaped: HostTexts.Shaped, _ y: CGFloat) -> Value {
            .record(["id": .string(id), "spans": shaped.spans, "lines": .num(1), "x": .num(x), "y": .num(y)])
        }
        var info: Value = .null
        if reply.isSummary {
            pendingHits.insert(HistoryHit(rect: CGRect(x: frame.maxX - 20, y: frame.midY - 8, width: 16, height: 16), target: "cocoon:about"), at: max(0, pendingHits.count - 1))
            info = .record(["name": .string("media:quote:cocoon:\(reply.main.hex)"), "x": .num(frame.width - 20), "y": .num((frame.height - 16) / 2), "w": .num(16), "h": .num(16)])
        }
        return .record([
            "info": info, "infoLabel": reply.isSummary ? .string(strings("VoiceOver.Common.Info", fallback: "Info")) : .null,
            "background": .string(reply.main.withAlpha(0.1).hex), "outer": .string("clear"), "main": .string(reply.main.hex), "radius": .num(4),
            "bar": bar, "images": .list(images), "pattern": .list(reply.marks.pattern.flatMap { emojiMark($0, reply.main) }.map { Self.replyPattern($0, width: frame.width, hasGift: reply.marks.gift != nil) } ?? []),
            "gift": reply.marks.gift.map { .string(CustomEmoji.name($0)) } ?? .null, "loading": .list([]),
            "text": .list([text("header", reply.name, 2), text("message", reply.text, 2 + reply.name.size.height)]),
            "label": .string(strings("Chat.Context.Reply", fallback: "Reply")),
            "x": .num(frame.minX), "y": .num(frame.minY), "w": .num(frame.width), "h": .num(frame.height),
        ])
    }

    /// Images named "media:look:…": a picture's small square, a bar of dashes.
    func lookImage(_ name: String) -> LoomCGImage? {
        if let image = cardImages[name] { return image }
        let parts = name.split(separator: ":", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5 else { return nil }
        var made: LoomCGImage?
        switch parts[2] {
        case "thumb":
            guard let source = image(parts[4]) else { return nil }
            made = Self.squareImage(source, side: Int(30 * scale), radius: Double(scale) * (parts[3] == "o" ? 15 : 2))
        case "cut": // what a reaction's second and third avatars show beside the one before them
            made = Self.cutCircle(scale: scale)
        case "bar":
            let colors = parts[4].split(separator: "-").compactMap { RGBA(String($0)) }
            guard let height = Int(parts[3]), let main = colors.first else { return nil }
            made = Self.barImage(BarTones(main: main, secondary: colors.count > 1 ? colors[1] : nil, tertiary: colors.count > 2 ? colors[2] : nil),
                                 height: height, scale: scale)
        case "plates": // a service message's lines
            made = RGBA(parts[4]).flatMap { Self.platesImage(parts[3].split(separator: ",").compactMap { Double($0) }, color: $0, scale: scale) }
        default: return nil
        }
        if let made { cardImages[name] = made }
        return made
    }

    /// The middle square of a picture, `side` pixels, its corners rounded.
    static func squareImage(_ image: LoomCGImage, side: Int, radius: Double) -> LoomCGImage? {
        guard var pixels = sampled(image, side, side) else { return nil }
        let n = Double(side)
        for y in 0..<side {
            for x in 0..<side {
                let px = Double(x) + 0.5, py = Double(y) + 0.5
                let dx = max(radius - px, px - (n - radius), 0), dy = max(radius - py, py - (n - radius), 0)
                guard dx > 0, dy > 0 else { continue }
                let a = max(0, min(1, radius - hypot(dx, dy) + 0.5))
                let i = (y * side + x) * 4
                for k in 0..<4 { pixels[i + k] = UInt8(Double(pixels[i + k]) * a) }
            }
        }
        return LoomCGImage.bgra(pixels, width: side, height: side)
    }

    static func barImage(_ tones: BarTones, height: Int, scale: Int) -> LoomCGImage? {
        let w = 3 * scale, h = height * scale, s = Double(scale)
        guard let canvas = Canvas(width: w, height: h) else { return nil }
        let dashes = tones.dashes
        canvas.clear(dashes.base.canvas)
        for run in dashes.runs {
            var y = Double(run.offset)
            while y < Double(height) {
                let dash = PathBuilder()
                dash.moveTo(0, (y + 3) * s); dash.lineTo(3 * s, y * s)
                dash.lineTo(3 * s, (y + Double(dashes.height)) * s); dash.lineTo(0, (y + Double(dashes.height) + 3) * s)
                dash.close()
                canvas.fillPath(dash, false, run.color.canvas)
                y += Double(BarTones.step)
            }
        }
        return LoomCGImage.bgra(canvas.pixels(), width: w, height: h)
    }
}
