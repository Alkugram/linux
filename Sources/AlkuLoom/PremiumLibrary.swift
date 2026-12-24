import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// Telegram Premium's page with the list of what it gives, and the pages of its features: the Mac's
/// premium.boarding.loom and premium.features.loom. Its button opens the link Telegram gives for paying outside the stores (StarShop.premium).
public extension StarsLibrary {
    /// TDLib's features by the Mac's ids (PremiumValue).
    internal static let features: [String: String] = [
        "UpgradedStories": "stories", "IncreasedUploadFileSize": "more_upload", "IncreasedLimits": "double_limits", "LastSeenTimes": "last_seen", "VoiceRecognition": "voice_to_text",
        "ImprovedDownloadSpeed": "faster_download", "RealTimeChatTranslation": "translations", "CustomEmoji": "animated_emoji", "EmojiStatus": "emoji_status", "SavedMessagesTags": "saved_tags",
        "AccentColor": "peer_colors", "BackgroundForBoth": "wallpapers", "ProfileBadge": "profile_badge", "MessagePrivacy": "message_privacy", "AdvancedChatManagement": "advanced_chat_management",
        "DisabledAds": "no_ads", "UniqueReactions": "infinite_reactions", "UniqueStickers": "premium_stickers", "AnimatedProfilePhoto": "animated_userpics", "Checklists": "todo", "Business": "business",
        "ProtectPrivateChatContent": "pm_noforwards", "TextComposition": "ai_compose", "RichMessages": "rich_formatting",
    ]
    internal static let businessFeatures: [String: String] = [
        "Location": "business_location", "OpeningHours": "business_hours", "QuickReplies": "quick_replies", "GreetingMessage": "greeting_message", "AwayMessage": "away_message", "AccountLinks": "business_links",
        "StartPage": "business_intro", "Bots": "business_bots", "ChatFolderTags": "folder_tags",
    ]
    /// The Mac's order while the server's is not here.
    private static let usual = ["stories", "more_upload", "double_limits", "last_seen", "voice_to_text", "faster_download", "translations", "animated_emoji", "emoji_status", "saved_tags", "peer_colors", "wallpapers", "profile_badge",
                                "message_privacy", "advanced_chat_management", "no_ads", "infinite_reactions", "premium_stickers", "animated_userpics", "todo"]

    /// Opens the page; `business`: Telegram Business's part of it.
    func openPremium() { openPremium(business: false) }
    func openPremium(business: Bool) {
        loadPremium()
        open("premium.boarding", libraries: ["premiumBoarding"]) { [weak self] in self?.installPremium($0, business: business) }
    }

    internal func loadPremium() {
        guard premium == nil else { return }
        account.client.send(TDObject("getPremiumState")) { [weak self] in self?.premium = $0; self?.setNeedsUpdate() }
        account.client.send(TDObject("getPremiumFeatures", ["source": ["@type": "premiumSourceSettings"] as [String: Any]])) { [weak self] in
            self?.premiumTerms = $0.type == "premiumFeatures" ? $0 : nil
            self?.setNeedsUpdate()
        }
        account.client.send(TDObject("getBusinessFeatures", ["source": NSNull()])) { [weak self] in self?.businessTerms = $0; self?.setNeedsUpdate() }
    }

    internal func installPremium(_ libraries: LoomLibraries, business: Bool, standalone: Bool = false) {
        source(libraries, "premiumBoarding.state") { [weak self] _ in self?.premiumRecord(business: business, standalone: standalone) ?? .null }
        action(libraries, "premiumBoarding.appeared") { _, args, call in if let event = args.first?.asString { call.send(event, []) } }
        action(libraries, "premiumBoarding.back") { _, args, call in if let event = args.first?.asString { call.send(event, []) } }
        action(libraries, "premiumBoarding.openFeature") { me, args, _ in if let id = args.first?.asString { me.openFeature(id, months: args.dropFirst().first?.asInt ?? 0) } }
        action(libraries, "premiumBoarding.link") { me, args, _ in
            let target = args.dropFirst().first?.text ?? ""
            if target.hasPrefix("http") || target.hasPrefix("tg:") { me.openURL(target) }
        }
        action(libraries, "premiumBoarding.accept") { me, args, call in
            if me.isPremium { return call.send(args.first?.text ?? "", []) }
            let months = Int64(args.dropFirst().first?.asInt ?? 0)
            me.act { $0.shop.premium(months: months) }
        }
        refuse(libraries, "premiumBoarding", ["copyLink", "restore"] + (standalone ? [] : ["toggleAds"]))
    }

    /// The server's order of the features under the Mac's ids.
    internal func perks(business: Bool) -> [String] {
        let list = (business ? businessTerms : premiumTerms)?.objects("features") ?? []
        let ids = list.compactMap { feature in
            business ? Self.businessFeatures[feature.type.replacingOccurrences(of: "businessFeature", with: "")] : Self.features[feature.type.replacingOccurrences(of: "premiumFeature", with: "")]
        }
        return ids.isEmpty && !business ? Self.usual : ids
    }

    internal func premiumRecord(business: Bool, standalone: Bool = false) -> Value {
        guard let premium else { return .record([:]) }
        let premiumColor = "#976FFF"
        let periods = premium.objects("payment_options").compactMap { $0.object("payment_option") }.map(period)
        let text = premium.object("state")
        return .record([
            "revision": .int(0), "source": .string(standalone ? "business_standalone" : business ? "business" : "other"), "isPremium": .bool(isPremium), "canPay": .bool(true), "premiumColor": .string(premiumColor),
            "header": .record(["hasEmojiStatus": .bool(false), "titleWeight": .string("medium"), "bodyWeight": .string("regular"), "emphasisWeight": .string("medium"), "sameBodyFont": .bool(false), "statusName": .null, "statusInfo": .null,
                               "linkedTitle": .null, "giftLimit": .null, "label": .null, "detail": .null]),
            "gift": .null,
            // The page waits for a price; the server may have none to offer (then the notice is all the button gives anyway).
            "periods": .list(periods.isEmpty ? [.record(["months": .int(1), "fullAmount": .string(""), "discount": .int(0), "monthlyAmount": .string("")])] : periods),
            "perkOrder": .list((perks(business: false).map { ($0, false) } + perks(business: true).map { ($0, true) }).map { .record(["id": .string($0.0), "business": .bool($0.1)]) }),
            "newPerks": .list([]), "palette": .int(0), "limits": limits(premium: true),
            "status": .list(CustomEmoji.spans(text?.string("text") ?? "", text?.objects("entities") ?? []).map { span in
                guard case var .record(fields) = span else { return span }
                fields["size"] = .double(12)
                return .record(fields)
            }),
            "adsEnabled": .bool(showsAds), "page": .null, "dim": .string("#00000033"),
        ])
    }

    private func period(_ option: TDObject) -> Value {
        let months = max(1, option.int("month_count") ?? 1), amount = option.int("amount") ?? 0, currency = option.string("currency") ?? "USD"
        return .record(["months": .number(months), "fullAmount": .string(ServiceText.money(amount, currency)), "discount": .number(option.int("discount_percentage") ?? 0), "monthlyAmount": .string(ServiceText.money(amount / months, currency))])
    }

    /// The limits by the names both documents use.
    internal func limits(premium: Bool) -> Value {
        let list = premiumTerms?.objects("limits") ?? []
        func limit(_ type: String, _ free: Int64, _ paid: Int64) -> Value {
            let found = list.first { $0.object("type")?.type == "premiumLimitType" + type }
            return .number(found?.int(premium ? "premium_value" : "default_value") ?? (premium ? paid : free))
        }
        return .record([
            "channels": limit("SupergroupCount", 500, 1000), "pins": limit("PinnedChatCount", 5, 10), "publicLinks": limit("CreatedPublicChatCount", 10, 20), "savedGifs": limit("SavedAnimationCount", 200, 400),
            "favoriteStickers": limit("FavoriteStickerCount", 5, 10), "bio": limit("BioLength", 70, 140), "captions": limit("CaptionLength", 1024, 4096), "folders": limit("ChatFolderCount", 10, 20),
            "chatsInFolder": limit("ChatFolderChosenChatCount", 100, 200), "uploadBytes": .int(premium ? 4_000_000_000 : 2_000_000_000), "accounts": .int(3),
        ])
    }

    // MARK: - A feature

    /// The page of one feature, with arrows to the others.
    func openFeature(_ id: String, months: Int = 0) {
        loadPremium()
        shownMonths = months
        if id == "premium_stickers" { loadExamples() }
        let modal = open("premium.features", state: ["data": featureRecord(id, months: months)], width: 380, libraries: ["premiumFeatures"],
                         meta: ["presentation": .string("modal"), "header": .bool(false), "height": .double(530), "fixedHeight": .double(530), "single": .bool(true)]) { [weak self] in self?.installFeatures($0) }
        shownFeatures = modal
        // Its data is a plain state (the Mac sets it as well): the limits and the prices may come after it opened.
        emitters[-1] = { [weak self, weak modal] in
            guard let self, let modal else { self?.emitters[-1] = nil; return }
            modal.view.runtime.set("data", self.featureRecord(id, months: months))
        }
    }

    internal func installFeatures(_ libraries: LoomLibraries) {
        libraries.implement("premiumFeatures.limitInfoSpans") { _ in .null }
        action(libraries, "premiumFeatures.back") { me, _, _ in me.shownFeatures?.finish(nil) }
        action(libraries, "premiumFeatures.accept") { me, _, _ in if me.isPremium { me.shownFeatures?.finish(nil) } else { let months = Int64(me.shownMonths); me.act { $0.shop.premium(months: months) } } }
    }

    /// The stickers of the sticker page; the Mac turns a wheel of them, one plays here.
    private func loadExamples() {
        account.client.send(TDObject("getPremiumStickerExamples")) { [weak self] in
            self?.emoji.register("premiumFeatures:carousel", $0.objects("stickers").first)
            self?.setNeedsUpdate()
        }
    }

    internal func featureRecord(_ id: String, months: Int) -> Value {
        let palette = palette(), size = art.phoneSize
        let gray = palette["grayIcon"]
        let options = premium?.objects("payment_options").compactMap { $0.object("payment_option") } ?? []
        var accept: [String: Value] = ["height": .int(40), "title": .string(strings("Modal.OK", fallback: "OK")), "enabled": .bool(true), "kind": .string("ok"), "offer": .null]
        if !isPremium, let option = options.first(where: { Int($0.int("month_count") ?? 0) == months }) ?? options.first, case var .record(offer) = period(option) {
            offer["activateForFree"] = .bool(false)
            offer["canPay"] = .bool(true)
            offer["renewal"] = .bool(false)
            accept["offer"] = .record(offer)
            accept["kind"] = .string("offer")
        }
        let colors = ["channels": "#5BA0FF", "pinnedChats": "#798AFF", "publicLinks": "#9377FF", "savedGifs": "#AC64F3", "favoriteStickers": "#C456AE", "bio": "#CF579A", "captions": "#DB5887", "folders": "#DB496F", "chatsInFolder": "#E95D44", "accounts": "#F2822A"]
        return .record([
            "width": .int(380), "height": .int(530), "initial": .string(id), "accept": .record(accept),
            "phone": .record(["width": .double(size.width), "height": .double(size.height), "x": .double(((380 - size.width) / 2).rounded())]),
            "text": .string(palette["text"].hex), "background": .string(palette["background"].hex), "dots": .string(gray.withAlpha(0.8).hex), "limits": limits(premium: true), "free": limits(premium: false),
            "limitColors": .record(colors.mapValues(Value.string)), "surface": .string(palette["grayForeground"].hex), "gray": .string(palette["grayText"].hex), "border": .string(palette["border"].hex),
        ])
    }

    /// `premiumFeatures:slide:<id>:<kind>:<decoration>:<position>`: the first picture of the film the Mac plays in its phone.
    internal func featureLayer(_ name: String) -> LoomHostedLayer? {
        let parts = name.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 6 else { return nil }
        return PosterLayer(self, parts[2], bottom: parts[5] == "bottom")
    }

    internal func poster(_ id: String) -> LoomCGImage? {
        let films = (premium?.objects("animations") ?? []) + (premium?.objects("business_animations") ?? [])
        let film = films.first { film in
            let type = film.object("feature")?.type ?? ""
            return Self.features[type.replacingOccurrences(of: "premiumFeature", with: "")] == id || Self.businessFeatures[type.replacingOccurrences(of: "businessFeature", with: "")] == id
        }
        return photoImage(photo(film?.object("animation")?.object("thumbnail")))
    }

    /// The still in the phone's screen (PremiumDemoGeometry: 11 points in, 1170 by 1754 fitted).
    internal final class PosterLayer: LoomHostedLayer {
        let layer = LoomCALayer()
        private let picture = LoomCALayer()
        private weak var stars: StarsLibrary?
        private let id: String, bottom: Bool

        init(_ stars: StarsLibrary, _ id: String, bottom: Bool) {
            self.stars = stars; self.id = id; self.bottom = bottom
            picture.contentsGravity = .resizeAspect
            layer.addSublayer(picture)
        }

        func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomColorSpace, theme: LoomTheme) {
            guard let stars, !id.isEmpty else { return }
            let phone = stars.art.phoneSize, k = min((phone.width - 22) / 1170, (phone.height - 22) / 1754)
            let w = 1170 * k, h = 1754 * k, y = bottom ? size.height - 20 - 11 - h : 31
            picture.frame = CGRect(x: ((size.width - phone.width) / 2).rounded() + 11, y: y, width: w, height: h)
            picture.contents = stars.poster(id)
        }
    }
}
