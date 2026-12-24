import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// A bot's widget in place of its profile (PeerInfoController+BotProfileWidget): a card over the page, the bot's name in
/// the bar, and a "…" with what the profile's buttons do.
extension ProfileLibrary {
    /// The bot's widget, whether or not its profile is shown instead.
    public var botWidget: BotWidget? {
        guard kind == .bot, let bot = userId, widgets?.isOn == true, BotWidgets.allows(.profile(bot: bot)) else { return nil }
        return BotWidget(bot: bot, info: fullInfo?.object("bot_info"))
    }

    /// The widget that is shown now.
    var shownWidget: BotWidget? { showsBotInfo ? nil : botWidget }

    /// View Info and View Widget.
    public func showBotInfo(_ on: Bool) {
        guard on != showsBotInfo else { return }
        showsBotInfo = on
        publishNow()
    }

    /// What the bar shows of it: {name, username, avatar, shown}, or null.
    var widgetRecord: Value {
        guard let bot = userId, botWidget != nil, let user = account.store.users[bot] else { return .null }
        let name = Self.username(user.raw) ?? user.username ?? ""
        return .record(["shown": .bool(!showsBotInfo), "name": .string(user.name), "username": .string(name.isEmpty ? "" : "@" + name),
                        "avatar": .string(avatars.name(forUser: user, id: bot, size: 32)), "menu": .string(strings("PeerInfo.Action.More", fallback: "More"))])
    }

    /// BotProfileWidgetPolicy.menuItems, without Invite to Bot: TDLib has no request for it.
    public var widgetMenu: [MenuItem] {
        guard let bot = userId else { return [] }
        var items = [showsBotInfo ? MenuItem("viewWidget", "BotProfileWidget.ViewWidget", "View Widget", icon: "menu_apps") : MenuItem("viewInfo", "BotProfileWidget.ViewInfo", "View Info", icon: "menu_show_info"),
                     MenuItem("message", "BotProfileWidget.OpenChat", "Open Chat", icon: "menu_show_message"),
                     MenuItem("search", "BotProfileWidget.Search", "Search", icon: "menu_search")]
        guard bot != account.store.myId else { return items }
        if let chat { items.append(chat.muted ? MenuItem("unmute", "PeerInfo.Action.Unmute", "Unmute", icon: "menu_unmuted") : MenuItem("mute", "PeerInfo.Action.Mute", "Mute", icon: "menu_mute")) }
        if shareLink() != nil { items.append(MenuItem("share", "PeerInfo.Action.Share", "Share", icon: "menu_forward")) }
        items.append(MenuItem("privacy", "BotProfileWidget.PrivacyPolicy", "Privacy Policy", icon: "menu_show_info"))
        items.append(MenuItem("report", "PeerInfo.Action.Report", "Report", icon: "menu_report"))
        items.append(.separator)
        items.append(isBlocked ? MenuItem("unblock", "PeerInfo.RestartBot", "Restart Bot", destructive: true, icon: "menu_restrict")
                               : MenuItem("stopBot", "BotProfileWidget.StopBot", "Stop Bot", destructive: true, icon: "menu_restrict"))
        return items
    }

    /// The page with the bot's privacy policy (BotProfileWidgetPolicy.privacyPolicyURL): web addresses only.
    public var privacyPolicy: String? {
        guard let text = fullInfo?.object("bot_info")?.string("privacy_policy_url"), let scheme = URL(string: text)?.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        return text
    }
}

extension ProfileColumnView {
    /// The card's room round it, and the bar over its top (BotProfileWidgetPolicy).
    static let widgetInset: CGFloat = 8

    /// Shows, moves or takes away the widget.
    func applyWidget() {
        guard library.isOpen, let widget = library.shownWidget, bounds.height > Self.widgetInset * 2, let run = library.widgets?.run(widget) else {
            page.isHidden = false
            widgetCard.isHidden = true
            widgetCard.runtime.set("source", .string(""))
            return
        }
        run.setViewport(Double(bounds.height - Self.widgetInset * 2))
        run.setSafeArea(["top": ProfileLibrary.barHeight])
        widgetCard.runtime.set("page", .num(Double(run.pageHeight)))
        widgetCard.runtime.set("source", .string(widget.place.name))
        page.isHidden = true
        widgetCard.isHidden = false
    }

    /// The slot of the widget is filled by the app's store of them.
    public func connectWidgets(_ widgets: BotWidgets) {
        library.widgets = widgets
        let hosted = widgetCard.hostedLayers
        widgetCard.hostedLayers = { hosted?($0) ?? widgets.hostedLayer($0) }
    }
}
