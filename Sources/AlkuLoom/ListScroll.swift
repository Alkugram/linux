import Foundation
import LoomCore
import LoomUI

extension LoomView {
    /// The document's list: the vertical scroll view with the most in it. `firstScroll()` is often a strip of tabs.
    public func listScroll() -> Element? {
        var best: Element?
        func visit(_ element: Element) {
            if element.kind == .scroll, element.maxScrollOffset > max(0, best?.maxScrollOffset ?? 0) { best = element }
            for child in element.children { visit(child) }
        }
        visit(runtime.root)
        return best
    }

    /// Scrolls the list so that the row with this key is `offset` points under its top, once: the user scrolls on from
    /// there. (`setScrollPosition` moves only when something else makes the view lay out, and holds the list there.)
    /// `then`: told once it stands there with its rows laid out.
    /// `animated`: glides there, as the Mac's panels do, and is put right at the end.
    public func scrollList(to key: Value, offset: CGFloat, animated: Bool = false, then: (() -> Void)? = nil) {
        // Rows that were never on screen have guessed heights: once they are laid out, a second and third look correct it.
        func step(_ left: Int, animated: Bool) {
            guard let scroll = listScroll(), let y = place(of: key, in: scroll) else { return }
            let target = min(max(0, y - offset), scroll.maxScrollOffset)
            let next = { if left > 0 { DispatchQueue.main.async { step(left - 1, animated: false) } } else { then?() } }
            if animated, abs(target - scroll.scrollOffset.y) > 0.5 {
                return self.scroll(scroll, toOffset: target, animated: true) { done in if done { next() } else { then?() } }
            }
            if abs(target - scroll.scrollOffset.y) > 0.5 { self.scroll(scroll, toOffset: target, animated: false) }
            next()
        }
        step(2, animated: animated)
    }

    private func place(of key: Value, in scroll: Element) -> CGFloat? {
        for rows in runtime.lazyForEaches {
            guard let index = runtime.lazyIndex(of: key, in: rows), index < rows.rowOffsets.count, let list = rows.layoutParent else { continue }
            var y = list.style.padding.top + rows.rowOffsets[index]
            var node = list
            while node !== scroll {
                y += node.frame.minY
                guard let parent = node.layoutParent else { break }
                node = parent
            }
            if node === scroll { return y }
        }
        return nil
    }

    /// The key of the row at the top of the list, as laid out (the heights a library counts with are estimates).
    public func topRow() -> String? {
        listScroll().flatMap { scrollPosition(of: $0) }?.key.asString
    }
}
