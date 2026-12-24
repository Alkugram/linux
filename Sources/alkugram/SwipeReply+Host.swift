import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// Two fingers to the left over a message answer it (SwipeReply.swift); the arrow stands over the history, cut at its edges.
func installSwipeReply(_ app: AppContext, view: LoomView) {
    guard let arrow = try? app.makeView("alkugram.chat.swipe", libraries: LoomLibraries()) else { return }
    let over = SwipeLayer(arrow)
    app.addOverlay(over)
    let swipe = SwipeReply(app.historyMotion, history: app.history, arrow: arrow) { [unowned app] id in _ = app.actions.doubleClicked(id, "reply") }
    let before = app.window.onDivider
    app.window.onDivider = { [unowned app, unowned view] event in
        if before?(event) == true { return true }
        guard event.type == .scrollWheel else { return false }
        return swipe.scroll(event) {
            let shell = app.shell, place = shell.convert(event.locationInWindow, from: nil)
            // As the pointer's hit tests: past the catcher of dropped files, which lies over the chat.
            ShellView.pointerEvents += 1
            defer { ShellView.pointerEvents -= 1 }
            // Only where the history itself is under the pointer.
            guard shell.chatFrame.contains(place), !app.modals.isOpen, app.actions.selected == nil, app.pane.canWrite, let hit = shell.hitTest(place) else { return nil }
            var node: LoomCoreView? = hit
            while let current = node, current !== view { node = current.superview }
            guard node != nil else { return nil }
            over.frame = shell.convert(view.bounds, from: view)
            guard let row = view.row(at: view.convert(event.locationInWindow, from: nil)), let id = app.history.messageId(forRow: row), let chat = app.history.chatId,
                  let message = app.account.history.messages(chat).first(where: { $0.id == id }), !message.isService, message.deletedAt == nil else { return nil }
            return row
        }
    }
}

private final class SwipeLayer: LoomCoreView {
    private let content: LoomView
    init(_ content: LoomView) {
        self.content = content
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(content)
    }
    required init?(coder: NSCoder) { nil }
    override func setFrameSize(_ size: CGSize) { super.setFrameSize(size); content.frame = CGRect(origin: .zero, size: size) }
    override func hitTest(_ point: CGPoint) -> LoomCoreView? { nil }
}

extension LoomView {
    /// The key of the history's row at a point of the view.
    func row(at point: CGPoint) -> Int? {
        for row in runtime.lazyForEaches.first?.children ?? [] where HistoryMotion.place(of: row, self).contains(point) {
            if let key = runtime.rowKey(of: row)?.asDouble { return Int(key) }
        }
        return nil
    }
}
