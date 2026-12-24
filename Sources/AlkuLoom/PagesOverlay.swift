import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// Settings pages over another screen (the proxy over the sign-in, where there is no Settings column): the page fills
/// the window, as the Mac slides it in, in a column as wide as its cards need.
public final class PagesOverlay: LoomCoreView {
    public let pages: SettingsDetailView
    private let fill: LoomView

    /// `fill`: the page background (`alkugram.pages.fill`).
    public init(pages: SettingsDetailView, fill: LoomView) {
        self.pages = pages
        self.fill = fill
        super.init(frame: .zero)
        addSubview(fill)
        addSubview(pages)
    }

    public required init?(coder: NSCoder) { nil }

    public override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        fill.frame = CGRect(origin: .zero, size: newSize)
        pages.frame = CGRect(origin: .zero, size: newSize)
    }

    /// Follows its new superview's size.
    public func cover(_ view: LoomCoreView) {
        if superview !== view { view.addSubview(self) }
        frame = view.bounds
    }
}
