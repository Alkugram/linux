import AlkuTheme
import Foundation
import LoomPlatform
import LoomUI
import LoomUICore

extension ChatHistoryLibrary {
    /// Another palette (Settings ▸ Appearance): the bubbles' fills are drawn again and the rows rebuilt.
    public func setPalette(_ palette: Palette) {
        self.palette = palette
        gradientImage = nil
        incomingFill = nil
        setNeedsUpdate()
    }
}

public enum LiveRestyle {
    /// Every Loom view under `root`, for giving them a new theme.
    public static func loomViews(in root: LoomCoreView) -> [LoomView] {
        var result: [LoomView] = []
        var queue: [LoomCoreView] = [root]
        while let view = queue.popLast() {
            if let loom = view as? LoomView { result.append(loom) }
            queue.append(contentsOf: view.subviews)
        }
        return result
    }

    /// Reads every `l10n` again (the language changed) and draws the view again.
    public static func relocalize(_ view: LoomView) {
        view.runtime.refreshEnvironment()
        view.runtime.invalidateAllLayout()
        view.updateNow()
    }

    /// Gives a view a theme and draws it again in full.
    public static func apply(_ theme: LoomTheme, to view: LoomView) {
        view.performPresentationUpdate { view.theme = theme }
    }
}
