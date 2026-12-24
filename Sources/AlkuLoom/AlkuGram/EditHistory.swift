import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore

/// AlkuGram's edit history in the chat (ChatCompactAlkuGram.alkuGramApplyEditHistory): earlier versions crossed out under
/// the text, newest first; in smart mode only the latest edit, as a word diff inside the text.
enum EditHistory {
    /// `pieces` are the message's text as drawn. What a diff puts in has an empty `source`: a copy or a quote leaves it out.
    static func apply(_ pieces: [TextPiece], message: HistoryMessage, isBot: Bool, font: LoomShapedFont, historyFont: LoomShapedFont, limit: Int,
                      gray: RGBA, accent: RGBA, settings: LocalSettings = .shared) -> [TextPiece] {
        guard AlkuGramSwitch.showEditHistory.isOn(in: settings), !message.edits.isEmpty, !isBot || AlkuGramSwitch.trackBotMessages.isOn(in: settings) else { return pieces }
        if AlkuGramSwitch.smartEditHistory.isOn(in: settings), let last = message.edits.last, let diff = alkuGramWordDiff(old: last, new: message.text),
           pieces.reduce(0, { $0 + ($1.source ?? $1.text).utf16.count }) == message.text.utf16.count {
            return merged(pieces, diff, text: message.text, font: font, gray: gray, accent: accent)
        }
        var result = pieces
        for previous in message.edits.suffix(limit).reversed() {
            result.append(TextPiece("\n", historyFont, gray))
            result.append(TextPiece(previous, historyFont, gray, strike: true))
        }
        return result
    }

    /// New words in the accent colour, removed ones crossed out where they stood.
    static func merged(_ pieces: [TextPiece], _ diff: AlkuGramWordDiff, text: String, font: LoomShapedFont, gray: RGBA, accent: RGBA) -> [TextPiece] {
        // A gray accent (the black-and-white theme) does not tell new words apart: they are underlined too.
        let grayAccent = accent.hsb.s < 0.08
        let units = Array(text.utf16)
        func isSpace(_ index: Int) -> Bool { UnicodeScalar(units[index]).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false }
        let removed = Dictionary(grouping: diff.removed) { min(max(0, $0.location), units.count) }
        let cuts = Set(diff.inserted.flatMap { [$0.location, $0.location + $0.length] } + removed.keys)
        var result: [TextPiece] = [], at = 0
        var done: Set<Int> = []
        func put(_ location: Int, block: TextBlock?) {
            guard done.insert(location).inserted else { return }
            for removal in removed[location] ?? [] {
                func add(_ text: String, strike: Bool) {
                    var piece = TextPiece(text, font, gray, strike: strike, block: block)
                    piece.source = ""
                    result.append(piece)
                }
                if location > 0, !isSpace(location - 1) { add(" ", strike: false) }
                add(removal.text, strike: true)
                if location < units.count, !isSpace(location) { add(" ", strike: false) }
            }
        }
        for piece in pieces {
            let count = (piece.source ?? piece.text).utf16.count, end = at + count
            // A custom emoji and a date in the reader's format stay whole.
            let inner = piece.source == nil && piece.emoji == nil ? cuts.filter { $0 > at && $0 < end }.sorted() : []
            let points = [at] + inner + [end]
            let own = Array(piece.text.utf16)
            for (from, to) in zip(points, points.dropFirst()) {
                for location in removed.keys.filter({ $0 >= from && ($0 < to || (from == to && $0 == from)) }).sorted() { put(location, block: piece.block) }
                var part = inner.isEmpty ? piece : piece.with(text: String(decoding: own[(from - at)..<(to - at)], as: UTF16.self))
                if diff.inserted.contains(where: { $0.location < to && $0.location + $0.length > from }) {
                    part.color = accent
                    if grayAccent { part.underline = true }
                }
                result.append(part)
            }
            at = end
        }
        for location in removed.keys.sorted() { put(location, block: nil) }
        return result
    }

    // MARK: The window with every version

    /// The versions, newest first: a title ("Now", "Version 2") and the text as spans, the change from the version before it
    /// marked word by word. The oldest is plain.
    static func versions(_ message: HistoryMessage, accent: RGBA, gray: RGBA) -> [Value] {
        let all = message.edits + [message.text]
        return all.indices.reversed().map { index in
            let title = index == all.count - 1 ? alkuL("Сейчас", "Now") : alkuL("Версия \(index + 1)", "Version \(index + 1)")
            return .record(["id": .int(index), "title": .string(title), "spans": .list(spans(all[index], before: index > 0 ? all[index - 1] : nil, accent: accent, gray: gray))])
        }
    }

    private static func spans(_ text: String, before: String?, accent: RGBA, gray: RGBA) -> [Value] {
        let font = LoomShapedFont.systemFont(ofSize: 13), plain = TextPiece(text, font, RGBA(hex: 0))
        func span(_ piece: TextPiece, _ marked: Bool) -> Value {
            var fields: [String: Value] = ["text": .string(piece.text)]
            if marked { fields["color"] = .string(piece.color.hex) }
            if piece.strike { fields["strike"] = .bool(true) }
            if piece.underline { fields["underline"] = .bool(true) }
            return .record(LoomRecord(fields))
        }
        guard let before else { return [span(plain, false)] }
        guard let diff = alkuGramWordDiff(old: before, new: text) else {
            // Rewritten: the whole of what was there is crossed out.
            return before == text ? [span(plain, false)] : [span(plain, false), span(TextPiece("\n" + before, font, gray, strike: true), true)]
        }
        return merged([plain], diff, text: text, font: font, gray: gray, accent: accent).map { span($0, $0.color == accent || $0.color == gray) }
    }
}

extension ChatHistoryLibrary {
    /// The message was written by a bot or in a chat with one (alkuGramIsBotMessage).
    func isFromBot(_ message: HistoryMessage) -> Bool { account.isBotMessage(message) }
}

extension Account {
    public func isBotMessage(_ message: HistoryMessage) -> Bool {
        [message.senderId, message.chatId].contains { store.users[$0]?.raw.object("type")?.type == "userTypeBot" }
    }
}

extension ModalHost {
    /// AlkuGram's Edit History (the message menu): every version with what changed, and Copy All.
    @MainActor
    public func editHistory(_ message: HistoryMessage, palette: Palette, copy: (String) -> Void) async {
        let link = palette[message.isIncoming ? "linkBubble_incoming" : "linkBubble_outgoing"]
        let value = await present("alkugram.edit.history", title: alkuL("История правок", "Edit History"), button: alkuL("Копировать всё", "Copy All"), cancel: "OK",
                                  state: ["versions": .list(EditHistory.versions(message, accent: palette.isMonochrome ? palette["text"] : link, gray: palette["grayText"]))])
        guard value != nil else { return }
        copy(MessageMenu.editHistoryText(message, now: alkuL("Сейчас", "Now"), version: alkuL("Версия", "Version")))
    }
}
