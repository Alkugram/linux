import AlkuCore
import AlkuTheme
import Foundation
import TDClient

/// A bot's HTML widget as TDLib gives it: a message's (`messageWidget`) or the one a bot has in place of its profile
/// (`botProfileWidget`). HTMLWidgetPayload and HTMLWidgetContext on the Mac.
public struct BotWidget: Equatable {
    /// Where it stands.
    public enum Place: Hashable {
        case message(chat: Int64, id: Int64)
        case profile(bot: Int64)

        /// The name of its slot in the documents.
        public var name: String {
            switch self {
            case let .message(chat, id): return "chatwidget:\(chat):\(id)"
            case let .profile(bot): return "profilewidget:\(bot)"
            }
        }
        /// Its file in `widget-storage`.
        var file: String {
            switch self {
            case let .message(chat, id): return "\(chat)_\(id).json"
            case let .profile(bot): return "\(bot)_profile.json"
            }
        }
    }

    public var place: Place
    public var html: String
    /// 0: the bubble's whole width; a height that follows the content.
    public var width = 0, height = 0
    public var chatData = "", publicData = ""
    /// Others have the same widget: its public data may be asked for.
    public var isShared = false
    public var isCopy = false
    /// Whether it may ask the bot, and without a press before it.
    public var canQuery = false, canQueryInBackground = false

    static let longestHTML = 4 * 1024 * 1024
    static let narrowest: CGFloat = 200
    static let heights: ClosedRange<CGFloat> = 50...600

    public init?(_ message: HistoryMessage) {
        guard message.contentType == "messageWidget", let content = message.content else { return nil }
        self.init(.message(chat: message.chatId, id: message.id), content)
        width = Int(content.int("width") ?? 0)
        height = Int(content.int("height") ?? 0)
        isShared = (content.int("widget_id") ?? 0) != 0
        isCopy = content.bool("is_copy")
        if isCopy { chatData = "" }
    }

    /// `info`: the bot's `botInfo`.
    public init?(bot: Int64, info: TDObject?) {
        guard let content = info?.object("profile_widget") else { return nil }
        self.init(.profile(bot: bot), content)
        isShared = true
    }

    private init?(_ place: Place, _ content: TDObject) {
        guard let html = content.string("html"), !html.isEmpty, html.utf8.count <= Self.longestHTML else { return nil }
        self.place = place
        self.html = html
        chatData = content.string("chat_data") ?? ""
        publicData = content.string("public_data") ?? ""
        canQuery = content.bool("can_send_queries")
        canQueryInBackground = content.bool("can_send_background_queries")
    }

    /// The same script with the same rights: only its data can have changed, which a running widget is told.
    func runs(like other: BotWidget) -> Bool {
        var other = other
        other.chatData = chatData
        other.publicData = publicData
        return self == other
    }

    var data: [String: Any] {
        var data: [String: Any] = [:]
        if !chatData.isEmpty { data["chatData"] = chatData }
        if !publicData.isEmpty { data["publicData"] = publicData }
        return data
    }

    /// What the widget is told of where it runs. The user is named only to a widget that may ask its bot.
    func context(_ store: Store) -> [String: Any] {
        var context: [String: Any] = ["isCopy": isCopy, "canQuery": canQuery, "backgroundQuery": canQueryInBackground]
        switch place {
        case .profile: context["surface"] = "profile"
        case let .message(chat, _):
            let type = store.chats[chat]?.raw.object("type")
            if !isCopy, let type {
                context["chatType"] = type.type == "chatTypeBasicGroup" ? "group" : type.type == "chatTypeSupergroup" ? (type.bool("is_channel") ? "channel" : "supergroup") : "private"
            }
        }
        if canQuery, let id = store.myId {
            var viewer: [String: Any] = ["id": id, "isPremium": (store.options["is_premium"] as? Bool) == true]
            if let me = store.users[id] {
                viewer["firstName"] = me.firstName
                if !me.lastName.isEmpty { viewer["lastName"] = me.lastName }
                if let name = me.username, !name.isEmpty { viewer["username"] = name }
            }
            context["viewer"] = viewer
        }
        return context
    }

    /// HTMLWidgetContext.bcp47.
    static func locale(_ code: String) -> String {
        let parts = code.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
        func letters(_ s: String) -> Bool { s.allSatisfy { $0.isASCII && $0.isLetter } }
        guard let first = parts.first, (2...3).contains(first.count), letters(first) else { return "en-US" }
        var result = [first.lowercased()]
        for part in parts.dropFirst() {
            if part.count == 2, letters(part) { result.append(part.uppercased()) }
            else if part.count == 4, letters(part), result.count == 1 { result.append(part.capitalized) }
            else if part.count == 3, part.allSatisfy({ $0.isASCII && $0.isNumber }) { result.append(part) }
        }
        return result.joined(separator: "-")
    }

    /// HTMLBubbleStyle.widgetTheme: the bubble's colours, solid, by the names mini apps have.
    static func theme(_ palette: Palette, incoming: Bool, fontSize: Double) -> [String: Any] {
        let bubbled = palette.bubbled, side = incoming ? "incoming" : "outgoing"
        let accented = incoming || !bubbled
        func over(_ color: RGBA, _ base: RGBA) -> RGBA {
            RGBA(color.r * color.a + base.r * (1 - color.a), color.g * color.a + base.g * (1 - color.a), color.b * color.a + base.b * (1 - color.a))
        }
        let fill: RGBA
        if !bubbled { fill = palette.background }
        else if incoming { fill = palette["bubbleBackground_incoming"] }
        else { // blendedOutgoingColors
            let stops = palette.outgoingBubble, n = Double(stops.count)
            fill = RGBA(stops.map(\.r).reduce(0, +) / n, stops.map(\.g).reduce(0, +) / n, stops.map(\.b).reduce(0, +) / n, stops.map(\.a).reduce(0, +) / n)
        }
        let solid = over(fill, palette.background)
        func hex(_ color: RGBA) -> String { String(over(color, solid).hex.prefix(7)) }
        func own(_ bubble: String, _ plain: String) -> RGBA { bubbled ? palette["\(bubble)_\(side)"] : palette[plain] }
        let bg = hex(solid), text = hex(own("textBubble", "text")), gray = own("grayTextBubble", "grayText"), link = own("linkBubble", "accent")
        let button = hex(accented ? palette.accent : palette["webPreviewActivityBubble_outgoing"])
        let buttonText = accented ? String(over(palette.underSelectedColor, palette.accent).hex.prefix(7)) : bg
        func faded(_ color: RGBA, _ alpha: Double) -> RGBA { RGBA(color.r, color.g, color.b, alpha) }
        return [
            "scheme": palette.isDark ? "dark" : "light",
            "params": [
                "bg_color": bg, "text_color": text, "hint_color": hex(gray), "link_color": hex(link), "button_color": button, "button_text_color": buttonText,
                "secondary_bg_color": hex(faded(link, 0.1)), "accent_text_color": hex(link), "subtitle_text_color": hex(gray),
                "destructive_text_color": hex(own("redBubble", "redUI")), "section_bg_color": bg, "section_header_text_color": hex(gray),
                "section_separator_color": hex(accented ? palette["border"] : faded(gray, 0.3)), "header_bg_color": bg, "bottom_bar_bg_color": bg,
            ],
            "button": ["bg": button, "text": buttonText, "radius": "10px", "font": "500 \(Int(fontSize.rounded()))px system-ui"],
            "text": ["fontSize": fontSize, "lineHeight": 1.2, "padding": "7px 11px"],
        ]
    }
}
