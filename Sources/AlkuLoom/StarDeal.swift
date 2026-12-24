import AlkuCore
import Foundation
import LoomCore
import TDClient

/// One transaction with Stars or TON in the terms of the Mac's StarsContext.State.Transaction, from TDLib's typed ones.
struct StarDeal {
    var id: String
    /// Billionths of a Star or of a TON; negative when paid.
    var nanos: Int64
    var ton = false
    var date: Int64
    var refund = false
    /// Star_TransactionType.Source: peer, appstore, playmarket, fragment, premiumbot, ads, apiLimitExtension, unknown.
    var source = "peer"
    var peer: Int64?
    var title: String?
    var text: String?
    var photo: TDObject?
    var media: [TDObject] = []
    /// The post or message it paid for.
    var chat: Int64?, message: Int64?
    var giveaway: Int64?
    var gift: TDObject?, unique: TDObject?
    var owner: Int64?
    var sticker: TDObject?
    var isGift = false, reaction = false, resale = false, auction = false, pending = false, failed = false
    var messages: Int64?, months: Int64?, broadcasts: Int64?, period: Int64?, commission: Int64?
    /// The Mini App an affiliate's commission came from.
    var starref: Int64?
    var url: String?

    var units: Int64 { nanos / 1_000_000_000 }
    var rest: Int64 { nanos % 1_000_000_000 }
    var amount: String { StarsFormat.decimal(nanos) }
    var key: String { "\(id)_\(refund ? 1 : 0)" }
    /// The gift's own picture.
    var preview: TDObject? { auction ? nil : gift?.object("sticker") ?? unique?.object("model")?.object("sticker") }
    var peers: [Int64] { [peer, owner, starref, chat].compactMap { $0 } }

    static func sender(_ object: TDObject?) -> Int64? { object?.int("user_id") ?? object?.int("chat_id") }

    /// A starTransaction.
    init(stars transaction: TDObject) {
        id = transaction.string("id") ?? ""
        nanos = StarsFormat.nanos(transaction.object("star_amount"))
        date = transaction.int("date") ?? 0
        refund = transaction.bool("is_refund")
        guard let type = transaction.object("type") else { source = "unknown"; return }
        peer = type.int("user_id") ?? type.int("chat_id") ?? Self.sender(type.object("sender_id")) ?? Self.sender(type.object("owner_id"))
        commission = type.int("commission_per_mille")
        period = type.int("subscription_period")
        if let product = type.object("product_info") {
            title = product.string("title")
            text = product.object("description")?.string("text")
            photo = product.object("photo")
        }
        if let affiliate = type.object("affiliate"), let chat = affiliate.int("affiliate_chat_id") {
            starref = chat
            commission = affiliate.int("commission_per_mille")
        }
        media = type.objects("media")
        message = type.int("message_id")
        chat = message == nil ? nil : type.int("chat_id")
        let name = type.type.replacingOccurrences(of: "starTransactionType", with: "")
        if let object = type.object("gift") { if object.type == "upgradedGift" { unique = object } else { gift = object } }
        switch name {
        case "PremiumBotDeposit": source = "premiumbot"
        case "AppStoreDeposit": source = "appstore"
        case "GooglePlayDeposit": source = "playmarket"
        case "FragmentDeposit": source = "fragment"
        case "FragmentWithdrawal": source = "fragment"; withdrawal(type)
        case "TelegramAdsWithdrawal": source = "ads"
        case "TelegramApiUsage": source = "apiLimitExtension"; broadcasts = type.int("request_count")
        case "UserDeposit": isGift = true; sticker = type.object("sticker")
        case "GiveawayDeposit": giveaway = type.int("giveaway_message_id") ?? 0
        case "GiftAuctionBid": auction = true
        case "UpgradedGiftPurchase", "UpgradedGiftSale", "GiftPurchaseOffer": resale = true
        case "ChannelPaidReactionSend", "ChannelPaidReactionReceive", "PaidGroupCallReactionSend", "PaidGroupCallReactionReceive": reaction = true
        case "PaidMessageSend", "PaidMessageReceive": messages = type.int("message_count") ?? 1
        case "PaidGroupCallMessageSend", "PaidGroupCallMessageReceive": messages = 1
        case "PremiumPurchase": months = type.int("month_count"); sticker = type.object("sticker")
        case "PublicPostSearch", "Unsupported": source = "unknown"
        default: break
        }
        if peer == nil, source == "peer" { source = "unknown" }
        if name.hasPrefix("ChannelPaidMediaSale") || name == "ChannelPaidReactionReceive" { chat = nil }
        owner = Self.sender(unique?.object("owner_id")) ?? Self.sender(type.object("owner_id"))
    }

    /// A tonTransaction.
    init(ton transaction: TDObject) {
        ton = true
        id = transaction.string("id") ?? ""
        nanos = transaction.int("gram_amount") ?? 0
        date = transaction.int("date") ?? 0
        refund = transaction.bool("is_refund")
        guard let type = transaction.object("type") else { source = "unknown"; return }
        peer = type.int("user_id") ?? type.int("chat_id")
        commission = type.int("commission_per_mille")
        unique = type.object("gift")
        owner = Self.sender(unique?.object("owner_id"))
        switch type.type.replacingOccurrences(of: "tonTransactionType", with: "") {
        case "FragmentDeposit": source = "fragment"; isGift = type.bool("is_gift"); sticker = type.object("sticker")
        case "FragmentWithdrawal": source = "fragment"; withdrawal(type)
        case "UpgradedGiftPurchase", "UpgradedGiftSale", "GiftPurchaseOffer": resale = true
        default: break
        }
        if peer == nil, source == "peer" { source = "unknown" }
    }

    private mutating func withdrawal(_ type: TDObject) {
        let state = type.object("withdrawal_state")
        pending = state?.type == "revenueWithdrawalStatePending"
        failed = state?.type == "revenueWithdrawalStateFailed"
        url = state?.string("url").flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A gift someone received, as the Mac's profile and messages make a transaction of it. `paid`: its giver looks at it.
    init(gift: TDObject?, unique: TDObject? = nil, from: Int64?, to: Int64?, date: Int64, paid: Bool) {
        id = ""
        let price = max(1, gift?.int("star_count") ?? 1)
        nanos = (paid ? -price : price) * 1_000_000_000
        self.date = date
        self.gift = gift
        self.unique = unique
        peer = from
        owner = to
        isGift = true
    }
}

/// One subscription paid with Stars.
struct StarPlan {
    enum State: String { case active, cancelled, expired }
    var raw: TDObject
    var id: String { raw.string("id") ?? "" }
    var chat: Int64 { raw.int("chat_id") ?? 0 }
    var key: String { "\(chat)_\(id)" }
    var type: TDObject? { raw.object("type") }
    var bot: Bool { type?.type == "starSubscriptionTypeBot" }
    var stars: Int64 { raw.object("pricing")?.int("star_count") ?? 0 }
    var renews: Int64 { raw.int("expiration_date") ?? 0 }
    var period: Int64 { raw.object("pricing")?.int("period") ?? 0 }

    func state(now: Int64) -> State { renews <= now ? .expired : raw.bool("is_canceled") ? .cancelled : .active }
}
