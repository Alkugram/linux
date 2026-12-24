import AlkuCore
import AlkuDesktop
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// Spelling in the composer (Settings ▸ General): dots under misspelled words, what the dictionary offers for one in the
/// field's menu, and the correction of a slip as its word ends. Off by default, as on the Mac.
@MainActor
final class ComposerSpelling {
    private let app: AppContext
    private unowned let view: LoomView
    private let text: LoomComposerText
    private let field: ComposerField
    let checker: SpellChecker
    private var mistakes: [Range<Int>] = []
    private var shown = Value.list([])
    private var last = ""
    private var timer: Timer?
    /// Corrected in this message: undoing a correction keeps the word.
    private var corrected: Set<String> = []

    private var marks: Bool { LocalSettings.shared.bool("general.spellWhileTyping") }
    private var corrects: Bool { LocalSettings.shared.bool("general.spellAuto") }

    init(_ app: AppContext, view: LoomView, text: LoomComposerText, checker: SpellChecker) {
        self.app = app
        self.view = view
        self.text = text
        self.checker = checker
        field = app.pane.field
        field.onChange { [weak self] content in MainActor.assumeIsolated { self?.changed(content) } }
        field.onSelection { [weak self] in MainActor.assumeIsolated { self?.later() } }
        let updated = view.onUpdate
        view.onUpdate = { [weak self] metrics in updated?(metrics); MainActor.assumeIsolated { self?.draw() } }
        let general = app.settings.onGeneral
        app.settings.onGeneral = { [weak self] name in general?(name); if name.hasPrefix("spell") { MainActor.assumeIsolated { self?.check() } } }
    }

    private func changed(_ content: FormattedText) {
        let before = last
        last = content.text
        if content.isEmpty { corrected = [] }
        // Marks move with the text at once and are looked over a moment later.
        if !mistakes.isEmpty { mistakes = marks ? find(content) : [] }
        draw()
        later()
        if corrects { finishWord(content, before) }
    }

    private func later() {
        timer?.invalidate()
        guard marks || !mistakes.isEmpty else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
    }

    private func check() {
        mistakes = marks ? find(text.content) : []
        draw()
        LoomTransaction.flush()
    }

    private func find(_ content: FormattedText) -> [Range<Int>] {
        // Code, links, mentions and emoji are not words.
        let skipped = content.runs.filter {
            switch $0.style {
            case .code, .pre, .link, .mention, .customEmoji, .date: return true
            default: return false
            }
        }
        return checker.mistakes(in: content.text, caret: text.selection.upperBound).filter { word in !skipped.contains { $0.range.overlaps(word) } }
    }

    /// A row of dots under each word, over the field.
    private func draw() {
        var dots: [Value] = []
        if !mistakes.isEmpty, let shown = view.textInputResponder(id: "chat.input.text") as? LoomPlatformView {
            let frame = view.convert(shown.bounds, from: shown), length = text.editing.text.utf16.count
            for word in mistakes where word.upperBound <= length {
                for rect in text.editing.rects(for: NSRange(word)) where rect.minY > frame.minY - 4 && rect.maxY < frame.maxY + 4 && rect.width >= 2 {
                    let count = max(1, Int((rect.width + 2) / 4))
                    let path = (0..<count).map { "M\($0 * 4) 0 H\($0 * 4 + 2) V2 H\($0 * 4) Z" }.joined(separator: " ")
                    dots.append(.record(["x": .double(Double(rect.minX)), "y": .double(Double(rect.maxY) - 1), "w": .int(count * 4 - 2), "p": .string(path), "c": .string(app.palette["redUI"].hex)]))
                }
            }
        }
        guard .list(dots) != shown else { return }
        shown = .list(dots)
        view.runtime.set("spell", shown)
    }

    private func finishWord(_ content: FormattedText, _ before: String) {
        let units = Array(content.text.utf16), caret = text.selection.upperBound
        guard text.selection.isEmpty, units.count == before.utf16.count + 1, caret > 1, caret <= units.count,
              let typed = Unicode.Scalar(units[caret - 1]), CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.!?;:)")).contains(typed),
              let word = SpellChecker.words(in: content.text).last(where: { $0.upperBound == caret - 1 }) else { return }
        let wrong = content.slice(word.lowerBound, word.upperBound)
        guard wrong.runs.isEmpty, !corrected.contains(wrong.text), let right = checker.correction(for: wrong.text) else { return }
        corrected.insert(wrong.text)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.text.content.text == content.text else { return }
            self.replace(word, right)
            let end = caret + right.utf16.count - word.count
            self.text.selection = end..<end
            LoomTransaction.flush()
        }
    }

    private func replace(_ word: Range<Int>, _ right: String) {
        let styles = text.content.slice(word.lowerBound, word.upperBound).runs.filter { $0.range == 0..<word.count }.map(\.style)
        text.replace(word, with: FormattedText(right, runs: styles.map { TextRun($0, 0..<right.utf16.count) }))
    }

    // MARK: The field's menu

    /// What the menu offers for the word at the caret: its corrections, then to learn it or let it be.
    func items(at offset: Int) -> [MenuItem] {
        guard marks, let word = find(text.content).first(where: { $0.contains(offset) || $0.upperBound == offset }) else { return [] }
        let found = checker.suggestions(for: text.content.slice(word.lowerBound, word.upperBound).text).prefix(5)
        return found.map { MenuItem("spell:=" + $0, "", $0) }
            + (found.isEmpty ? [] : [.separator]) + [ MenuItem("spell:ignore", "AlkuGram.Spelling.Ignore", "Ignore Spelling"), MenuItem("spell:learn", "AlkuGram.Spelling.Learn", "Learn Spelling"), .separator]
    }

    func pick(_ id: String, at offset: Int) {
        guard id.hasPrefix("spell:"), let word = find(text.content).first(where: { $0.contains(offset) || $0.upperBound == offset }) else { return }
        let wrong = text.content.slice(word.lowerBound, word.upperBound).text
        switch id.dropFirst(6) {
        case "ignore": checker.ignore(wrong)
        case "learn": checker.learn(wrong)
        case let choice where choice.hasPrefix("="):
            replace(word, String(choice.dropFirst()))
            let end = word.lowerBound + choice.dropFirst().utf16.count
            text.selection = end..<end
        default: return
        }
        check()
    }
}

private(set) var composerSpelling: ComposerSpelling?

/// `--spelling`: both switches on, for demo shots.
@MainActor
func installSpelling(_ app: AppContext, input: LoomView) {
    let checker = SpellChecker(languages: SpellChecker.languages(app: app.strings.packId))
    app.settings.spellingLanguages = checker.dictionaries.map(\.language)
    if app.demo != nil, app.flag("--spelling") { for key in ["general.spellWhileTyping", "general.spellAuto"] { LocalSettings.shared.set(key, true) } }
    guard !checker.dictionaries.isEmpty, let text = app.pane.field.source as? LoomComposerText else { return }
    composerSpelling = ComposerSpelling(app, view: input, text: text, checker: checker)
}
