import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// A text of a history row that can be selected: a message's text or caption where the row draws it.
public struct SelectableText {
    /// The message it belongs to (an album's captions are their pictures').
    public var message: HistoryMessage
    public var origin: CGPoint
    public var geometry: TextGeometry
    /// The colour of its selection.
    public var color: RGBA
    var frame: CGRect { CGRect(origin: origin, size: size) }
    var size: CGSize

    /// The message's own text with its formatting, for a range of what is shown. AlkuGram's earlier versions under an
    /// edited message come plain.
    func content(_ range: Range<Int>) -> FormattedText {
        let own = message.text.utf16.count, source = geometry.source(range)
        let entities = MessageText.entities(message, shown: message.text)
        let text = FormattedText(message.text, entities: entities).slice(source.lowerBound, min(own, source.upperBound))
        guard source.upperBound > own else { return text }
        let shift = geometry.length - (geometry.source(0..<geometry.length).upperBound), from = max(range.lowerBound, own + shift)
        let more = from < range.upperBound ? String(decoding: geometry.units[from..<range.upperBound], as: UTF16.self) : ""
        return text + FormattedText(more)
    }
}

extension ChatHistoryLibrary {
    /// A text of the row being built can be selected.
    func selectable(_ shaped: HostTexts.Shaped, of message: HistoryMessage, at origin: CGPoint) {
        guard !message.text.isEmpty, let geometry = shaped.geometry else { return }
        let color = palette[palette.bubbled ? (message.isIncoming ? "selectTextBubble_incoming" : "selectTextBubble_outgoing") : "selectText"]
        pendingTexts.append(SelectableText(message: message, origin: origin, geometry: geometry, color: color, size: shaped.size))
    }

    /// The name over a message in a copy (copiedMessageHeader): a forwarded one's first author, else its sender.
    public func copiedName(_ message: HistoryMessage) -> String {
        forwardSource(message)?.title ?? account.store.users[message.senderId]?.name ?? account.store.chats[message.senderId]?.title ?? message.senderName ?? ""
    }

    /// The row a message's text is in, and the left part of one of its characters there (for checks with the pointer).
    public func textPoint(message id: Int64, character: Int) -> (row: Int, point: CGPoint)? {
        for row in textRows {
            guard let text = selectables[row]?.first(where: { $0.message.id == id }), let rect = text.geometry.rects(character..<character + 1).first else { continue }
            return (row, CGPoint(x: text.origin.x + rect.minX + 1, y: text.origin.y + rect.midY))
        }
        return nil
    }
}

/// The selected text of a chat's history (the Mac's SelectManager and TextSelectedRange): from one place to another,
/// across messages. The highlight goes to the rows as their `ix` fields, so a drag lays nothing out again.
public final class HistorySelection {
    /// A place in the history: a row, one of its texts, a range there (a caret, a word or a paragraph).
    struct Place: Equatable {
        var row: Int
        var text: Int
        var range: Range<Int>
    }
    public enum Unit { case character, word, paragraph }

    let history: ChatHistoryLibrary
    /// The window is not the one that has the keys: the highlight is grey then (NSColor.lightGray on the Mac).
    public var isInactive = false { didSet { if isInactive != oldValue, !isEmpty { onChange?() } } }
    static let inactive = RGBA(2.0 / 3, 2.0 / 3, 2.0 / 3)
    /// Told after every change of the selection.
    public var onChange: (() -> Void)?
    private(set) var anchor: Place?
    private(set) var focus: Place?
    private(set) var unit = Unit.character
    private var selectedIn: Int64?
    /// The texts the selection was made in: when one changes, the selection goes.
    private var kept: [String] = []

    public init(_ history: ChatHistoryLibrary) { self.history = history }

    public var isEmpty: Bool { parts.isEmpty }

    func text(_ place: Place) -> SelectableText? {
        guard let texts = history.selectables[place.row], texts.indices.contains(place.text) else { return nil }
        return texts[place.text]
    }

    /// Starts a selection at a place; nothing is selected yet for characters.
    func begin(_ row: Int, _ text: Int, _ index: Int, unit: Unit) {
        self.unit = unit
        let place = place(row, text, index)
        anchor = place
        focus = place
        selectedIn = history.chatId
        changed()
    }

    /// Moves the selection's other end.
    func extend(_ row: Int, _ text: Int, _ index: Int) {
        guard anchor != nil else { begin(row, text, index, unit: .character); return }
        let place = place(row, text, index)
        guard place != focus else { return }
        focus = place
        changed()
    }

    /// Shift with an arrow: one character more or less.
    public func step(_ by: Int) {
        guard let focus, let text = text(focus), !isEmpty, var anchor else { return }
        // The end that moves is the one away from the anchor.
        let forward = !before(focus, anchor)
        let at = forward ? focus.range.upperBound : focus.range.lowerBound
        let index = by > 0 ? text.geometry.after(at) : text.geometry.before(at)
        let fixed = forward ? anchor.range.lowerBound : anchor.range.upperBound
        anchor.range = fixed..<fixed
        self.anchor = anchor
        self.focus = Place(row: focus.row, text: focus.text, range: index..<index)
        changed()
    }

    public func clear() {
        guard anchor != nil else { return }
        anchor = nil
        focus = nil
        changed()
    }

    /// The history was built again: the selection stays while its texts are the same.
    public func check() {
        guard anchor != nil else { return }
        if selectedIn != history.chatId || texts() != kept { clear() } else { onChange?() }
    }

    private func place(_ row: Int, _ text: Int, _ index: Int) -> Place {
        let empty = Place(row: row, text: text, range: index..<index)
        guard let geometry = self.text(empty)?.geometry else { return empty }
        switch unit {
        case .character: return empty
        case .word: return Place(row: row, text: text, range: geometry.word(at: index))
        case .paragraph: return Place(row: row, text: text, range: geometry.paragraph(at: index))
        }
    }

    private func changed() {
        kept = texts()
        onChange?()
    }

    private func texts() -> [String] {
        ends.map { from, to in
            guard let a = history.textRows.firstIndex(of: from.row), let b = history.textRows.firstIndex(of: to.row), a <= b else { return [""] }
            return history.textRows[a...b].flatMap { history.selectables[$0]?.map(\.geometry.text) ?? [] }
        } ?? []
    }

    private func before(_ a: Place, _ b: Place) -> Bool {
        if a.row != b.row { return (history.textRows.firstIndex(of: a.row) ?? 0) < (history.textRows.firstIndex(of: b.row) ?? 0) }
        if a.text != b.text { return a.text < b.text }
        return a.range.lowerBound < b.range.lowerBound
    }

    /// Both ends from top to bottom.
    private var ends: (from: Place, to: Place)? {
        guard let anchor, let focus else { return nil }
        return before(focus, anchor) ? (focus, anchor) : (anchor, focus)
    }

    /// A selected part of a message.
    public struct Part {
        public var row: Int
        public var text: SelectableText
        public var range: Range<Int>
    }

    public var parts: [Part] {
        guard let (from, to) = ends, let a = history.textRows.firstIndex(of: from.row), let b = history.textRows.firstIndex(of: to.row), a <= b else { return [] }
        var parts: [Part] = []
        for row in history.textRows[a...b] {
            for (index, text) in (history.selectables[row] ?? []).enumerated() {
                if row == from.row, index < from.text { continue }
                if row == to.row, index > to.text { continue }
                let same = from.row == to.row && from.text == to.text
                let start = row == from.row && index == from.text ? from.range.lowerBound : 0
                let end = row == to.row && index == to.text ? (same ? max(from.range.upperBound, to.range.upperBound) : to.range.upperBound) : text.geometry.length
                if start < end { parts.append(Part(row: row, text: text, range: start..<min(end, text.geometry.length))) }
            }
        }
        return parts
    }

    /// Whether a character of a row's text is selected (a right click there keeps the selection).
    func contains(_ row: Int, _ text: Int, _ index: Int) -> Bool {
        guard let origin = history.selectables[row]?[text].origin else { return false }
        return parts.contains { $0.row == row && $0.text.origin == origin && $0.range.contains(index) }
    }

    /// The highlight for the rows' `ix` (`DrawnSelection`): a path over the row, its colour and the row's size.
    public func interactions() -> [String: [String: Value]] {
        var result: [String: [String: Value]] = [:]
        for (row, parts) in Dictionary(grouping: parts, by: \.row) {
            result["\(row)"] = Self.highlight(parts.map { ($0.text, $0.range) }, color: isInactive ? Self.inactive : parts[0].text.color, width: history.width)
        }
        return result
    }

    static func highlight(_ parts: [(text: SelectableText, range: Range<Int>)], color: RGBA, width: CGFloat) -> [String: Value] {
        var path = "", bottom: CGFloat = 0
        for part in parts {
            let rects = part.text.geometry.rects(part.range).map { $0.offsetBy(dx: part.text.origin.x, dy: part.text.origin.y) }
            guard !rects.isEmpty else { continue }
            path += (path.isEmpty ? "" : " ") + SelectionOutline.svg(rects, radius: LoomSelectionShape.radius(lineHeight: part.text.geometry.lineHeight))
            bottom = max(bottom, rects.map(\.maxY).max() ?? 0)
        }
        guard !path.isEmpty else { return [:] }
        return ["sp": .string(path), "sc": .string(color.hex), "sw": .num(width), "sh": .num(ceil(bottom) + 1)]
    }

    /// What a copy takes, as SelectManager.selectedText: one message's part as it is; of several each under "Name,
    /// [date]", cut ones with "..." where they were cut, a blank line between them.
    public func content(name: (HistoryMessage) -> String, timeZone: TimeZone = .current) -> FormattedText {
        let parts = parts
        guard parts.count > 1 else { return parts.first.map { $0.text.content($0.range) } ?? FormattedText() }
        var result = FormattedText()
        for part in parts {
            let text = part.text.content(part.range).trimmed
            if !result.isEmpty { result = result + FormattedText("\n\n") }
            let head = MessageActions.header(name(part.text.message), date: part.text.message.date, timeZone: timeZone)
            result = result + FormattedText(head + "\n" + (part.range.lowerBound > 0 ? "..." : ""))
            result = result + text + FormattedText(part.range.upperBound < part.text.geometry.length ? "..." : "")
        }
        return result
    }

    /// What the selection does as a link, when it is one link whole.
    public var link: String? {
        let parts = parts
        guard parts.count == 1, let part = parts.first else { return nil }
        return part.text.geometry.links.first { $0.range == part.range && $0.target != "spoiler" }?.target
    }

    /// The one message the selection lies in, and the part of its own text (for a quote).
    public var quote: (message: HistoryMessage, range: Range<Int>)? {
        let parts = parts
        guard parts.count == 1, let part = parts.first else { return nil }
        let source = part.text.geometry.source(part.range), end = min(source.upperBound, part.text.message.text.utf16.count)
        return source.lowerBound < end ? (part.text.message, source.lowerBound..<end) : nil
    }
}

/// The pointer on the history's texts: a drag of 4 points or more selects, a double click takes the word, a third the
/// paragraph, Shift extends; a click without a drag does what the link or spoiler under it does. Registered before
/// SelectionClicks and HistoryClicks.
public final class TextSelector: LoomViewPlugin {
    public let selection: HistorySelection
    /// Whether text may be selected now (not while whole messages are).
    public var active: () -> Bool = { true }
    /// A click on a target of the history that turned out to be no drag.
    public var onTarget: ((String, Int) -> Void)?
    /// Told when the pointer lets go of a selection.
    public var onSelected: (() -> Void)?
    private var history: ChatHistoryLibrary { selection.history }
    private var rows: [(key: Int, rect: CGRect)]?
    private var pressed: (row: Int, text: Int, index: Int, point: CGPoint, target: String?)?
    private var dragging = false
    private var pointer = CGPoint.zero
    private let autoscroll = DragScroll()

    public init(_ selection: HistorySelection) { self.selection = selection }

    /// The rows with texts that are on the view, from top to bottom, found in one walk.
    private func rows(in view: LoomView) -> [(key: Int, rect: CGRect)] {
        if let rows { return rows }
        var found: [(key: Int, rect: CGRect)] = []
        func visit(_ element: Element) {
            let id = element.style.id
            if id.hasPrefix("m"), let key = Int(id.dropFirst()) {
                if history.selectables[key] != nil { found.append((key, view.rect(of: element))) }
                return
            }
            for child in element.children { visit(child) }
        }
        visit(view.runtime.root)
        found.sort { $0.rect.minY < $1.rect.minY }
        rows = found
        return found
    }

    public func didRender(_ view: LoomView) { rows = nil }
    public func didScroll(_ view: LoomView, _ scroll: Element) { rows = nil }
    public func transform(for element: Element) -> CATransform3D? { nil }
    public func detach(_ view: LoomView) { stop() }

    /// The text at a point of the view (up to 6 points around it), and the point in the row.
    func text(in view: LoomView, at point: CGPoint) -> (row: Int, text: Int, local: CGPoint)? {
        guard view.bounds.contains(point), let row = rows(in: view).first(where: { $0.rect.contains(point) }) else { return nil }
        let local = CGPoint(x: point.x - row.rect.minX, y: point.y - row.rect.minY)
        guard let index = history.selectables[row.key]?.firstIndex(where: { $0.frame.insetBy(dx: -6, dy: -4).contains(local) }) else { return nil }
        return (row.key, index, local)
    }

    private func index(_ row: Int, _ text: Int, _ local: CGPoint) -> Int {
        guard let item = history.selectables[row]?[text] else { return 0 }
        return item.geometry.index(at: CGPoint(x: local.x - item.origin.x, y: local.y - item.origin.y))
    }

    /// The place a drag at `point` reaches: in the row under it, or in the nearest one.
    private func nearest(in view: LoomView, to point: CGPoint) -> (row: Int, text: Int, index: Int)? {
        let rows = rows(in: view)
        guard let row = rows.first(where: { point.y >= $0.rect.minY && point.y < $0.rect.maxY })
            ?? rows.min(by: { distance($0.rect, point.y) < distance($1.rect, point.y) }), let texts = history.selectables[row.key], !texts.isEmpty else { return nil }
        let local = CGPoint(x: point.x - row.rect.minX, y: point.y - row.rect.minY)
        let text = texts.indices.min { distance(texts[$0].frame, local.y) < distance(texts[$1].frame, local.y) } ?? 0
        return (row.key, text, index(row.key, text, local))
    }
    private func distance(_ rect: CGRect, _ y: CGFloat) -> CGFloat { y < rect.minY ? rect.minY - y : max(0, y - rect.maxY) }

    /// The I-beam over a text, where there is nothing to click.
    public func cursor(in view: LoomView, at point: CGPoint) -> LoomCursor? {
        guard active() else { return nil }
        if dragging { return .iBeam }
        guard let (row, _, local) = text(in: view, at: point), history.target(row: row, at: local) == nil else { return nil }
        return .iBeam
    }

    /// A right click: outside the selection the word under it is taken; off the characters nothing is.
    /// False when the click is not on selected text then.
    @discardableResult
    public func selectForMenu(in view: LoomView, at point: CGPoint) -> Bool {
        guard active() else { return false }
        guard let (row, text, local) = text(in: view, at: point), let item = history.selectables[row]?[text],
              let index = item.geometry.character(at: CGPoint(x: local.x - item.origin.x, y: local.y - item.origin.y)) else { selection.clear(); return false }
        if selection.contains(row, text, index) { return true }
        selection.begin(row, text, index, unit: .word)
        return !selection.isEmpty
    }

    public func mouseDown(_ view: LoomView, at point: CGPoint, event: PlatformPointerEvent) -> Bool {
        stop()
        guard active(), event.modifierFlags.isDisjoint(with: [.control, .command]) else { return false }
        let shift = event.modifierFlags.contains(.shift)
        guard let (row, text, local) = text(in: view, at: point) else {
            if shift, !selection.isEmpty, let place = nearest(in: view, to: point) {
                selection.extend(place.row, place.text, place.index)
                onSelected?()
                return true
            }
            selection.clear()
            return false
        }
        let item = history.selectables[row]![text], target = history.target(row: row, at: local)
        // A button over the text's edge (its time, the reply) is not the text.
        if target != nil, !item.frame.contains(local) { selection.clear(); return false }
        let at = index(row, text, local)
        pointer = point
        if shift, selection.anchor != nil {
            selection.extend(row, text, at)
            pressed = (row, text, at, point, nil)
            dragging = true
            return true
        }
        if event.clickCount >= 2 {
            // The first click may have cleared a selection or followed a link; the second takes the word.
            let inside = item.geometry.character(at: CGPoint(x: local.x - item.origin.x, y: local.y - item.origin.y)) ?? at
            selection.begin(row, text, inside, unit: event.clickCount == 2 ? .word : .paragraph)
            pressed = (row, text, at, point, nil)
            dragging = true
            return true
        }
        selection.clear()
        pressed = (row, text, at, point, target)
        return true
    }

    public func mouseDragged(_ view: LoomView, at point: CGPoint) -> Bool {
        guard let pressed else { return false }
        pointer = point
        if !dragging {
            guard hypot(point.x - pressed.point.x, point.y - pressed.point.y) >= 4 else { return true }
            dragging = true
            selection.begin(pressed.row, pressed.text, pressed.index, unit: .character)
        }
        reach(view)
        scroll(view)
        return true
    }

    public func mouseUp(_ view: LoomView, at point: CGPoint) -> Bool {
        guard let pressed else { return false }
        let dragged = dragging
        stop()
        if dragged {
            if selection.isEmpty { selection.clear() } else { onSelected?() }
        } else if let target = pressed.target, let (row, _, local) = text(in: view, at: point), row == pressed.row, history.target(row: row, at: local) == target {
            onTarget?(target, row)
        }
        return true
    }

    /// The press is something else's now.
    public func cancel() { stop() }

    private func stop() {
        pressed = nil
        dragging = false
        autoscroll.stop()
    }

    private func reach(_ view: LoomView) {
        guard let place = nearest(in: view, to: pointer) else { return }
        selection.extend(place.row, place.text, place.index)
    }

    /// The viewport's visible part, for scrolling while the pointer is past it (the host leaves out what covers it).
    public var visible: ((LoomView) -> CGRect)?

    private func scroll(_ view: LoomView) {
        autoscroll.follow(view, area: { [weak self] in self?.visible?($0) ?? $0.bounds }, pointer: { [weak self] in self?.pointer ?? .zero }) { [weak self, weak view] in
            guard let self, let view else { return }
            self.rows = nil
            self.reach(view)
        }
    }
}

/// A drag past the top or the bottom of the history scrolls it, faster the further the pointer is.
final class DragScroll {
    private var timer: Timer?

    func stop() { timer?.invalidate(); timer = nil }

    /// Called with each move of a drag; `moved` after each step.
    func follow(_ view: LoomView, area: @escaping (LoomView) -> CGRect, pointer: @escaping () -> CGPoint, moved: @escaping () -> Void) {
        let now = area(view)
        guard pointer().y < now.minY || pointer().y > now.maxY else { stop(); return }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self, weak view] _ in
            guard self != nil, let view else { return }
            let area = area(view), y = pointer().y, past = y < area.minY ? y - area.minY : max(0, y - area.maxY)
            if let list = view.listScroll() { view.scroll(list, by: min(max(past / 4, -24), 24)) }
            moved()
            LoomTransaction.flush()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}

/// The history rows' states (`ix` of chat.history.list.drawn.loom) come from several features: the checks of the
/// message selection, the selected text, the flash of a message jumped to. Each sets its own; a row gets them together.
public final class RowStates {
    private var parts: [(name: String, rows: [String: [String: Value]])] = []
    /// Gets the whole `ix`.
    public var onChange: ((Value) -> Void)?
    public init() {}

    /// A feature's rows by key; an empty dictionary takes them away. What was set later goes over what was before.
    public func set(_ name: String, _ rows: [String: [String: Value]]) {
        let index = parts.firstIndex { $0.name == name }
        if rows.isEmpty {
            guard let index else { return }
            parts.remove(at: index)
        } else if let index { parts[index].rows = rows } else { parts.append((name, rows)) }
        onChange?(value)
    }

    public var value: Value {
        var all: [String: [String: Value]] = [:]
        for part in parts { for (key, fields) in part.rows { all[key, default: [:]].merge(fields) { $1 } } }
        return .record(all.mapValues { .record($0) })
    }

    public static func fields(_ rows: [String: Value]) -> [String: [String: Value]] {
        rows.compactMapValues { if case let .record(fields) = $0 { return fields.dictionary } else { return nil } }
    }
}
