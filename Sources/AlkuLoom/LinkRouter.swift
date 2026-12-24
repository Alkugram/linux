import AlkuCore
import Foundation
import TDClient

/// What a link asks for, read from TDLib's InternalLinkType. Reading one changes nothing: LinkOpener acts on it.
public enum LinkAction: Equatable {
    case publicChat(username: String, draft: String, profile: Bool)
    case message(url: String)
    case invite(url: String)
    case folder(url: String)
    case stickers(name: String, emoji: Bool)
    case bot(username: String, parameter: String)
    case botInGroup(username: String, parameter: String)
    case phone(number: String, draft: String, profile: Bool)
    case contact(token: String)
    /// Text for a chat the user picks; it goes in the composer, unsent.
    case share(text: String)
    /// TDLib's `proxy`; nil when the link's proxy is not valid.
    case proxy(Proxy?)
    case business(name: String)
    /// A video chat or live stream; the hash may let the user speak.
    case videoChat(username: String, hash: String)
    /// A story, or an album of them.
    case story(username: String, id: Int), storyAlbum(username: String, id: Int)
    /// A bot asks to have another one made, which it will manage.
    case createBot(manager: String, username: String, name: String)
    case savedMessages, myProfile, search
    /// A tab of the list column: "chats", "contacts", "calls" or "settings".
    case tab(String)
    /// A page of Settings (SettingsPages' ids).
    case settings(String)
    case language(String)
    /// A wallpaper, by TDLib's name for it.
    case background(String)
    /// A tg: link TDLib does not know; the server may explain it.
    case unknown(link: String)
    /// An ordinary web address inside an internal link (Instant View).
    case web(url: String)
    /// A mini app; `name` is empty for the bot's main one.
    case botApp(username: String, name: String, parameter: String)
    case instantView(url: String, fallback: String)
    /// Premium, Stars and gifts (Stars+Host.swift).
    case paid(Paid)
    /// t.me/call/…: a conference call.
    case groupCall(url: String)
    case unsupported(type: String)

    public enum Paid: Equatable {
        case premium, business, stars, grams, sendGift, gift(name: String)
        /// t.me/$name; Stars to buy (`count`: what is needed); Premium as a gift (PaymentsHost).
        case invoice(name: String), buyStars(count: Int64), giftPremium
        /// t.me/giftcode/…: Premium that was given (GiftCodes.swift).
        case giftCode(String)
    }

    public struct Proxy: Equatable {
        public var object: TDObject
        public static func == (a: Proxy, b: Proxy) -> Bool { a.object.json() == b.object.json() }
    }

    public init(_ type: TDObject, url: String) {
        func text(_ key: String) -> String { type.string(key) ?? "" }
        switch type.type {
        case "internalLinkTypePublicChat": self = .publicChat(username: text("chat_username"), draft: text("draft_text"), profile: type.bool("open_profile"))
        case "internalLinkTypeMessage": self = .message(url: type.string("url") ?? url)
        case "internalLinkTypeChatInvite": self = .invite(url: type.string("invite_link") ?? url)
        case "internalLinkTypeChatFolderInvite": self = .folder(url: type.string("invite_link") ?? url)
        case "internalLinkTypeStickerSet": self = .stickers(name: text("sticker_set_name"), emoji: type.bool("expect_custom_emoji"))
        // `autostart` asks to start the bot without a click; the user is asked all the same.
        case "internalLinkTypeBotStart": self = .bot(username: text("bot_username"), parameter: text("start_parameter"))
        // A link that makes the bot an administrator needs the rights' own dialog.
        case "internalLinkTypeBotStartInGroup" where type.object("administrator_rights") == nil:
            self = .botInGroup(username: text("bot_username"), parameter: text("start_parameter"))
        case "internalLinkTypeRequestManagedBot": self = .createBot(manager: text("manager_bot_username"), username: text("suggested_bot_username"), name: text("suggested_bot_name"))
        case "internalLinkTypeUserPhoneNumber": self = .phone(number: text("phone_number"), draft: text("draft_text"), profile: type.bool("open_profile"))
        case "internalLinkTypeUserToken": self = .contact(token: text("token"))
        case "internalLinkTypeMessageDraft": self = .share(text: type.object("text")?.string("text") ?? "")
        case "internalLinkTypeProxy": self = .proxy(type.object("proxy").map(Proxy.init))
        case "internalLinkTypeBusinessChat": self = .business(name: text("link_name"))
        case "internalLinkTypeVideoChat": self = .videoChat(username: text("chat_username"), hash: text("invite_hash"))
        case "internalLinkTypeGroupCall": self = .groupCall(url: type.string("invite_link") ?? url)
        case "internalLinkTypeStory": self = .story(username: text("story_poster_username"), id: Int(type.int("story_id") ?? 0))
        case "internalLinkTypeStoryAlbum": self = .storyAlbum(username: text("story_album_owner_username"), id: Int(type.int("story_album_id") ?? 0))
        case "internalLinkTypeSavedMessages": self = .savedMessages
        case "internalLinkTypeMyProfilePage": self = .myProfile
        case "internalLinkTypeSearch": self = .search
        case "internalLinkTypeLanguagePack": self = .language(text("language_pack_id"))
        case "internalLinkTypeContactsPage": self = .tab("contacts")
        case "internalLinkTypeCallsPage": self = .tab("calls")
        case "internalLinkTypeSettings":
            switch type.object("section")?.type {
            case "settingsSectionAppearance"?: self = .settings("appearance")
            case "settingsSectionChatFolders"?: self = .settings("filters")
            case "settingsSectionDataAndStorage"?: self = .settings("data")
            case "settingsSectionDevices"?: self = .settings("sessions")
            case "settingsSectionEditProfile"?: self = .settings("headerEdit")
            case "settingsSectionLanguage"?: self = .settings("language")
            case "settingsSectionNotifications"?: self = .settings("notifications")
            case "settingsSectionPrivacyAndSecurity"?: self = .settings("privacy")
            case "settingsSectionPremium"?: self = .paid(.premium)
            case "settingsSectionBusiness"?: self = .paid(.business)
            case "settingsSectionMyStars"?: self = .paid(.stars)
            case "settingsSectionMyGrams"?: self = .paid(.grams)
            case "settingsSectionSendGift"?: self = .paid(.sendGift)
            case nil: self = .tab("settings")
            default: self = .unsupported(type: type.object("section")?.type ?? type.type)
            }
        case "internalLinkTypeBackground": self = .background(text("background_name"))
        case "internalLinkTypePremiumFeaturesPage": self = .paid(.premium)
        case "internalLinkTypeUpgradedGift": self = .paid(.gift(name: text("name")))
        case "internalLinkTypePremiumGiftCode": self = .paid(.giftCode(text("code")))
        case "internalLinkTypeInvoice": self = .paid(.invoice(name: text("invoice_name")))
        case "internalLinkTypeStarPurchase": self = .paid(.buyStars(count: type.int("star_count") ?? 0))
        case "internalLinkTypePremiumGiftPurchase": self = .paid(.giftPremium)
        case "internalLinkTypeWebApp": self = .botApp(username: text("bot_username"), name: text("web_app_short_name"), parameter: text("start_parameter"))
        case "internalLinkTypeMainWebApp": self = .botApp(username: text("bot_username"), name: "", parameter: text("start_parameter"))
        case "internalLinkTypeUnknownDeepLink": self = .unknown(link: type.string("link") ?? url)
        case "internalLinkTypeInstantView": self = .instantView(url: type.string("url") ?? "", fallback: type.string("fallback_url") ?? "")
        default: self = .unsupported(type: type.type)
        }
    }

    /// Whether a link is Telegram's own (tg:, t.me and its other names, name.t.me): TDLib reads those, and they never
    /// go to the desktop's handler, which may be this app.
    public static func isTelegram(_ url: String) -> Bool {
        let link = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if link.hasPrefix("tg:") || link.hasPrefix("tonsite:") { return true }
        var rest = Substring(link)
        if let scheme = scheme(link) {
            guard scheme == "http" || scheme == "https" else { return false }
            rest = rest.dropFirst(scheme.count + 1).drop { $0 == "/" || $0 == "\\" }
        } else if rest.hasPrefix("//") {
            rest = rest.dropFirst(2)
        }
        var host = rest.prefix { !"/?#\\".contains($0) }
        if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
        host = host.prefix { $0 != ":" }
        while host.hasSuffix(".") { host = host.dropLast() }
        return ["t.me", "telegram.me", "telegram.dog"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// The address to give the desktop: a web page, a mail address or a phone number; nil for anything else, which a
    /// message could use to start another program or to come back here.
    public static func external(_ url: String) -> String? {
        let link = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty, !link.hasPrefix("-"), !isTelegram(link), !link.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return nil }
        guard let scheme = scheme(link.lowercased()) else { return link.hasPrefix("/") || link.hasPrefix(".") ? nil : "https://" + link }
        return ["http", "https", "mailto", "tel"].contains(scheme) ? link : nil
    }

    /// "https" of "https://…"; nil for "example.com:80/…", whose colon is a port's.
    private static func scheme(_ link: String) -> String? {
        guard let colon = link.firstIndex(of: ":") else { return nil }
        let name = link[..<colon]
        guard let first = name.first, first.isLetter, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) else { return nil }
        let after = link[link.index(after: colon)...]
        if name.contains("."), after.first?.isNumber == true { return nil }
        return String(name)
    }
}
