import AlkuCore
import Foundation
import TDClient

/// An NFT of the wallet (tonNft).
struct WalletNft {
    enum Kind: String { case gift, username, anonymousNumber, other }

    let raw: TDObject
    var address: String { raw.string("address") ?? "" }
    var gift: TDObject? { raw.object("gift") }
    var about: String { raw.string("description")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

    init?(_ raw: TDObject?) {
        guard let raw, raw.type == "tonNft" else { return nil }
        self.raw = raw
    }

    /// Telegram's two collections of names and numbers on the blockchain.
    static let usernames = "0:80d78a35f955a14b679faa887ff4cd5bfc0f43b4a4eea2a7e6927f3701b273c2", numbers = "0:0e41dc1dc3c9067ed24248580e12b3359818d83dee0304fabcf80845eafafdb2"

    var kind: Kind {
        if let collection = TonAddress.raw(raw.string("collection_address") ?? "") {
            if collection == Self.usernames { return .username }
            if collection == Self.numbers { return .anonymousNumber }
        }
        if gift != nil { return .gift }
        let paths = extra.keys.sorted().compactMap { extra[$0] as? String }.compactMap(Self.fragment)
        return paths.contains { $0.hasPrefix("/gift/") } ? .gift : paths.contains { $0.hasPrefix("/username/") } ? .username : paths.contains { $0.hasPrefix("/number/") } ? .anonymousNumber : .other
    }

    var name: String {
        if let gift, let title = gift.string("title"), !title.isEmpty { return "\(title) #\(gift.int("number") ?? 0)" }
        let name = raw.string("name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? TonAddress.short(address) : name
    }

    /// `extra` as plain values (JsonValue).
    var extra: [String: Any] { raw.object("extra").flatMap(Self.plain) as? [String: Any] ?? [:] }
    var collection: String { (extra["collection_name"] as? String)?.nonEmpty ?? ((extra["collection"] as? [String: Any])?["name"] as? String)?.nonEmpty ?? "" }
    /// A page of the collection, on Fragment only.
    var collectionPage: String {
        let own = extra["collection"] as? [String: Any]
        return [extra["collection_url"], own?["external_link"], own?["url"]].compactMap { $0 as? String }.first { Self.fragment($0) != nil } ?? ""
    }
    var attributes: [(key: String, value: String)] {
        raw.objects("attributes").compactMap { item in
            guard let key = item.string("trait_type")?.nonEmpty, let value = item.string("value")?.nonEmpty else { return nil }
            return (key, value)
        }
    }

    /// The path of a page on fragment.com, in lower case.
    private static func fragment(_ url: String) -> String? {
        guard let parsed = URLComponents(string: url), parsed.scheme?.lowercased() == "https", let host = parsed.host?.lowercased(), host == "fragment.com" || host.hasSuffix(".fragment.com") else { return nil }
        return parsed.path.lowercased()
    }

    private static func plain(_ value: TDObject) -> Any? {
        switch value.type {
        case "jsonValueString": return value.string("value")
        case "jsonValueObject":
            return Dictionary(value.objects("members").compactMap { item in item.object("value").flatMap(plain).map { (item.string("key") ?? "", $0) } }, uniquingKeysWith: { $1 })
        default: return nil
        }
    }
}

/// A line of the wallet's history (tonWalletTransaction), in the Mac's terms.
struct WalletDeal {
    enum Way { case incoming, outgoing, unknown }
    enum Staking: Int { case deposit, withdrawal, request }
    /// WalletOnchainGiftAction.
    enum Action: Equatable {
        case bought, sold, delisted
        /// `old` nil: it was not on sale before.
        case priced(old: Int64?, new: Int64)
        case offerSent, offerCancelled, offerDeclined, offerExpired
        case offerAccepted(buyer: Bool)
    }
    struct Offer { var address: String, counterparty: String, price: Int64?, funded: Int64?, fee: Int64?, refund: Int64?, fine: Int64?, expires: Int64? }

    let raw: TDObject
    let id: String
    var amount: Int64 = 0
    var way = Way.unknown
    var nft: WalletNft?
    var action: Action?
    var offer: Offer?
    var staking: Staking?
    var isKeyChange = false
    var provider: String?
    /// Telegram itself on the other side; `ownProfile`: the gift went to or from the user's profile.
    var isTelegramGift = false, ownProfile = false
    var gasless = false
    var comment = "", isEncrypted = false
    /// A type this client does not know.
    var isUnknown = false

    var user: Int64? { raw.int("peer_user_id").flatMap { $0 == 0 ? nil : $0 } }
    var address: String { raw.string("peer_address") ?? "" }
    var domain: String { raw.string("peer_domain") ?? "" }
    var date: Int64 { raw.int("date") ?? 0 }
    var fee: Int64 { raw.int("fee_amount") ?? 0 }
    var isFailed: Bool { raw.object("state")?.type == "tonWalletTransactionStateFailed" }
    var hash: String { raw.object("state")?.string("tx_hash") ?? "" }

    init(_ raw: TDObject) {
        self.raw = raw
        id = raw.string("id") ?? ""
        let type = raw.object("type"), prefix = "tonWalletTransactionType"
        func nanos(_ name: String) -> Int64 { type?.int(name) ?? 0 }
        func signed(_ value: Int64) { amount = value; way = value < 0 ? .outgoing : .incoming }
        func offer(_ action: Action, funded: Bool = false, fee: Bool = false, refund: Bool = false, fine: Bool = false) {
            self.action = action
            let price = nanos("price"), penalty = nanos("fine_amount"), expires = nanos("expiration_date")
            self.offer = Offer(address: type?.string("offer_address") ?? "", counterparty: type?.string("counterparty_address") ?? "", price: price > 0 ? price : nil,
                               funded: funded ? Int64(clamping: nanos("amount").magnitude) : nil, fee: fee ? nanos("service_fee_amount") : nil, refund: refund ? nanos("refund_amount") : nil,
                               fine: fine && penalty >= 0 ? penalty : nil, expires: funded && expires > 0 ? expires : nil)
        }
        func gift(_ action: Action) { self.action = action; signed(nanos("amount")); if amount == 0 { way = .unknown } }
        nft = WalletNft(type?.object("nft"))
        comment = type?.string("comment") ?? ""
        isEncrypted = type?.bool("is_comment_encrypted") == true
        switch type?.type.hasPrefix(prefix) == true ? String(type!.type.dropFirst(prefix.count)) : "" {
        case "OnRampDeposit": signed(nanos("amount")); provider = type?.string("provider_name") ?? ""
        case "Transfer": signed(nanos("amount")); gasless = type?.bool("is_gasless") == true
        case "NftTransfer": way = type?.bool("is_outgoing") == true ? .outgoing : .incoming
        case "TelegramGiftTransfer":
            way = type?.bool("is_outgoing") == true ? .outgoing : .incoming
            isTelegramGift = true
            ownProfile = type?.bool("is_saved") == true
        case "TelegramGiftPurchase": gift(.bought)
        case "TelegramGiftSale": gift(.sold)
        case "TelegramGiftListing": let old = nanos("old_price"); gift(.priced(old: old > 0 ? old : nil, new: nanos("price")))
        case "TelegramGiftDelisting": gift(.delisted)
        case "TelegramGiftOfferCreation":
            offer(.offerSent, funded: true, fee: true)
            // The sum in escrow: it left the wallet.
            amount = -Int64(clamping: nanos("amount").magnitude); way = amount == 0 ? .unknown : .outgoing
        case "TelegramGiftOfferAcceptance":
            let buyer = type?.bool("is_buyer") == true
            offer(.offerAccepted(buyer: buyer), fee: true)
            // The buyer paid when the offer was made; the seller got the price.
            if !buyer { signed(nanos("price")) }
        case "TelegramGiftOfferCancellation": offer(.offerCancelled, refund: true, fine: true); signed(nanos("refund_amount")); if amount == 0 { way = .unknown }
        case "TelegramGiftOfferDecline": offer(.offerDeclined, refund: true); signed(nanos("refund_amount")); if amount == 0 { way = .unknown }
        case "TelegramGiftOfferExpiration": offer(.offerExpired, refund: true); signed(nanos("refund_amount")); if amount == 0 { way = .unknown }
        case "StakingDeposit": staking = .deposit; signed(nanos("amount"))
        case "StakingWithdrawal": staking = .withdrawal; signed(nanos("amount"))
        case "StakingWithdrawalRequest": staking = .request
        case "KeyChange": isKeyChange = true; way = .outgoing
        default: isUnknown = true
        }
    }

    /// Grams that came in smaller amounts than this are hidden, as on the Mac: dust sent to advertise.
    static let dust: Int64 = 10_000_000

    /// isVisibleInWalletHistory; what TDLib suspects to be spam is hidden too.
    var isShown: Bool {
        if raw.bool("is_suspected_spam") || isUnknown { return false }
        if action != nil || staking != nil || isFailed || isKeyChange { return true }
        if nft != nil { return way != .unknown }
        return way == .outgoing || way == .incoming && amount >= Self.dust
    }

    /// A gift in a finished transaction: the row with the gift's picture.
    var isGiftRow: Bool { !isKeyChange && staking == nil && !isFailed && nft?.kind == .gift && (action != nil || way != .unknown) }

    /// Which way the NFT went.
    var nftWay: Way {
        switch action {
        case .bought, .delisted: return .incoming
        case .sold: return .outgoing
        case let .priced(old, _): return old == nil ? .outgoing : .unknown
        case let .offerAccepted(buyer): return buyer ? .incoming : .outgoing
        default: return way
        }
    }
    var isRepriced: Bool { if case .priced(old: .some, new: _) = action { return true } else { return false } }
    /// The rows of a deal: Grams one way, a gift the other.
    var isExchange: Bool {
        switch action {
        case .bought, .sold, .offerAccepted: return isGiftRow
        default: return false
        }
    }
}

/// tonWalletStakingInfo.
struct WalletStake {
    let raw: TDObject
    var staked: Int64 { raw.int("staked_amount") ?? 0 }
    var available: Int64 { raw.int("available_amount") ?? 0 }
    var pending: Int64 { raw.int("pending_amount") ?? 0 }
    var closes: Int64 { raw.int("round_close_date") ?? 0 }
    var rate: Double { raw.double("annual_rate") ?? 0 }
}
