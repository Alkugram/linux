import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// The panel of custom emoji over a plain one just typed (input.swap.suggestions.loom), for the composer and captions.
/// Command line, demo mode: `--demo-premium --type "hi 🔥"`; `--pointer "swap/swap.#1"` picks the second.
@MainActor
final class EmojiSwapPanel {
    private let app: AppContext
    private let bubble: LoomView, list: LoomView
    private var owner: Owner?
    /// Typed an emoji while the packs were not read yet.
    private var waiting: Owner?
    private var items: [(id: Int64, alt: String)] = []
    private var query: ComposerQuery?
    private var asked: (emoji: String, chat: Int64)?
    private var rows = Value.null, placed = Value.null

    private struct Owner {
        let field: ComposerField, text: LoomComposerText
        let view: LoomView
        let id: String
    }

    init(_ app: AppContext) throws {
        self.app = app
        list = try app.makeView("input.swap.suggestions", libraries: Screens.declarations([]))
        bubble = try app.makeView("alkugram.chat.swap", libraries: Screens.declarations([]))
        let embedded = EmbeddedView(list)
        bubble.media = { element, _ in element.style.image == "swap:list" ? embedded : nil }
        bubble.passesThroughUnpainted = true
        app.addOverlay(bubble)
        PointerScript.views["swap"] = { [list] in [list] }
        entertainment.sets.watch { [weak self] in
            MainActor.assumeIsolated {
                // They come in batches.
                guard let self, let owner = self.owner ?? self.waiting else { return }
                self.asked = nil
                self.waiting = nil
                if owner.view.window != nil { self.update(owner) }
            }
        }
        list.onEmit = { [weak self] name, args in
            guard name == "select", let id = args.first?.asString.flatMap({ Int64($0) }) else { return }
            MainActor.assumeIsolated { self?.pick(id) }
        }
    }

    /// Follows a field from now on.
    func attach(_ field: ComposerField, _ text: LoomComposerText, view: LoomView, id: String) {
        let owner = Owner(field: field, text: text, view: view, id: id)
        let update: () -> Void = { [weak self, weak view] in
            MainActor.assumeIsolated { if view != nil { self?.update(owner) } }
        }
        field.onChange { _ in update() }
        field.onSelection(update)
        let updated = view.onUpdate
        view.onUpdate = { [weak self, weak view] metrics in
            updated?(metrics)
            MainActor.assumeIsolated { if let self, self.query != nil, self.owner?.view === view { self.layout() } }
        }
    }

    func close(_ view: LoomView? = nil) {
        if let view, owner?.view !== view { return }
        owner = nil
        query = nil
        items = []
        asked = nil
        layout()
    }

    private func update(_ owner: Owner) {
        guard let chat = app.pane.writeChatId ?? app.account.store.myId, let query = EmojiSwap.query(owner.field.content, selection: owner.field.selection) else {
            return close(owner.view)
        }
        if asked?.emoji != query.text || asked?.chat != chat {
            items = EmojiSwap.items(query.text, chat: chat, panel: entertainment)
            asked = (query.text, chat)
        }
        guard !items.isEmpty else {
            close(owner.view)
            // The packs are read when they are first needed: here, or by the emoji panel.
            if EmojiSwap.isOffered(chat, panel: entertainment) {
                waiting = owner
                entertainment.sets.loadPacks()
            }
            return
        }
        self.owner = owner
        self.query = query
        let rows = Value.list(items.map { .record(["id": .string(String($0.id)), "media": .string(CustomEmoji.media($0.id, alt: $0.alt)), "label": .string($0.alt)]) })
        if rows != self.rows {
            self.rows = rows
            _ = list.handle("update", [rows])
        }
        layout()
    }

    private func layout() {
        var record: [String: Value] = ["open": .bool(false), "x": .double(0), "y": .double(0), "w": .double(50), "path": .string("")]
        if let owner, let query, owner.view.window != nil, let field = owner.view.textInputResponder(id: owner.id) as? LoomPlatformView {
            let frame = owner.view.convert(field.bounds, from: field)
            // Not over a line that is scrolled out of the field.
            if let rect = owner.text.editing.rects(for: NSRange(query.range)).last, rect.midY > frame.minY, rect.midY < frame.maxY {
                let box = app.shell.convert(owner.view.convert(rect, to: nil), from: nil)
                let place = EmojiSwap.place(items.count, over: Double(box.midX), width: Double(app.shell.bounds.width))
                record = ["open": .bool(true), "x": .double(place.x), "y": .double(Double(box.minY) - 50), "w": .double(place.w),
                          "path": .string(EmojiSwap.bubble(width: place.w, notch: place.notch))]
            }
        }
        let value = Value.record(LoomRecord(record))
        guard value != placed else { return }
        placed = value
        if record["open"] == .bool(true), app.modals.isOpen {
            // Over the modal whose caption it belongs to.
            bubble.removeFromSuperview()
            app.shell.addSubview(bubble)
            bubble.frame = app.shell.bounds
        }
        bubble.runtime.set("p", value)
        app.after(0) {}
    }

    private func pick(_ id: Int64) {
        guard let owner, let query, let item = items.first(where: { $0.id == id }), EmojiSwap.query(owner.field.content, selection: owner.field.selection) == query else { return }
        let new = EmojiSwap.replaced(owner.field.content, query, with: id)
        owner.field.apply(new.content, selection: new.caret..<new.caret)
        owner.field.focus()
        entertainment.used(custom: id, alt: item.alt)
        close()
        LoomTransaction.flush()
    }
}

nonisolated(unsafe) var emojiSwap: EmojiSwapPanel?

@MainActor
func installEmojiSwap(_ app: AppContext, input: LoomView) {
    do {
        let panel = try EmojiSwapPanel(app)
        emojiSwap = panel
        if let text = app.pane.field.source as? LoomComposerText { panel.attach(app.pane.field, text, view: input, id: "chat.input.text") }
    } catch { print("alkugram: emoji over the field: \(error)") }
}
