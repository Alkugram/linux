import Foundation
import LoomCore

extension PaymentDesk {
    /// What a channel's media cost to see: a number of Stars up to the server's limit.
    public func askPrice(_ done: @escaping (Int64) -> Void) {
        let most = account.option("paid_media_message_star_count_max", 10_000)
        stars.open("media.paidprice", libraries: ["paidPrice"], implement: { libraries in
            libraries.implementSource("paidPrice.maximum") { _, _, emit in emit(.int(Int(most))); return {} }
            libraries.implementAction("paidPrice.cancelled") { _, call in call.reply() }
        }, result: { value in
            if let price = value?.asInt, price > 0, price <= Int(most) { done(Int64(price)) }
        })
    }
}
