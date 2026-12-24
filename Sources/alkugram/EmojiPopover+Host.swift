import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// The emoji of the panel in a popover over a button (the Mac's PreviewSenderEmojies: `EmojiesController` in a popover), for a
/// field the panel is not beside: the caption of the preview before sending. It shares the panel's library, so the recent
/// emoji, the packs and the search are the same ones.
final class EmojiPopover {
    static let size = CGSize(width: 350, height: 300)
    let app: AppContext
    let page: LoomView
    private let frameView: LoomView, layer: FloatingHost
    private let control: EmbeddedView
    private(set) var isOpen = false
    private var frame = CGRect.zero, anchor = CGRect.zero
    private var entered = false, turn = 0
    /// Where an emoji goes: a custom one with its id.
    private var insert: ((String, Int64?) -> Void)?

    init(_ app: AppContext) {
        self.app = app
        page = makeEntertainmentView("entertainment.emojies")
        control = EmbeddedView(page)
        frameView = makeView("alkugram.emoji.popover")
        layer = FloatingHost(frameView) { CGRect(origin: .zero, size: $0) }
        page.hostedLayers = { entertainment.hostedLayer($0) }
        page.onScroll = { [weak page] element in page?.runtime.set("offset", .double(Double(element.scrollOffset.y))) }
        frameView.isHidden = true
        frameView.passesThroughUnpainted = true
        frameView.media = { [control] element, _ in element.style.image == "emojiPopover:page" ? control : nil }
        app.shell.overlays += [layer]

        // While it is open the page's requests are its own, not the panel's.
        let emoji = entertainment.onEmoji, scroll = entertainment.onScroll, top = entertainment.topEmojiRow
        entertainment.onEmoji = { [weak self] text in if let insert = self?.insert { insert(text, nil) } else { emoji?(text) } }
        entertainment.onScroll = { [weak self] tab, key, offset in
            if let self, self.isOpen, tab == "emoji" { self.page.scrollList(to: key, offset: offset) } else { scroll?(tab, key, offset) }
        }
        entertainment.topEmojiRow = { [weak self] in if let self, self.isOpen { self.page.topRow() } else { top?() } }

        let key = app.window.onKey
        app.window.onKey = { [weak self] event in
            guard let self, self.isOpen, event.keyCode == 53, !app.menu.isOpen else { return key?(event) ?? false }
            self.close()
            return true
        }
        let pointer = app.window.onDivider
        app.window.onDivider = { [weak self] event in
            self?.follow(event)
            return pointer?(event) ?? false
        }
        let resized = app.shell.onChatSize
        app.shell.onChatSize = { [weak self] size in resized?(size); self?.close() }
    }

    /// Takes a custom emoji of the panel's when open.
    func takes(_ id: Int64, _ alt: String) -> Bool {
        guard let insert else { return false }
        insert(alt, id)
        return true
    }

    /// Opens over a button (its frame in the window), or stays.
    func open(over anchor: CGRect, insert: @escaping (String, Int64?) -> Void) {
        guard !isOpen else { return }
        let bounds = app.shell.bounds.size
        self.anchor = anchor
        self.insert = insert
        frame = CGRect(x: max(6, min(anchor.maxX - Self.size.width + 20, bounds.width - Self.size.width - 6)), y: max(6, anchor.minY - Self.size.height - 6), width: Self.size.width, height: Self.size.height)
        entertainment.isWanted = true
        isOpen = true
        entered = false
        LiveRestyle.apply(appTheme.loomTheme, to: page)
        page.runtime.set("query", .string(""))
        page.runtime.set("selectedCategory", .string(""))
        page.runtime.set("activeTab", .string("recent"))
        // Over the modals, which come to the front when the first one opens.
        layer.removeFromSuperview()
        app.shell.addSubview(layer)
        layer.frame = app.shell.bounds
        layer.relayout()
        frameView.isHidden = false
        layout()
        LoomTransaction.flush()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        insert = nil
        layout()
        // The search is the panel's too.
        let searched = ["query", "selectedCategory"].contains { page.runtime.value(of: $0)?.asString?.isEmpty == false }
        if searched { entertainment.searchEmoji("", category: "") }
        app.after(0.25) { [weak self] in if let self { self.frameView.isHidden = !self.isOpen } }
    }

    private func layout() {
        frameView.runtime.set("w", .double(Double(app.shell.bounds.width)))
        frameView.runtime.set("h", .double(Double(app.shell.bounds.height)))
        frameView.runtime.set("p", .record(["open": .bool(isOpen), "x": .double(Double(frame.minX)), "y": .double(Double(frame.minY)), "w": .double(Double(frame.width)), "h": .double(Double(frame.height))]))
    }

    /// A press outside closes it, and so does the pointer once it was over the popover and left it, as the Mac's does.
    private func follow(_ event: LoomInputEvent) {
        guard isOpen, !app.menu.isOpen, [.leftMouseDown, .rightMouseDown, .mouseMoved].contains(event.type) else { return }
        let point = app.shell.convert(event.locationInWindow, from: nil), inside = frame.contains(point) || anchor.insetBy(dx: -4, dy: -8).contains(point)
        if inside {
            entered = true
            turn += 1
        } else if event.type != .mouseMoved {
            close()
        } else if entered {
            entered = false
            turn += 1
            let mine = turn
            app.after(0.3) { [weak self] in if let self, mine == self.turn, !self.app.menu.isOpen { self.close() } }
        }
    }
}

private(set) var emojiPopover: EmojiPopover?

func installEmojiPopover(_ app: AppContext, preview: PreviewHost) {
    let popover = EmojiPopover(app)
    emojiPopover = popover
    preview.showEmoji = { [weak preview] sender, view in
        guard let element = view.element(id: "emojiButton") else { return }
        let box = app.shell.convert(view.convert(view.absoluteFrame(element), to: nil), from: nil)
        popover.open(over: box) { [weak sender, weak preview] text, custom in
            guard let sender, preview?.sender === sender else { return }
            if let custom { sender.caption.insert(customEmoji: custom, alt: text) } else { sender.caption.insert(text) }
            LoomTransaction.flush()
        }
    }
    preview.onClose = { popover.close() }
    PointerScript.views["emoji"] = { [popover.page] }
}
