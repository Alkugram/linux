import Foundation

/// What is open right of the chat list, one page over another, as the Mac's root navigation has it
/// (MajorNavigationController with ChatController as its major class): a profile covers the chat it came from, a profile
/// opened from that one covers it in turn, and Back takes off one page at a time. A chat chosen in the list is alone
/// there: whatever was open closes. docs/profile-navigation.md has the whole table.
public struct PaneNavigation: Equatable {
    public enum Page: Equatable {
        case chat(Int64)
        /// `fromChat`: opened from the header of that very chat.
        case profile(Int64, fromChat: Bool)
        /// Settings' pages, from this one of their stack on (0: a section; more: a form over a profile).
        case settings(from: Int)

        var isSettings: Bool { if case .settings = self { true } else { false } }
        var isProfile: Bool { if case .profile = self { true } else { false } }
        var peer: Int64? {
            switch self {
            case .chat(let id): id
            case .profile(let id, _): id
            case .settings: nil
            }
        }
    }
    public private(set) var pages: [Page] = []
    /// Another tab was chosen with one's own profile over a section: the section waits under it.
    private var leftSettings = false

    public init() {}

    public var top: Page? { pages.last }
    /// The chat on top or next under what covers it.
    public var chat: Int64? { pages.reversed().lazy.compactMap { if case .chat(let id) = $0 { id } else { nil } }.first }
    public var profiles: [ProfileLibrary.Entry] { pages.compactMap { if case let .profile(peer, fromChat) = $0 { .init(peer: peer, fromChat: fromChat) } else { nil } } }
    public var hasSettings: Bool { pages.contains(where: \.isSettings) }
    /// The profile on top lies over a Settings page, not over a chat.
    public var isOverSettings: Bool {
        guard top?.isProfile == true, let settings = pages.lastIndex(where: \.isSettings) else { return false }
        return !pages[settings...].contains { if case .chat = $0 { true } else { false } }
    }

    // MARK: Opening

    /// A chat chosen in the list, in a notification, …: nothing stays under or over it (navigateToChat).
    public mutating func openChat(_ id: Int64) { pages = [.chat(id)]; leftSettings = false }

    /// A chat opened from what is shown (Message on a profile, a common group, a link): Back leads back here
    /// (ChatAdditionController).
    public mutating func pushChat(_ id: Int64) {
        guard top != .chat(id) else { return }
        pages.append(.chat(id))
    }

    /// PeerInfoController.push: false when that profile is on top already (the Mac shakes it).
    public mutating func openProfile(_ peer: Int64) -> Bool {
        if case .profile(peer, _) = top { return false }
        pages.append(.profile(peer, fromChat: top == .chat(peer)))
        return true
    }

    /// A section of Settings: over the chat or profile that was open, in place of the section before. Coming back to
    /// Settings, it lies over one's own profile when that had stayed (updateTabNavigation pushes General on top).
    public mutating func openSettings() {
        if leftSettings { drop(where: \.isSettings); leftSettings = false } else if let first = pages.firstIndex(where: \.isSettings) { pages.removeSubrange(first...) }
        pages.append(.settings(from: 0))
    }

    /// A Settings page over a profile (Edit of one's own).
    public mutating func pushSettings(from depth: Int) { pages.append(.settings(from: depth)) }

    // MARK: Closing

    /// Takes the top page off.
    @discardableResult
    public mutating func back() -> Page? { pages.popLast() }

    /// Another tab of the main window: back to the topmost chat or profile (MainViewController.updateTabNavigation).
    /// One's own profile stays with the section it was opened from under it: Back shows that one first.
    public mutating func leaveSettings() {
        while pages.last?.isSettings == true { pages.removeLast() }
        leftSettings = hasSettings
    }

    public mutating func closeProfiles() { drop(where: \.isProfile) }

    /// The chat was deleted or left. The one shown last, also with a profile over it, or its profile on top: everything
    /// closes (LeaveChatActions, removeConfirmedChat: globalPeerHandler). Further down its pages are taken out, so that Back
    /// does not lead to them.
    public mutating func remove(_ id: Int64) {
        if top?.peer == id || chat == id { close() } else { drop { $0.peer == id } }
    }

    public mutating func close() { pages = []; leftSettings = false }

    private mutating func drop(where gone: (Page) -> Bool) {
        var left: [Page] = []
        for page in pages where !gone(page) && left.last != page { left.append(page) }
        pages = left
    }
}
