import AlkuCore
import Foundation
import TDClient

/// Demo mode's Stars, gifts and Premium: an invented balance with a history of three pages, subscriptions, collectibles
/// with collections, the catalogue and Telegram Premium's terms.
public extension DemoServer {
    func installStars() {
        let t = Int64(Date().timeIntervalSince1970), hour: Int64 = 3600, day: Int64 = 86_400
        func stars(_ count: Int64, _ nano: Int64 = 0) -> [String: Any] { ["@type": "starAmount", "star_count": count, "nanostar_count": nano] }
        func deal(_ n: Int, _ count: Int64, _ type: [String: Any], ago: Int64, refund: Bool = false, nano: Int64 = 0) -> [String: Any] {
            ["@type": "starTransaction", "id": String(format: "stxDEMO%04dhJ7Qe0PzL2vN5cR8wK1mX3tB6yU9", n), "star_amount": stars(count, nano), "is_refund": refund, "date": t - ago, "type": type]
        }
        func type(_ name: String, _ fields: [String: Any] = [:]) -> [String: Any] { fields.merging(["@type": "starTransactionType" + name]) { $1 } }
        func product(_ title: String, _ text: String) -> [String: Any] {
            ["@type": "productInfo", "title": title, "description": ["@type": "formattedText", "text": text, "entities": [Any]()] as [String: Any]]
        }
        let user = { (id: Int64) in Account.sender(id) }
        let media: [String: Any] = ["@type": "paidMediaPreview", "width": 640, "height": 400, "duration": 0]
        var deals: [[String: Any]] = [
            deal(1, 500, type("AppStoreDeposit"), ago: 2 * hour),
            deal(2, -50, type("GiftPurchase", ["owner_id": user(2001), "gift": Self.gift(0)]), ago: 5 * hour),
            deal(3, -150, type("BotSubscriptionPurchase", ["user_id": 2006, "subscription_period": 2_592_000, "product_info": product("Loom Pro", "Every theme and the early builds.")]), ago: day),
            deal(4, 42, type("AffiliateProgramCommission", ["chat_id": 2006, "commission_per_mille": 125]), ago: day + hour, nano: 500_000_000),
            deal(5, -25, type("ChannelPaidReactionSend", ["chat_id": 3002, "message_id": Int64(7) << 20]), ago: 2 * day),
            deal(6, -120, type("ChannelPaidMediaPurchase", ["chat_id": 3002, "message_id": Int64(9) << 20, "media": [media, media]]), ago: 3 * day),
            deal(7, 1000, type("GiveawayDeposit", ["chat_id": 3002, "giveaway_message_id": Int64(4) << 20]), ago: 4 * day),
            deal(8, -2500, type("UpgradedGiftPurchase", ["user_id": 2003, "gift": Self.collectible(1)]), ago: 5 * day),
            deal(9, -35, type("BotInvoicePurchase", ["user_id": 2006, "product_info": product("Sticker workshop", "One lesson, 40 minutes.")]), ago: 6 * day, refund: true),
            deal(10, 15, type("PaidMessageReceive", ["sender_id": user(2002), "message_count": 3, "commission_per_mille": 150, "commission_star_amount": stars(3)]), ago: 7 * day),
        ]
        for i in 11..<64 {
            deals.append(i % 3 == 0 ? deal(i, Int64(i), type("UserDeposit", ["user_id": 2001 + i % 5]), ago: Int64(i) * day)
                : deal(i, -Int64(i), type("PaidMessageSend", ["chat_id": 2001 + i % 5, "message_count": i % 4 + 1]), ago: Int64(i) * day))
        }
        func page(_ request: TDObject, _ all: [[String: Any]], _ size: Int) -> (list: [[String: Any]], next: String) {
            let from = Int(request.string("offset") ?? "") ?? 0
            return (Array(all.dropFirst(from).prefix(size)), from + size < all.count ? "\(from + size)" : "")
        }
        server.on("getStarTransactions") { request in
            let part = page(request, deals, 25)
            return TDObject("starTransactions", ["star_amount": stars(1284, 500_000_000), "transactions": part.list, "next_offset": part.next])
        }
        server.on("getTonTransactions") { _ in
            TDObject("tonTransactions", ["gram_amount": Int64(12_450_000_000), "transactions": [
                ["@type": "tonTransaction", "id": "ton1", "gram_amount": Int64(15_000_000_000), "is_refund": false, "date": t - day, "type": ["@type": "tonTransactionTypeFragmentDeposit", "is_gift": false] as [String: Any]] as [String: Any],
                ["@type": "tonTransaction", "id": "ton2", "gram_amount": Int64(-2_550_000_000), "is_refund": false, "date": t - 3 * hour,
                 "type": ["@type": "tonTransactionTypeUpgradedGiftPurchase", "user_id": 2003, "gift": Self.collectible(2)] as [String: Any]] as [String: Any],
            ], "next_offset": ""])
        }
        server.on("getStarSubscriptions") { _ in
            func plan(_ id: Int, _ chat: Int64, _ count: Int64, _ end: Int64, cancelled: Bool = false, _ kind: [String: Any]) -> [String: Any] {
                ["@type": "starSubscription", "id": "sub\(id)", "chat_id": chat, "expiration_date": t + end, "is_canceled": cancelled, "is_expiring": false,
                 "pricing": ["@type": "starSubscriptionPricing", "period": 2_592_000, "star_count": count] as [String: Any], "type": kind]
            }
            let channel: [String: Any] = ["@type": "starSubscriptionTypeChannel", "can_reuse": false, "invite_link": ""]
            return TDObject("starSubscriptions", ["star_amount": stars(1284), "required_star_count": 0, "next_offset": "", "subscriptions": [
                plan(1, 2006, 150, 29 * day, ["@type": "starSubscriptionTypeBot", "is_canceled_by_bot": false, "title": "Loom Pro", "invoice_link": ""]),
                plan(2, 3002, 75, 12 * day, channel), plan(3, 3002, 40, 5 * day, cancelled: true, channel), plan(4, 3002, 40, -20 * day, channel),
            ]])
        }
        Self.installGiftCodes(server)
        installGifts(t)
        installPremium()
    }

    /// Gives the chat's gift messages their stickers.
    func fillGifts(_ messages: [HistoryMessage]) {
        for message in messages {
            guard var content = message.content, let gift = content.object("gift")?.fields else { continue }
            if message.contentType == "messageUpgradedGift" { content["gift"] = Self.collectible(1, owner: 1000) }
            else if message.contentType == "messageGift" { content["gift"] = gift.merging(["sticker": DemoStickers.sample(message.isOutgoing ? 4 : 1) ?? [:]]) { $1 } }
            else { continue }
            server.push(TDObject("updateMessageContent", ["chat_id": message.chatId, "message_id": message.id, "new_content": content.fields]))
        }
    }

    /// Regular gifts: 0… plain, 4: limited, 5: sold out, 6: for Premium.
    static func gift(_ index: Int) -> [String: Any] {
        let price: Int64 = [15, 25, 50, 100, 200, 350, 500, 50][index % 8]
        var gift: [String: Any] = ["@type": "gift", "id": String(5_170_000_000_000_000_001 + index), "publisher_chat_id": 0, "star_count": price, "default_sell_star_count": price * 85 / 100,
                                   "upgrade_star_count": index % 3 == 1 ? 25 : 0, "upgrade_variant_count": index % 3 == 1 ? 24 : 0, "is_premium": index == 6, "is_for_birthday": false, "first_send_date": 0, "last_send_date": 0]
        if let sticker = DemoStickers.sample(index) { gift["sticker"] = sticker }
        if index == 4 { gift["overall_limits"] = ["@type": "giftPurchaseLimits", "total_count": 5000, "remaining_count": 1312] as [String: Any] }
        if index == 5 {
            gift["overall_limits"] = ["@type": "giftPurchaseLimits", "total_count": 2000, "remaining_count": 0] as [String: Any]
            gift["first_send_date"] = 1_740_000_000
            gift["last_send_date"] = 1_740_400_000
        }
        return gift
    }

    static func collectible(_ index: Int, owner: Int64 = 1000) -> [String: Any] {
        let looks: [(String, String, Int, Int, Int, Int)] = [("Sea Glass", "Aquamarine", 0x5EC4B0, 0x24897A, 0x0E5A50, 0xBFF3E8), ("Night Shift", "Indigo Dye", 0x7A7FE0, 0x3F3F9E, 0x23236B, 0xD6D8FF),
                                                             ("Peach Fuzz", "Persimmon", 0xF2A06B, 0xC5613B, 0x7E3318, 0xFFE2CE), ("Moss", "Hunter Green", 0x86B26A, 0x4B7A3C, 0x2A4F20, 0xDDF2CF)]
        let look = looks[index % looks.count]
        func rarity(_ n: Int) -> [String: Any] {
            n == 0 ? ["@type": "upgradedGiftAttributeRarityLegendary"] : ["@type": "upgradedGiftAttributeRarityPerMille", "per_mille": n]
        }
        var model: [String: Any] = ["@type": "upgradedGiftModel", "name": look.0, "rarity": rarity([12, 0, 25, 8][index % 4]), "is_crafted": false]
        var symbol: [String: Any] = ["@type": "upgradedGiftSymbol", "name": ["Star", "Heart", "Diamond", "Leaf"][index % 4], "rarity": rarity(5)]
        if let sticker = DemoStickers.sample(index + 1) { model["sticker"] = sticker }
        if let sticker = DemoStickers.sample(index, symbol: true) { symbol["sticker"] = sticker }
        var gift: [String: Any] = [
            "@type": "upgradedGift", "id": String(5_880_000_000_000_000_001 + index), "regular_gift_id": "5170000000000000002", "publisher_chat_id": 0, "title": "Loom Shuttle", "name": "LoomShuttle-\(2048 + index)",
            "number": 2048 + index, "total_upgraded_count": 18_204, "max_upgraded_count": 25_000, "is_premium": false, "owner_id": Account.sender(owner), "owner_address": "", "owner_name": "", "gift_address": "",
            "model": model, "symbol": symbol,
            "backdrop": ["@type": "upgradedGiftBackdrop", "id": index, "name": look.1, "rarity": rarity(15),
                         "colors": ["@type": "upgradedGiftBackdropColors", "center_color": look.2, "edge_color": look.3, "symbol_color": look.4, "text_color": look.5] as [String: Any]] as [String: Any],
            "original_details": ["@type": "upgradedGiftOriginalDetails", "sender_id": Account.sender(2003), "receiver_id": Account.sender(owner), "date": 1_750_000_000,
                                 "text": ["@type": "formattedText", "text": "For the first woven window", "entities": [Any]()] as [String: Any]] as [String: Any],
            "value_currency": "USD", "value_amount": 4250, "value_usd_amount": 4250,
        ]
        if index == 2 { gift["resale_parameters"] = ["@type": "giftResaleParameters", "star_count": 3200, "gram_cent_count": 0, "gram_only": false] as [String: Any] }
        return gift
    }

    private func installGifts(_ t: Int64) {
        func received(_ i: Int, _ gift: [String: Any]) -> [String: Any] {
            let unique = gift["@type"] as? String == "upgradedGift"
            var item: [String: Any] = [
                "@type": "receivedGift", "received_gift_id": "gift\(i)", "sender_id": Account.sender([2002, 2003, 2006][i % 3]), "date": t - Int64(i) * 90_000, "is_saved": i != 9, "is_private": i == 5,
                "is_pinned": [0, 2, 6].contains(i), "can_be_upgraded": i == 4, "can_be_transferred": unique, "sell_star_count": unique ? 0 : 40, "unique_gift_number": 0,
                "gift": ["@type": unique ? "sentGiftUpgraded" : "sentGiftRegular", "gift": gift] as [String: Any],
            ]
            if i % 4 == 1 { item["text"] = ["@type": "formattedText", "text": "Happy birthday! May every thread find its place.", "entities": [Any]()] as [String: Any] }
            return item
        }
        let all = [received(0, Self.collectible(0)), received(1, Self.gift(0)), received(2, Self.collectible(1)), received(3, Self.gift(4)),
                   received(4, Self.gift(1)), received(5, Self.gift(2)), received(6, Self.collectible(2)), received(7, Self.gift(5)), received(8, Self.collectible(3)), received(9, Self.gift(3))]
        let shelves = DemoGiftCollections(server)
        func unique(_ item: [String: Any]) -> Bool { (item["gift"] as? [String: Any])?["@type"] as? String == "sentGiftUpgraded" }
        func price(_ item: [String: Any]) -> Int64 { unique(item) ? 10_000 : ((item["gift"] as? [String: Any])?["gift"] as? [String: Any])?["star_count"] as? Int64 ?? 0 }
        func limited(_ item: [String: Any]) -> Bool { ((item["gift"] as? [String: Any])?["gift"] as? [String: Any])?["overall_limits"] != nil }
        server.on("getReceivedGifts") { request in
            var list = shelves.gifts(all, in: Int(request.int("collection_id") ?? 0))
            if request.bool("exclude_upgraded") { list = list.filter { !unique($0) } }
            if request.bool("exclude_unlimited") { list = list.filter { unique($0) || limited($0) } }
            if request.bool("exclude_upgradable") || request.bool("exclude_non_upgradable") { list = list.filter { unique($0) || !limited($0) } }
            if request.bool("exclude_unsaved") { list = list.filter { $0["is_saved"] as? Bool == true } }
            if request.bool("exclude_saved") { list = list.filter { $0["is_saved"] as? Bool == false } }
            if request.bool("sort_by_price") { list.sort { price($0) > price($1) } }
            return TDObject("receivedGifts", ["total_count": list.count, "gifts": list, "are_notifications_enabled": false, "next_offset": ""])
        }
        server.on("getReceivedGift") { request in
            all.first { $0["received_gift_id"] as? String == request.string("received_gift_id") }.map { TDObject($0) } ?? TDObject("error", ["code": 404, "message": "Not Found"])
        }
        server.on("getCollectibleItemInfo") { request in
            let type = request.object("type")
            guard let name = type?.string("username") ?? type?.string("phone_number") else { return TDObject("error", ["code": 400, "message": "COLLECTIBLE_NOT_FOUND"]) }
            return TDObject("collectibleItemInfo", ["purchase_date": 1_735_000_000, "currency": "USD", "amount": 26_350, "cryptocurrency": "TON", "cryptocurrency_amount": "48500000000", "url": "https://fragment.com/\(type?.string("username") == nil ? "number" : "username")/" + name])
        }
        server.on("getUpgradedGift") { request in
            (0..<4).map { Self.collectible($0) }.first { $0["name"] as? String == request.string("name") }.map { TDObject($0) } ?? TDObject("error", ["code": 404, "message": "Not Found"])
        }
        server.on("getUpgradedGiftValueInfo") { _ in
            TDObject("upgradedGiftValueInfo", ["currency": "USD", "value": 4250, "is_value_average": false, "initial_sale_date": 1_745_000_000, "initial_sale_star_count": 200, "initial_sale_price": 300,
                                               "last_sale_date": 1_752_000_000, "last_sale_price": 4250, "is_last_sale_on_fragment": false, "min_price": 3900, "average_sale_price": 4400,
                                               "telegram_listed_gift_count": 214, "fragment_listed_gift_count": 38, "fragment_url": "https://fragment.com/gifts/loomshuttle"])
        }
        server.on("getAvailableGifts") { _ in
            TDObject("availableGifts", ["gifts": (0..<8).map { i in
                ["@type": "availableGift", "gift": Self.gift(i), "resale_count": i == 5 ? 214 : 0, "min_resale_star_count": i == 5 ? 900 : 0, "title": ["", "", "", "", "Loom Shuttle", "Silver Needle", "", ""][i]] as [String: Any]
            }])
        }
    }

    private func installPremium() {
        server.on("getPremiumState") { _ in
            func option(_ months: Int, _ amount: Int, _ discount: Int) -> [String: Any] {
                ["@type": "premiumStatePaymentOption", "is_current": false, "is_upgrade": false, "last_transaction_id": "",
                 "payment_option": ["@type": "premiumPaymentOption", "currency": "USD", "amount": amount, "discount_percentage": discount, "month_count": months, "store_product_id": "",
                                    "payment_link": (months == 6 ? NSNull() : ["@type": "internalLinkTypeInvoice", "invoice_name": "premium\(months)"] as [String: Any]) as Any] as [String: Any]]
            }
            return TDObject("premiumState", ["state": ["@type": "formattedText", "text": "Demo: no subscription is sold here.", "entities": [Any]()] as [String: Any],
                                             "payment_options": [option(12, 2999, 40), option(6, 1999, 20), option(1, 499, 0)], "animations": [Any](), "business_animations": [Any]()])
        }
        server.on("getPremiumGiftPaymentOptions") { _ in
            func option(_ i: Int, _ months: Int, _ amount: Int, _ stars: Int, _ discount: Int) -> [String: Any] {
                var fields: [String: Any] = ["@type": "premiumGiftPaymentOption", "currency": "USD", "amount": amount, "star_count": stars, "discount_percentage": discount, "month_count": months, "store_product_id": ""]
                if let sticker = DemoStickers.sample(i + 2) { fields["sticker"] = sticker }
                return fields
            }
            return TDObject("premiumGiftPaymentOptions", ["options": [option(0, 3, 1199, 1000, 0), option(1, 6, 1599, 1500, 33), option(2, 12, 2899, 2500, 40)]])
        }
        server.on("getPremiumStickerExamples") { _ in TDObject("stickers", ["stickers": (0..<3).compactMap { DemoStickers.sample($0) }]) }
        server.on("getBusinessFeatures") { _ in
            TDObject("businessFeatures", ["features": ["Location", "OpeningHours", "QuickReplies", "GreetingMessage", "AwayMessage", "Bots", "StartPage", "AccountLinks", "ChatFolderTags"].map { ["@type": "businessFeature" + $0] }])
        }
        server.on("getPremiumFeatures") { _ in
            let names = ["UpgradedStories", "IncreasedUploadFileSize", "IncreasedLimits", "LastSeenTimes", "VoiceRecognition", "ImprovedDownloadSpeed", "RealTimeChatTranslation", "CustomEmoji", "EmojiStatus", "SavedMessagesTags",
                         "AccentColor", "BackgroundForBoth", "ProfileBadge", "MessagePrivacy", "AdvancedChatManagement", "DisabledAds", "UniqueReactions", "UniqueStickers", "AnimatedProfilePhoto", "Checklists", "Business"]
            let limits = [("SupergroupCount", 500, 1000), ("PinnedChatCount", 5, 10), ("CreatedPublicChatCount", 10, 20), ("SavedAnimationCount", 200, 400), ("FavoriteStickerCount", 5, 10), ("BioLength", 70, 140),
                          ("CaptionLength", 1024, 4096), ("ChatFolderCount", 10, 20), ("ChatFolderChosenChatCount", 100, 200)]
            return TDObject("premiumFeatures", ["features": names.map { ["@type": "premiumFeature" + $0] },
                                                "limits": limits.map { ["@type": "premiumLimit", "type": ["@type": "premiumLimitType" + $0.0], "default_value": $0.1, "premium_value": $0.2] as [String: Any] }])
        }
    }
}
