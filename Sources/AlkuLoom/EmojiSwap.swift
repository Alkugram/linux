import AlkuCore
import Foundation
import LoomCore

/// Custom emoji for the plain emoji before the caret (InputSwapSuggestionsPanel.swift on the Mac): which ones, where the
/// panel goes, and what a choice leaves in the text.
public enum EmojiSwap {
    /// The emoji at the caret that others can stand for; nil in a custom one. Offered while a message is edited too.
    public static func query(_ content: FormattedText, selection: Range<Int>) -> ComposerQuery? {
        guard selection.isEmpty, let query = ComposerQuery.find(content.text, caret: selection.lowerBound), case .swap = query.kind,
              !isCustom(content, query.range) else { return nil }
        return query
    }

    /// Custom emoji are for Premium, but in Saved Messages for everyone; Settings turn the panel off.
    public static func isOffered(_ chat: Int64, panel: Entertainment, settings: LocalSettings = .shared) -> Bool {
        (panel.isPremium || chat == panel.account.store.myId) && settings.string("stickers.suggestEmoji") != "off"
    }

    /// Custom emoji for `emoji`, those used last first.
    public static func items(_ emoji: String, chat: Int64, panel: Entertainment, settings: LocalSettings = .shared) -> [(id: Int64, alt: String)] {
        guard isOffered(chat, panel: panel, settings: settings) else { return [] }
        let found = panel.sets.matches([emoji])
        func place(_ id: Int64) -> Int { panel.recentCustom.firstIndex { $0.id == id } ?? .max }
        return found.enumerated().sorted { (place($0.element.id), $0.offset) < (place($1.element.id), $1.offset) }.map(\.element)
    }

    /// The text with the emoji and the same ones right before it replaced, and the caret after them.
    public static func replaced(_ content: FormattedText, _ query: ComposerQuery, with id: Int64) -> (content: FormattedText, caret: Int) {
        let units = Array(content.text.utf16), length = query.range.count
        var start = query.range.lowerBound, count = 1
        while start >= length, Array(units[(start - length)..<start]) == Array(units[query.range]), !isCustom(content, (start - length)..<start) {
            start -= length
            count += 1
        }
        let one = FormattedText(query.text, runs: [TextRun(.customEmoji(id), 0..<length)])
        let new = (0..<count).reduce(FormattedText()) { text, _ in text + one }
        return (content.slice(0, start) + new + content.slice(query.range.upperBound, content.length), query.range.upperBound)
    }

    private static func isCustom(_ content: FormattedText, _ range: Range<Int>) -> Bool {
        content.runs.contains { run in
            if case .customEmoji = run.style { return run.range.overlaps(range) }
            return false
        }
    }

    /// The panel over an emoji whose middle is at `middle`, in a window `width` wide: up to five and a half emoji.
    public static func place(_ count: Int, over middle: Double, width: Double) -> (x: Double, w: Double, notch: Double) {
        let w = Double(min(220, count * 40)), outer = w + 10
        let wanted = middle - outer / 2, x = min(max(10, wanted), width - outer - 10)
        return (x + 5, w, w / 2 - (x - wanted))
    }

    /// The bubble: 45 points high with its notch, which points down at `x` as far as the corners let it.
    public static func bubble(width: Double, notch x: Double) -> String {
        let r = 10.0, bottom = 37.5, left = min(width - r - 19, max(r, (x - 9.5).rounded(.down)))
        func p(_ dx: Double, _ dy: Double) -> String { String(format: "%.3f %.3f", locale: Locale(identifier: "en_US_POSIX"), left + dx, bottom + dy) }
        func n(_ value: Double) -> String { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value) }
        let k = 4.477 // a quarter circle's handles, from the corner
        return "M\(n(r)) 0 C\(n(k)) 0 0 \(n(k)) 0 \(n(r)) V\(n(bottom - r)) C0 \(n(bottom - k)) \(n(k)) \(n(bottom)) \(n(r)) \(n(bottom)) L\(p(0, 0))"
            + " C\(p(2.10085, 0)) \(p(5.41005, 3.11103)) \(p(7.49968, 5.32576)) C\(p(8.2352, 6.10531)) \(p(8.60297, 6.49509)) \(p(8.95665, 6.61485))"
            + " C\(p(9.29432, 6.72919)) \(p(9.5775, 6.72953)) \(p(9.91544, 6.61599)) C\(p(10.2694, 6.49707)) \(p(10.6387, 6.10756)) \(p(11.3772, 5.32853))"
            + " C\(p(13.477, 3.11363)) \(p(16.817, 0)) \(p(19, 0)) L\(n(width - r)) \(n(bottom)) C\(n(width - k)) \(n(bottom)) \(n(width)) \(n(bottom - k)) \(n(width)) \(n(bottom - r))"
            + " V\(n(r)) C\(n(width)) \(n(k)) \(n(width - k)) 0 \(n(width - r)) 0 Z"
    }
}
