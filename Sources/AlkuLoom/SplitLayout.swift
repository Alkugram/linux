import Foundation

/// How the main window splits into the folders column, the chat list and the chat, by the Mac's rules (LoomSplitView and
/// ApplicationContext's delegate of it).
public struct SplitLayout: Equatable {
    public enum State: String {
        /// One column: the list, or what is open over it.
        case single
        case dual
        /// The list made so narrow that only the avatars are left (the Mac's `minimisize`).
        case compact
    }

    /// The least room for the list and the chat side by side; below it the window has one column (`collapseToSingle`).
    static let dualWidth: CGFloat = 650
    static let compactWidth: CGFloat = 90
    public static let defaultListWidth: CGFloat = 300
    /// What dragging the divider leaves to the chat, and what a narrower window does (`available - 350`).
    static let chatWidth: CGFloat = 380
    static let leastChatWidth: CGFloat = 350

    public var width: CGFloat = 0
    /// The folders column's width, 0 without one.
    public var folders: CGFloat = 0
    /// The list's width as the user left it: a narrow window shows less of it and a wide one all of it again.
    public var preferred: CGFloat = SplitLayout.defaultListWidth
    /// The user's choice of the narrow list; it holds at any window width.
    public var isCompact = false

    public init(width: CGFloat = 0, folders: CGFloat = 0, preferred: CGFloat = SplitLayout.defaultListWidth, isCompact: Bool = false) {
        self.width = width
        self.folders = folders
        self.preferred = preferred
        self.isCompact = isCompact
    }

    /// In one column a list beside the folders stands 8 in from every side (ApplicationContext.updateSplitChrome).
    public var listInset: CGFloat { state == .single && folders > 0 ? 8 : 0 }

    var room: CGFloat { max(0, width - folders) }

    public var state: State { isCompact ? .compact : room >= Self.dualWidth ? .dual : .single }

    public var listWidth: CGFloat {
        switch state {
        case .single: return max(0, room - 2 * listInset)
        case .compact: return min(Self.compactWidth, room)
        case .dual: return max(0, min(preferred, room - Self.leastChatWidth))
        }
    }

    /// The least the window can be (updateMinMaxWindowSize).
    public var minimumSize: CGSize { CGSize(width: Self.chatWidth + folders + (isCompact ? 70 : 0), height: 550) }

    /// The divider dragged to `x`: the list's width between 300 and what leaves the chat 380; at the window's left edge the
    /// list snaps to its avatars, and any drag that ends right of there gives it its width back.
    public mutating func drag(to x: CGFloat) {
        if !isCompact {
            preferred = max(Self.defaultListWidth, min(max(x - folders, Self.defaultListWidth), room - Self.chatWidth)).rounded()
        }
        isCompact = isCompact ? x < 100 : x <= 100
    }

    /// Something at the chat's right, `asked` wide: beside the chat while that keeps its 380, else over it, where it leaves
    /// 56 points of the chat to click on (LoomSplitView's trailingContentWidth).
    static func fits(_ asked: CGFloat, in pane: CGFloat) -> Bool { pane - asked >= chatWidth }
    static func overlayWidth(_ asked: CGFloat, in pane: CGFloat) -> CGFloat { min(asked, max(0, pane - 56)) }
}
