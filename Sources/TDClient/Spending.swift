import Foundation

/// Requests that take Stars, Grams or money from the user, or give away what was bought with them. `TDClient.send` refuses
/// every one of them, whoever asks: only `TDClient.pay` lets one through, and only the payment card (`PaymentDesk`) calls
/// that, for a click on a button that names the amount.
public enum TDSpending {
    /// Always.
    public static let requests: Set<String> = [
        "sendPaymentForm", "sendGift", "sendResoldGift", "buyGiftUpgrade", "sendGiftPurchaseOffer", "placeGiftAuctionBid",
        "increaseGiftAuctionBid", "craftGift", "giftPremiumWithStars", "addPendingPaidMessageReaction",
        "commitPendingPaidMessageReactions", "addPendingLiveStoryReaction", "commitPendingLiveStoryReactions",
        "assignStoreTransaction", "approveSuggestedPost", "launchPrepaidGiveaway",
    ]
    /// Only with a `star_count` above zero.
    static let priced: Set<String> = ["upgradeGift", "transferGift", "dropGiftOriginalDetails", "searchPublicPosts"]

    public static func spends(_ request: TDObject) -> Bool {
        if requests.contains(request.type) { return true }
        if priced.contains(request.type), request.int("star_count") ?? 0 > 0 { return true }
        // Renewing a cancelled subscription takes its price again when the month ends.
        if request.type == "editStarSubscription", !request.bool("is_canceled") { return true }
        // The bots' and the settings' own fields of this name are prices to ask, not to pay.
        if ["setChatPaidMessageStarCount", "setNewChatPrivacySettings"].contains(request.type) { return false }
        if request.int("paid_message_star_count") ?? 0 > 0 { return true }
        guard let options = request.object("options") else { return false }
        return options.int("paid_message_star_count") ?? 0 > 0 || options.object("suggested_post_info")?.object("price") != nil
    }

    static func refusal(_ request: TDObject, _ why: String) -> TDObject {
        TDObject("error", ["code": 403, "message": "\(request.type) \(why)"])
    }
}
