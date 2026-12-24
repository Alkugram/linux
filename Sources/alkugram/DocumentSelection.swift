import AlkuCore
import Foundation
import LoomPlatform
import LoomUI

/// Texts of other documents that can be selected (`.selectable()`: an article in Instant View, a profile's rows): Loom
/// selects in one text and copies it with Ctrl+C. This adds what Linux expects besides: the selection is what the middle
/// button pastes, a copy can be pasted here at once, and a press elsewhere in the window ends it.
@MainActor
enum DocumentSelection {
    private static weak var selected: LoomView?

    /// Every pointer event of a window, before the window handles it.
    static func pointer(_ event: LoomInputEvent, in root: LoomCoreView) {
        guard event.type == .leftMouseDown || event.type == .leftMouseUp else { return }
        let under = view(at: event.locationInWindow, in: root)
        if event.type == .leftMouseDown {
            if let selected, selected !== under { selected.clearTextSelection(); self.selected = nil }
            under?.copyAttributedText = { text in TextClipboard.copy(text.string); return true }
            return
        }
        // Once the view has taken the event.
        DispatchQueue.main.async {
            guard let under, under !== historyView, let text = under.selectedText, !text.isEmpty else { return }
            selected = under
            TextClipboard.setPrimary(FormattedText(text))
            if app.demo != nil { print("alkugram: selected text: \(text)") }
        }
    }

    private static func view(at point: CGPoint, in root: LoomCoreView) -> LoomView? {
        var view = root.hitTest(root.convert(point, from: nil))
        while let now = view {
            if let loom = now as? LoomView { return loom }
            view = now.superview
        }
        return nil
    }
}
