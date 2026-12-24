import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import TDClient

/// A fact check under a message's text, drawn by the Mac's ChromeFactCheck (chat.history.drawn.chrome.loom) with the
/// geometry of FactCheckMessageLayout and ChatLoomDrawnRowChrome.addFactCheck: the title with "what's this?", two lines
/// of the text fading out, and an arrow that shows it all with who provided it.
struct FactCheckBlock {
    var size: CGSize
    var record: (CGPoint) -> Value
    /// In the block: where a click tells what this is, and where it shows the rest.
    var what: CGRect
    var reveal: [CGRect]

    static let inset: CGFloat = 7

    func extending(_ body: HostTexts.Shaped) -> HostTexts.Shaped {
        HostTexts.Shaped(spans: body.spans, size: CGSize(width: max(body.size.width, size.width), height: body.size.height + Self.inset + size.height),
                         lastLine: size.width, lines: body.lines + 2)
    }
}

extension ChatHistoryLibrary {
    static func countryName(_ code: String, language: String) -> String { Locale(identifier: language).localizedString(forRegionCode: code) ?? code }

    /// What "what's this?" says.
    public func factCheckInfo(chat: Int64, message: Int64) -> String? {
        account.history.messages(chat).first { $0.id == message }?.factCheck.map(factCheckInfo)
    }
    private func factCheckInfo(_ check: HistoryMessage.FactCheck) -> String {
        strings("FactCheck.Info.Second", fallback: "This clarification was provided by %@.").replacingOccurrences(of: "%@", with: Self.countryName(check.country, language: strings.language))
    }

    /// `width`: the body's; `maxWidth`: the most the bubble allows.
    func factCheck(_ message: HistoryMessage, incoming: Bool, width: CGFloat, maxWidth: CGFloat) -> FactCheckBlock? {
        guard let check = message.factCheck else { return nil }
        let key = "\(message.chatId):\(message.id)", revealed = revealedFactChecks.contains(key)
        let color = palette[incoming ? "webPreviewActivityBubble_incoming" : "webPreviewActivityBubble_outgoing"]
        let small = LoomShapedFont.systemFont(ofSize: 11)
        let title = texts.shape("fct\(key)", [TextPiece(strings("FactCheck.Title", fallback: "Fact Check"), nameFont, color)], maxWidth: 1000)
        let what = texts.shape("fcw\(key)", [TextPiece(strings("FactCheck.WhatThis", fallback: "what's this?"), small, color)], maxWidth: 1000)
        // As wide as the text (220 at least) and the title.
        let room = min(maxWidth, max(width, 220, title.size.width + what.size.width + 30))
        let styled = MessageText(palette: palette, incoming: incoming, font: bodyFont, copyLabel: strings("Context.Copy"))
        let entities = check.entities.flatMap(TDObject.parse)?.objects("entities") ?? []
        let text = texts.shape("fcx\(key)", styled.pieces(check.text, entities: entities), maxWidth: max(40, room - 20))
        let long = text.lines > 2, full = revealed || !long
        let line = text.size.height / CGFloat(max(1, text.lines))
        let clarification = revealed ? texts.shape("fcc\(key)", [TextPiece(factCheckInfo(check), small, color)], maxWidth: max(40, room - 20)) : nil
        let shown = full ? text.size.height + (clarification.map { $0.size.height + 8 } ?? 0) : ceil(line * 2) + 1
        let size = CGSize(width: room, height: 2 + title.size.height + shown + 6)
        let whatBox = CGRect(x: 10 + title.size.width + 6, y: 4, width: what.size.width + 6, height: what.size.height + 2)
        let textTop = 2 + title.size.height
        let arrow = CGRect(x: size.width - 25, y: size.height - 17, width: 15, height: 15)

        func rect(_ r: CGRect, _ origin: CGPoint, _ color: RGBA) -> Value {
            .record(["x": .num(origin.x + r.minX), "y": .num(origin.y + r.minY), "w": .num(r.width), "h": .num(r.height), "c": .string(color.hex)])
        }
        func part(_ text: HostTexts.Shaped, _ origin: CGPoint, _ x: CGFloat, _ y: CGFloat) -> Value {
            .record(["s": text.spans, "x": .num(origin.x + x), "y": .num(origin.y + y)])
        }
        let record = { (o: CGPoint) -> Value in
            let mask: Value = full ? .null : .string("media:cards:fcmask:\(Int(text.size.width.rounded(.up))):\(Int(text.size.height.rounded(.up))):\(Int(line))")
            return .record([
                "x": .num(o.x), "y": .num(o.y), "w": .num(size.width), "h": .num(size.height), "c": .string(color.withAlpha(0.1).hex),
                "bi": .string("media:cards:solid:\(color.hex)"), "bw": .num(3), "bh": .num(size.height),
                "wb": rect(whatBox, o, color.withAlpha(0.2)),
                "t": part(title, o, 10, 2), "q": part(what, o, whatBox.minX + 3, whatBox.minY + 1),
                "tx": .record(["s": text.spans, "x": .num(o.x + 10), "y": .num(o.y + textTop), "cw": .num(text.size.width), "ch": .num(full ? max(0, size.height - textTop) : shown),
                               "mw": .num(text.size.width), "mh": .num(text.size.height), "m": mask]),
                "sep": clarification == nil ? .null : rect(CGRect(x: 10, y: textTop + text.size.height + 5, width: size.width - 20, height: 0.5), o, color.withAlpha(0.2)),
                "cl": clarification.map { part($0, o, 10, textTop + text.size.height + 10) } ?? .null,
                "ar": !long ? .null : .record(["n": .string("media:cards:fcarrow:\(color.hex):\(revealed ? "u" : "d")"), "x": .num(o.x + arrow.minX), "y": .num(o.y + arrow.minY + 3), "w": .num(15), "h": .num(9)]),
                "rv": .bool(revealed),
            ])
        }
        return FactCheckBlock(size: size, record: record, what: whatBox,
                              reveal: long ? [arrow] + (revealed ? [] : [CGRect(x: 10, y: textTop, width: text.size.width, height: size.height - textTop)]) : [])
    }

    /// A click on "factcheck:<what|reveal>:<chat>:<message>".
    func factCheckClicked(_ target: String) -> String? {
        let parts = target.split(separator: ":").map(String.init)
        guard parts.count == 4, parts[0] == "factcheck", let chat = Int64(parts[2]), let id = Int64(parts[3]) else { return nil }
        if parts[1] == "what" { return factCheckInfo(chat: chat, message: id) }
        let key = "\(chat):\(id)"
        if revealedFactChecks.remove(key) == nil { revealedFactChecks.insert(key) }
        setNeedsUpdate()
        return nil
    }
    /// Whether the click was the fact check's; `say` gets what to show for "what's this?".
    public func handleFactCheck(_ target: String, say: (String) -> Void) -> Bool {
        guard target.hasPrefix("factcheck:") else { return false }
        if let text = factCheckClicked(target) { say(text) }
        return true
    }

    /// A stroke of an angle, 15×9.
    static func drawFactArrow(_ color: RGBA, up: Bool, scale s: Double) -> LoomCGImage? {
        let w = Int(15 * s), h = Int(9 * s)
        guard let canvas = Canvas(width: w, height: h) else { return nil }
        let path = PathBuilder(), near = up ? 8.0 : 1.0, far = up ? 2.0 : 7.0
        path.moveTo(1 * s, near * s); path.lineTo(7.5 * s, far * s); path.lineTo(14 * s, near * s)
        canvas.strokePath(path, color.canvas, Canvas.StrokeStyle(width: 2 * s, cap: .round, join: .round, miter: 4, dashes: [], phase: 0), Matrix(1, 0, 0, 1, 0, 0))
        return LoomCGImage.bgra(canvas.pixels(), width: w, height: h)
    }

    /// White, but from the second line on fading to nothing over the last third (gone at 90% of the width).
    static func drawFactMask(width w: Int, height h: Int, line: Int) -> LoomCGImage? {
        guard w > 0, h > 0, w < 4096, h < 8192 else { return nil }
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        let start = Double(w) * 2 / 3, end = start + Double(w) / 3 * 0.7
        for y in min(h, line)..<h {
            for x in Int(start)..<w {
                let a = UInt8((max(0, min(1, 1 - (Double(x) - start) / (end - start))) * 255).rounded())
                for c in 0..<4 { pixels[(y * w + x) * 4 + c] = a }
            }
        }
        return LoomCGImage.bgra(pixels, width: w, height: h)
    }
}
