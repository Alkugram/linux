import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// Draws the custom emoji of a composer's field: the field keeps room for each (`LoomComposerText.emojiSize`), and the
/// document shows the sticker (`CustomEmoji`) there, from its state `emo`. Those scrolled out of the field are left out.
final class ComposerEmoji {
    private unowned let view: LoomView
    private let text: LoomComposerText, id: String
    private var shown = Value.list([])

    init(_ text: LoomComposerText, view: LoomView, id: String = "chat.input.text") {
        self.text = text
        self.id = id
        self.view = view
    }

    func update() {
        let value = places()
        guard value != shown else { return }
        shown = value
        view.runtime.set("emo", value)
    }

    private func places() -> Value {
        let content = text.content, emoji = content.runs.compactMap { run -> (range: Range<Int>, id: Int64)? in
            if case let .customEmoji(id) = run.style { return (run.range, id) } else { return nil }
        }
        guard !emoji.isEmpty, let field = view.textInputResponder(id: id) as? LoomPlatformView else { return .list([]) }
        let frame = view.convert(field.bounds, from: field), side = Double(LoomComposerText.emojiSize.width)
        return .list(emoji.compactMap { emoji in
            guard let rect = text.editing.rects(for: NSRange(emoji.range)).first, rect.minY > frame.minY - 4, rect.maxY < frame.maxY + 4 else { return nil }
            return .record(["n": .string(CustomEmoji.media(emoji.id, alt: content.slice(emoji.range.lowerBound, emoji.range.upperBound).text)),
                            "x": .double(Double(rect.midX) - side / 2), "y": .double(Double(rect.midY) - side / 2), "s": .double(side)])
        })
    }
}
