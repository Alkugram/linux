import AlkuCore
import Foundation

/// The composer's formatting: what the shortcuts and the selection menu do to a field, whatever text it stands on.
public final class ComposerFormatting {
    public enum Command: String, CaseIterable {
        case clear, strikethrough, underline, spoiler, code, italic, bold, link, date, quote, collapse

        /// The Mac's title (Text.View.Transformations).
        public var title: (key: String, fallback: String) {
            switch self {
            case .clear: return ("TextView.Transform.RemoveAll", "Clear Formatting")
            case .strikethrough: return ("TextView.Transform.Strikethrough", "Strikethrough")
            case .underline: return ("TextView.Transform.Underline", "Underline")
            case .spoiler: return ("TextView.Transform.Spoiler", "Spoiler")
            case .code: return ("TextView.Transform.Code", "Monospace")
            case .italic: return ("TextView.Transform.Italic", "Italic")
            case .bold: return ("TextView.Transform.Bold", "Bold")
            case .link: return ("TextView.Transform.URL1", "Make Link")
            case .date: return ("TextView.Transform.Date", "Date")
            case .quote: return ("TextView.Transform.Quote", "Quote")
            case .collapse: return ("AlkuGram.Quote.Collapse", "Collapse Quote")
            }
        }

        /// The Mac's shortcut, with Ctrl for ⌘; an upper-case letter needs Shift.
        public var shortcut: String {
            switch self {
            case .clear: return "\\"
            case .strikethrough: return "X"
            case .underline: return "U"
            case .spoiler: return "P"
            case .code: return "K"
            case .italic: return "i"
            case .bold: return "b"
            case .link: return "u"
            case .quote: return "I"
            case .date, .collapse: return ""
            }
        }

        public init?(shortcut letter: String, shift: Bool) {
            let letter = shift ? letter.uppercased() : letter.lowercased()
            guard !letter.isEmpty, let found = Self.allCases.first(where: { $0.shortcut == letter }) else { return nil }
            self = found
        }

        var style: TextStyle? {
            switch self {
            case .strikethrough: return .strikethrough
            case .underline: return .underline
            case .spoiler: return .spoiler
            case .code: return .code
            case .italic: return .italic
            case .bold: return .bold
            case .quote: return .quote(collapsed: false)
            case .clear, .link, .date, .collapse: return nil
            }
        }
    }

    public let field: ComposerField
    /// Asks for a link's text and address (nil: given up; "" takes the link off).
    public var askLink: ((_ text: String, _ url: String?, _ done: @escaping (_ text: String, _ url: String) -> Void) -> Void)?
    public var askDate: ((_ start: Date, _ done: @escaping (Date) -> Void) -> Void)?
    /// A quote was collapsed or expanded: the Mac says what that means.
    public var onCollapse: ((Bool) -> Void)?

    public init(_ field: ComposerField) { self.field = field }

    /// The commands of the menu, in the Mac's order; `clear` and `collapse` only where there is something to do.
    public var commands: [Command] {
        let content = field.content, range = field.selection
        var list: [Command] = []
        if !range.isEmpty {
            if content.cleared(in: range) != content.formatted { list.append(.clear) }
            list += [.strikethrough, .underline, .spoiler, .code, .italic, .bold, .link, .date, .quote]
        }
        if content.run(.quote, touching: range) != nil { list.append(.collapse) }
        return list
    }

    public func isOn(_ command: Command) -> Bool {
        let content = field.content, range = field.selection
        switch command {
        case .link: return content.run(.link, touching: range) != nil && !range.isEmpty
        case .date: return content.run(.date, touching: range) != nil && !range.isEmpty
        case .collapse: return content.run(.quote, touching: range)?.style == .quote(collapsed: true)
        default: return command.style.map { content.has($0.family, in: range) } ?? false
        }
    }

    /// False when there is nothing to format.
    @discardableResult
    public func run(_ command: Command) -> Bool {
        let content = field.content
        var range = field.selection
        if command == .collapse {
            guard let quote = content.run(.quote, touching: range) else { return false }
            let collapsed = quote.style != .quote(collapsed: true)
            field.apply(content.collapsing(collapsed, in: range), selection: range)
            onCollapse?(collapsed)
            return true
        }
        if range.isEmpty, let style = command.style, style.isTyped {
            // Nothing is selected: the style is for what is typed next.
            field.typing = (field.typing ?? content.typed(at: range.lowerBound)).symmetricDifference([style])
            return true
        }
        guard !range.isEmpty else { return false }
        if let style = command.style {
            let (text, selection) = content.toggled(style, in: range)
            field.apply(text, selection: selection)
            return true
        }
        switch command {
        case .clear:
            field.apply(content.cleared(in: range), selection: range)
        case .link:
            // A link the selection is in is edited as a whole.
            var url: String?
            if let link = content.run(.link, touching: range), case let .link(address) = link.style {
                url = address
                range = min(range.lowerBound, link.range.lowerBound)..<max(range.upperBound, link.range.upperBound)
            }
            askLink?(content.slice(range.lowerBound, range.upperBound).text, url) { [field] text, url in
                // The window took the keyboard; the text may be another by now (a chat switch).
                guard field.content == content else { return }
                let (new, selection) = content.linked(url, title: text, in: range)
                field.apply(new, selection: selection)
                field.focus()
            }
        case .date:
            var start = Date(timeIntervalSinceNow: 3600), style = TextStyle.DateStyle()
            if case let .date(time, now)? = content.run(.date, touching: range)?.style { start = Date(timeIntervalSince1970: TimeInterval(time)); style = now }
            askDate?(start) { [field] date in
                guard field.content == content else { return }
                let (new, selection) = content.dated(Int(date.timeIntervalSince1970), style, in: range)
                field.apply(new, selection: selection)
                field.focus()
            }
        default: return false
        }
        return true
    }
}
