import Foundation
import TDClient

/// What a suggested post is offered for: Stars or TON (hundredths of one), and when it should be published (0: any time).
public struct SuggestedPostTerms: Equatable, Codable {
    public var stars: Int64
    public var gramCents: Int64
    public var date: Int

    public init(stars: Int64 = 0, gramCents: Int64 = 0, date: Int = 0) {
        self.stars = stars
        self.gramCents = gramCents
        self.date = date
    }

    init(_ price: TDObject?, date: Int64?) {
        self.init(stars: price?.int("star_count") ?? 0, gramCents: price?.int("gram_cent_count") ?? 0, date: Int(date ?? 0))
    }

    public var isFree: Bool { stars == 0 && gramCents == 0 }

    public var price: [String: Any]? {
        if gramCents > 0 { return ["@type": "suggestedPostPriceGram", "gram_cent_count": gramCents] }
        return stars > 0 ? ["@type": "suggestedPostPriceStar", "star_count": stars] : nil
    }

    /// TDLib's inputSuggestedPostInfo.
    public var td: [String: Any] {
        var fields: [String: Any] = ["@type": "inputSuggestedPostInfo", "send_date": date]
        if let price { fields["price"] = price }
        return fields
    }
}

/// A message's `suggested_post_info`.
public struct SuggestedPost: Equatable, Codable {
    public enum State: String, Codable { case pending, approved, declined }
    public var terms: SuggestedPostTerms
    public var state: State
    public var canApprove: Bool
    public var canDecline: Bool

    public init?(_ info: TDObject?) {
        guard let info else { return nil }
        terms = SuggestedPostTerms(info.object("price"), date: info.int("send_date"))
        switch info.object("state")?.type {
        case "suggestedPostStateApproved": state = .approved
        case "suggestedPostStateDeclined": state = .declined
        default: state = .pending
        }
        canApprove = info.bool("can_be_approved")
        canDecline = info.bool("can_be_declined")
    }
}
