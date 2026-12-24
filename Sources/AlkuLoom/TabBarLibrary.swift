import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// Feeds Telegram for macOS's `main.tabbar.loom`, the glass tab capsule floating at the bottom of the chat list, with
/// the tabs MainViewController builds: contacts, calls, chats, news, settings. Only Chats has a page on Linux yet;
/// picking another tab keeps Chats shown. The icons are the Mac's Lottie animations (TabAnimationLayer).
public final class TabBarLibrary {
    private var palette: Palette

    public func setPalette(_ palette: Palette) { self.palette = palette }
    /// The Chats tab's number: shown while the folders are not at the left (removeWhenSidebar). The Settings tab has the other
    /// accounts', and with several accounts the picture of this one (TabAllBadgeItem).
    public var unread: () -> Int = { 0 }
    public var othersUnread: () -> Int = { 0 }
    public var accountPicture: () -> String? = { nil }
    private var lastBadges = ""
    /// Draws the tabs again when a number or the picture changed.
    public func updateBadges() {
        let badges = "\(unread()):\(othersUnread()):\(accountPicture() ?? "")"
        guard badges != lastBadges else { return }
        lastBadges = badges
        onTabs?(tabsEvent())
    }

    private let strings: Strings
    private let scale: Double
    private struct WeakLayer { weak var layer: TabAnimationLayer? }
    private var layers: [String: WeakLayer] = [:]
    public private(set) var selected = 2

    public init(palette: Palette, strings: Strings, scale: Double) {
        self.palette = palette
        self.strings = strings
        self.scale = scale
    }

    /// The tabs' keys, in the host's order (the `tabs` event's items).
    public static let keys = ["contacts", "calls", "chats", "news", "settings"]
    /// Whether Telegram offers News to this account (`is_newsfeed_available`): the tab is there only then, as on the Mac.
    nonisolated(unsafe) public static var offersNews = false
    /// The tabs shown: General may hide Contacts and Calls.
    public static var shown: [String] { keys.filter { $0 == "news" ? offersNews : !["contacts", "calls"].contains($0) || LocalSettings.shared.bool("general.\($0)Tab") } }
    /// Told the newly selected tab's key.
    public var onSelect: ((String) -> Void)?
    /// Told the `tabs` event's arguments again after the selection changed (the document redraws the capsule).
    public var onTabs: (([Value]) -> Void)?
    public var selectedKey: String { TabBarLibrary.keys[selected] }

    public func install(into libraries: LoomLibraries) {
        libraries.implementAction("mainTabBar.select") { [weak self] args, call in
            if let index = args.first?.asInt, Self.shown.indices.contains(index) { self?.select(Self.shown[index]) }
            call.reply()
        }
        libraries.implementAction("mainTabBar.selectKey") { [weak self] args, call in
            if let key = args.first?.asString { self?.select(key) }
            call.reply()
        }
        for name in ["menuPick", "menuHover"] {
            libraries.implementAction("mainTabBar." + name) { _, call in call.reply() }
        }
    }

    /// A tab's animation, for the document's `Media(tab.lottie)`.
    public func hostedLayer(_ element: Element) -> LoomHostedLayer? {
        guard element.style.image.hasPrefix(TabAnimationLayer.prefix) else { return nil }
        let key = String(element.style.image.dropFirst(TabAnimationLayer.prefix.count))
        guard let layer = TabAnimationLayer.path(key).map(TabAnimationLayer.init) else { return nil }
        layers[key] = WeakLayer(layer: layer)
        return layer
    }

    /// Selects the tab with this key (an unknown key does nothing).
    public func select(_ key: String) {
        guard let index = TabBarLibrary.keys.firstIndex(of: key) else { return }
        select(index: index)
    }

    private func select(index: Int) {
        guard TabBarLibrary.keys.indices.contains(index) else { return }
        let changed = index != selected
        selected = index
        onTabs?(tabsEvent())
        if changed { layers[TabBarLibrary.keys[index]]?.layer?.play() }
        if changed { onSelect?(TabBarLibrary.keys[index]) }
    }

    /// The `tabs` event's arguments.
    public func tabsEvent() -> [Value] {
        func tab(_ key: String, _ title: String) -> Value {
            let badge = key == "chats" ? unread() : key == "settings" ? othersUnread() : 0
            return .record(["key": .string(key), "id": .string(key), "title": .string(title), "lottie": .string(TabAnimationLayer.prefix + key), "unreadCount": .int(badge), "globalBadge": .bool(key == "chats" || key == "settings"),
                     "avatar": (key == "settings" ? accountPicture() : nil).map(Value.string) ?? .null])
        }
        let all: [Value] = [
            tab("contacts", strings("Contacts.ContacsSeparator", fallback: "Contacts")),
            tab("calls", strings("PrivacySettings.VoiceCalls", fallback: "Calls")),
            tab("chats", strings("PeerList.Title.Chats", fallback: "Chats")),
            tab("news", strings("ChatList.TitleFeed", fallback: "Feed")),
            tab("settings", strings("Telegram.LayoutAccountController", fallback: "Settings")),
        ]
        let shown = Self.shown
        let items = zip(Self.keys, all).filter { shown.contains($0.0) }.map(\.1)
        let colors: Value = .record([
            "globalFill": .string(palette[palette.isMonochrome ? "badge" : "redUI"].hex),
            "globalInk": .string(palette.isMonochrome ? palette.underSelectedColor.hex : "#ffffff"),
            "localFill": .string(palette["redUI"].hex), "localInk": .string("#ffffff"),
        ])
        return [.list(items), .int(shown.firstIndex(of: selectedKey) ?? shown.firstIndex(of: "chats") ?? 0), .bool(false), .bool(false), .num(scale), .string(Numbers.locale.decimalSeparator ?? "."), colors]
    }
}
