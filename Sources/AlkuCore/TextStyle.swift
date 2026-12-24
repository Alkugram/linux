import Foundation
import TDClient

/// One kind of formatting a message's text can have, as the composer applies it. TDLib's `textEntity` types that it
/// finds in a text by itself (links as typed, @names, #tags, commands, …) are not among them: they are found again
/// when the text is sent.
public enum TextStyle: Hashable {
    case bold, italic, underline, strikethrough, spoiler, code
    /// A code block and its language ("" for none).
    case pre(String)
    case quote(collapsed: Bool)
    case link(String)
    case mention(Int64)
    case date(Int, DateStyle)
    case customEmoji(Int64)

    /// How a date is written (TDLib's DateTimeFormattingType).
    public struct DateStyle: Hashable {
        public enum Precision: String { case none = "None", short = "Short", long = "Long" }
        public var relative: Bool
        public var time: Precision
        public var date: Precision
        public var weekday: Bool
        public init(relative: Bool = false, time: Precision = .none, date: Precision = .none, weekday: Bool = false) {
            self.relative = relative
            self.time = time
            self.date = date
            self.weekday = weekday
        }

        init(_ object: TDObject?) {
            func precision(_ name: String) -> Precision {
                Precision(rawValue: (object?.object(name)?.type ?? "").replacingOccurrences(of: "dateTimePartPrecision", with: "")) ?? .none
            }
            self.init(relative: object?.type == "dateTimeFormattingTypeRelative", time: precision("time_precision"), date: precision("date_precision"), weekday: object?.bool("show_day_of_week") ?? false)
        }

        /// Nil: the text as it is written.
        var td: [String: Any]? {
            if relative { return ["@type": "dateTimeFormattingTypeRelative"] }
            if time == .none, date == .none, !weekday { return nil }
            return ["@type": "dateTimeFormattingTypeAbsolute", "time_precision": ["@type": "dateTimePartPrecision" + time.rawValue],
                    "date_precision": ["@type": "dateTimePartPrecision" + date.rawValue], "show_day_of_week": weekday]
        }
    }

    /// From an entity's `type`.
    public init?(_ type: TDObject?) {
        guard let type else { return nil }
        switch type.type {
        case "textEntityTypeBold": self = .bold
        case "textEntityTypeItalic": self = .italic
        case "textEntityTypeUnderline": self = .underline
        case "textEntityTypeStrikethrough": self = .strikethrough
        case "textEntityTypeSpoiler": self = .spoiler
        case "textEntityTypeCode": self = .code
        case "textEntityTypePre": self = .pre("")
        case "textEntityTypePreCode": self = .pre(type.string("language") ?? "")
        case "textEntityTypeBlockQuote": self = .quote(collapsed: false)
        case "textEntityTypeExpandableBlockQuote": self = .quote(collapsed: true)
        case "textEntityTypeTextUrl": self = .link(type.string("url") ?? "")
        case "textEntityTypeMentionName": self = .mention(type.int("user_id") ?? 0)
        case "textEntityTypeDateTime": self = .date(Int(type.int("unix_time") ?? 0), DateStyle(type.object("formatting_type")))
        case "textEntityTypeCustomEmoji": self = .customEmoji(type.int("custom_emoji_id") ?? 0)
        default: return nil
        }
    }

    /// The entity's `type`.
    public var td: [String: Any] {
        switch self {
        case .bold: return ["@type": "textEntityTypeBold"]
        case .italic: return ["@type": "textEntityTypeItalic"]
        case .underline: return ["@type": "textEntityTypeUnderline"]
        case .strikethrough: return ["@type": "textEntityTypeStrikethrough"]
        case .spoiler: return ["@type": "textEntityTypeSpoiler"]
        case .code: return ["@type": "textEntityTypeCode"]
        case .pre(""): return ["@type": "textEntityTypePre"]
        case .pre(let language): return ["@type": "textEntityTypePreCode", "language": language]
        case .quote(let collapsed): return ["@type": collapsed ? "textEntityTypeExpandableBlockQuote" : "textEntityTypeBlockQuote"]
        case .link(let url): return ["@type": "textEntityTypeTextUrl", "url": url]
        case .mention(let user): return ["@type": "textEntityTypeMentionName", "user_id": user]
        case let .date(time, style):
            var type: [String: Any] = ["@type": "textEntityTypeDateTime", "unix_time": time]
            if let style = style.td { type["formatting_type"] = style }
            return type
        case .customEmoji(let id): return ["@type": "textEntityTypeCustomEmoji", "custom_emoji_id": String(id)]
        }
    }

    /// Styles of one family take each other's place: a code block in another language is still a code block.
    public enum Family: Int { case quote, pre, link, mention, date, spoiler, bold, italic, underline, strikethrough, code, customEmoji }
    public var family: Family {
        switch self {
        case .bold: return .bold
        case .italic: return .italic
        case .underline: return .underline
        case .strikethrough: return .strikethrough
        case .spoiler: return .spoiler
        case .code: return .code
        case .pre: return .pre
        case .quote: return .quote
        case .link: return .link
        case .mention: return .mention
        case .date: return .date
        case .customEmoji: return .customEmoji
        }
    }

    /// Whether text typed at its end gets it too.
    /// It can be switched on before typing (Ctrl+B with nothing selected).
    public var isTyped: Bool { [.bold, .italic, .underline, .strikethrough, .spoiler, .code].contains(family) }

    public var grows: Bool {
        switch self {
        case .link, .mention, .date, .customEmoji: return false
        default: return true
        }
    }

    /// Whether it stands for its text as a whole.
    var isAtom: Bool { family == .customEmoji }
}

/// A style over UTF-16 units of a text.
public struct TextRun: Hashable {
    public var style: TextStyle
    public var range: Range<Int>
    public init(_ style: TextStyle, _ range: Range<Int>) {
        self.style = style
        self.range = range
    }

    /// What is left outside `hole`.
    func outside(_ hole: Range<Int>) -> [TextRun] {
        guard range.overlaps(hole) else { return [self] }
        if style.isAtom { return [] }
        return [range.lowerBound..<max(range.lowerBound, hole.lowerBound), min(range.upperBound, hole.upperBound)..<range.upperBound].filter { !$0.isEmpty }.map { TextRun(style, $0) }
    }
}

extension FormattedText {
    public init(_ text: String, runs: [TextRun]) {
        self.init(text)
        self.runs = runs
    }

    /// The text's formatting. Setting it joins what touches and puts it in order: outer ones first.
    public var runs: [TextRun] {
        get {
            entities.compactMap { entity in
                let start = Int(entity.int("offset") ?? 0), length = Int(entity.int("length") ?? 0)
                guard length > 0, start >= 0, let style = TextStyle(entity.object("type")) else { return nil }
                return TextRun(style, start..<start + length)
            }
        }
        set {
            entities = Self.joined(newValue, length: length).map {
                TDObject("textEntity", ["offset": $0.range.lowerBound, "length": $0.range.count, "type": $0.style.td])
            }
        }
    }

    /// Only the formatting a person applied, joined and in order.
    public var formatted: FormattedText { FormattedText(text, runs: runs) }

    static func joined(_ runs: [TextRun], length: Int) -> [TextRun] {
        var done: [TextRun] = []
        for run in runs.sorted(by: { ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound) }) {
            let range = run.range.clamped(to: 0..<length)
            if range.isEmpty { continue }
            if !run.style.isAtom, let index = done.lastIndex(where: { $0.style == run.style && $0.range.upperBound >= range.lowerBound }) {
                done[index].range = done[index].range.lowerBound..<max(done[index].range.upperBound, range.upperBound)
            } else {
                done.append(TextRun(run.style, range))
            }
        }
        return done.sorted { ($0.range.lowerBound, -$0.range.upperBound, $0.style.family.rawValue) < ($1.range.lowerBound, -$1.range.upperBound, $1.style.family.rawValue) }
    }

    // MARK: Formatting a selection (the Mac's ChatTextInputFormat)

    /// Whether all of the selected text has the style (of any language, collapsed or not). Custom emoji have no look
    /// of their own to change, so they count only when nothing else is selected.
    public func has(_ family: TextStyle.Family, in range: Range<Int>) -> Bool {
        guard !range.isEmpty else { return false }
        func covered(_ runs: [TextRun]) -> [Bool] {
            var units = [Bool](repeating: false, count: range.count)
            for run in runs { for unit in run.range.clamped(to: range) { units[unit - range.lowerBound] = true } }
            return units
        }
        let runs = self.runs
        let styled = covered(runs.filter { $0.style.family == family }), emoji = covered(runs.filter { $0.style.isAtom })
        let counted = emoji.contains(false) ? emoji.indices.filter { !emoji[$0] } : Array(emoji.indices)
        return counted.allSatisfy { styled[$0] }
    }

    /// Adds a style to the selection, or takes it off when all of it has it. Returns where the selection is then.
    public func toggled(_ style: TextStyle, in range: Range<Int>) -> (text: FormattedText, selection: Range<Int>) {
        let range = range.clamped(to: 0..<length)
        guard !range.isEmpty else { return (self, range) }
        var runs = self.runs
        let whole = style.family == .quote || style.family == .pre
        if has(style.family, in: range) {
            // A quote or a block goes as a whole.
            runs = runs.flatMap { run in run.style.family != style.family ? [run] : whole && run.range.overlaps(range) ? [] : run.outside(range) }
            return (FormattedText(text, runs: runs), range)
        }
        runs = runs.flatMap { $0.style.family == style.family ? $0.outside(range) : [$0] }
        guard whole else { return (FormattedText(text, runs: runs + [TextRun(style, range)]), range) }
        // It takes whole lines: breaks go in where the text beside it is on the same line.
        let units = Array(text.utf16)
        let base = FormattedText(text, runs: runs)
        let before = range.lowerBound > 0 && units[range.lowerBound - 1] != 10, after = range.upperBound < units.count && units[range.upperBound] != 10
        var result = base.slice(0, range.lowerBound) + FormattedText(before ? "\n" : "")
        let start = result.length
        var middle = base.slice(range.lowerBound, range.upperBound)
        middle.runs = middle.runs + [TextRun(style, 0..<middle.length)]
        result = result + middle
        let selection = start..<result.length
        result = result + FormattedText(after ? "\n" : "") + base.slice(range.upperBound, length)
        return (result.formatted, selection)
    }

    /// Takes off every style the selection touches, whole; custom emoji stay.
    public func cleared(in range: Range<Int>) -> FormattedText {
        FormattedText(text, runs: runs.filter { $0.style.isAtom || !$0.range.overlaps(range) })
    }

    /// The style of a family the selection is in or touches, with its range.
    /// The styles a letter typed at a place takes from its neighbour: those of the text before it that grow.
    public func typed(at place: Int) -> Set<TextStyle> {
        Set(runs.filter { $0.style.grows && $0.range.lowerBound < place && $0.range.upperBound >= place }.map(\.style))
    }

    /// The range with exactly these of the styles that can be switched on for typing; its other formatting stays.
    public func restyled(_ range: Range<Int>, _ styles: Set<TextStyle>) -> FormattedText {
        var runs: [TextRun] = []
        for run in self.runs {
            guard run.style.isTyped else { runs.append(run); continue }
            let before = run.range.lowerBound..<max(run.range.lowerBound, min(run.range.upperBound, range.lowerBound))
            let after = min(run.range.upperBound, max(run.range.lowerBound, range.upperBound))..<run.range.upperBound
            for part in [before, after] where !part.isEmpty { runs.append(TextRun(run.style, part)) }
        }
        return FormattedText(text, runs: runs + styles.filter(\.isTyped).map { TextRun($0, range) })
    }

    public func run(_ family: TextStyle.Family, touching range: Range<Int>) -> TextRun? {
        runs.first { $0.style.family == family && (range.isEmpty ? $0.range.contains(range.lowerBound) || $0.range.upperBound == range.lowerBound : $0.range.overlaps(range)) }
    }

    /// Makes the selection a link with this text, in place of its other formatting. An empty address takes the link off.
    public func linked(_ url: String, title: String, in range: Range<Int>) -> (text: FormattedText, selection: Range<Int>) {
        styled(url.isEmpty ? nil : .link(url), title: title, in: range)
    }

    /// Makes the selection a date: a point in time everyone sees in their own time zone.
    public func dated(_ time: Int, _ style: TextStyle.DateStyle, in range: Range<Int>) -> (text: FormattedText, selection: Range<Int>) {
        styled(.date(time, style), title: slice(range.lowerBound, range.upperBound).text, in: range)
    }

    private func styled(_ style: TextStyle?, title: String, in range: Range<Int>) -> (text: FormattedText, selection: Range<Int>) {
        let now = slice(range.lowerBound, range.upperBound)
        // Quotes and blocks around it, and emoji whose text stays, are kept.
        let kept = now.text == title ? now.runs.filter { $0.style.isAtom || $0.style.family == .quote } : now.runs.filter { $0.style.family == .quote && $0.range == 0..<now.length }.map { TextRun($0.style, 0..<title.utf16.count) }
        let new = FormattedText(title, runs: kept + (style.map { [TextRun($0, 0..<title.utf16.count)] } ?? []))
        let end = range.lowerBound + new.length
        return ((slice(0, range.lowerBound) + new + slice(range.upperBound, length)).formatted, range.lowerBound..<end)
    }

    /// Collapses or expands the quotes the selection touches.
    public func collapsing(_ collapsed: Bool, in range: Range<Int>) -> FormattedText {
        guard let quote = run(.quote, touching: range) else { return self }
        return FormattedText(text, runs: runs.map { $0 == quote ? TextRun(.quote(collapsed: collapsed), $0.range) : $0 })
    }
}
