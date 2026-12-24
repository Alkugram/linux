import AlkuCore
import Foundation
import TDClient

/// Demo mode's wallet: an invented balance, a history of three pages with every kind of transaction, NFTs and a stake.
/// The addresses are repeated digits and belong to nobody.
public extension DemoServer {
    enum WalletKind: String { case full, empty, creating }

    static func tonAddress(_ byte: String) -> String { TonAddress.friendly("0:" + String(repeating: byte, count: 32)) ?? "" }
    static let walletAddress = tonAddress("5c")
    private static let hash = String(repeating: "QUJD", count: 10) + "QUI="

    func installWallet(_ kind: WalletKind = .full) {
        func option(_ name: String, _ value: [String: Any]) { server.push(TDObject("updateOption", ["name": name, "value": value])) }
        func yes(_ name: String) { option(name, ["@type": "optionValueBoolean", "value": true]) }
        func number(_ name: String, _ value: Int64) { option(name, ["@type": "optionValueInteger", "value": String(value)]) }
        number("million_gram_to_usd_rate", 3_120_000)
        number("ton_wallet_gasless_transfer_daily_count_max", 3)
        yes("can_use_ton_wallet_staking")
        yes("can_use_ton_wallet")
        server.on("loadTonWalletState") { [weak self] _ in
            self?.server.push(TDObject("updateTonWalletState", ["state": Self.walletState(kind)]))
            return TDObject("ok")
        }
        let deals = Self.walletDeals(now: Int64(Date().timeIntervalSince1970)), nfts = Self.walletNfts()
        func page(_ request: TDObject, _ all: [[String: Any]], _ size: Int) -> (list: [[String: Any]], next: String) {
            let from = Int(request.string("offset") ?? "") ?? 0
            return (Array(all.dropFirst(from).prefix(size)), from + size < all.count ? "\(from + size)" : "")
        }
        server.on("getTonWalletTransactions") { request in
            let part = page(request, deals, 25)
            return TDObject("tonWalletTransactions", ["gram_amount": "1284507250000", "transactions": part.list, "next_offset": part.next])
        }
        server.on("getTonWalletNfts") { request in
            let part = page(request, nfts, 4)
            return TDObject("tonNfts", ["nfts": part.list, "next_offset": part.next])
        }
        server.on("getTonWalletStakingInfo") { _ in
            TDObject("tonWalletStakingInfo", ["is_halted": false, "are_deposits_closed": false, "annual_rate": 0.114, "staked_amount": "320000000000", "available_amount": "300000000000", "pending_amount": "20000000000",
                                              "round_close_date": Int64(Date().timeIntervalSince1970) + 47_000])
        }
        server.on("getCurrencyExchangeRates") { _ in
            TDObject("currencyExchangeRates", ["rates": [("USD", 1), ("EUR", 0.92), ("RUB", 81.5), ("CNY", 7.1), ("KZT", 512.4)].map { ["@type": "currencyExchangeRate", "currency": $0.0, "rate": $0.1] as [String: Any] }])
        }
    }

    static func walletState(_ kind: WalletKind) -> [String: Any] {
        ["@type": "tonWalletState", "address": kind == .full ? walletAddress : "", "public_key": "", "gram_amount": kind == .full ? "1284507250000" : "0", "is_being_created": kind == .creating,
         "is_backup_enabled": false, "can_enable_backup": false, "can_export_phrase": false]
    }

    static func walletNft(_ index: Int, collection: String, name: String, gift: [String: Any]? = nil, about: String = "", traits: [(String, String)] = [], sticker: Int? = nil, collectionName: String = "") -> [String: Any] {
        var nft: [String: Any] = ["@type": "tonNft", "collection_address": collection, "address": tonAddress(String(format: "%02x", 0x20 + index)), "owner_address": walletAddress, "index": String(index), "name": name, "description": about,
                                  "attributes": traits.map { ["@type": "tonNftAttribute", "trait_type": $0.0, "value": $0.1] }]
        // The wallet owns it, not a Telegram account.
        if let gift { nft["gift"] = gift.merging(["owner_id": NSNull(), "owner_address": walletAddress, "gift_address": nft["address"] ?? ""]) { $1 } }
        if let sticker = sticker.flatMap({ DemoStickers.sample($0) }) { nft["sticker"] = sticker }
        if !collectionName.isEmpty {
            nft["extra"] = ["@type": "jsonValueObject", "members": [["@type": "jsonObjectMember", "key": "collection_name", "value": ["@type": "jsonValueString", "value": collectionName] as [String: Any]] as [String: Any]]] as [String: Any]
        }
        return nft
    }

    static func walletNfts() -> [[String: Any]] {
        [walletNft(0, collection: tonAddress("c1"), name: "Loom Shuttle #2048", gift: collectible(0)),
         walletNft(1, collection: tonAddress("c1"), name: "Loom Shuttle #2049", gift: collectible(1)),
         walletNft(2, collection: tonAddress("c2"), name: "Paper Crane #17", about: "One of a hundred cranes folded for the demo.", traits: [("Paper", "Washi"), ("Fold", "Classic"), ("Edition", "100")], sticker: 5, collectionName: "Paper Cranes"),
         walletNft(3, collection: WalletNft.usernames, name: "@loomdemo", about: "A collectible username.", sticker: 3, collectionName: "Telegram Usernames"),
         walletNft(4, collection: tonAddress("c1"), name: "Loom Shuttle #2051", gift: collectible(3)),
         walletNft(5, collection: tonAddress("c3"), name: "Blank Square")]
    }

    static func walletDeals(now t: Int64) -> [[String: Any]] {
        let hour: Int64 = 3600, day: Int64 = 86_400
        func deal(_ n: Int, _ type: String, _ fields: [String: Any], ago: Int64, peer: String = "", user: Int64 = 0, domain: String = "", fee: Int64 = 0, failed: Bool = false, spam: Bool = false) -> [String: Any] {
            var state: [String: Any] = ["@type": "tonWalletTransactionStateFailed"], kind = fields
            if !failed { state = ["@type": "tonWalletTransactionStateSucceeded", "tx_hash": hash] }
            kind["@type"] = "tonWalletTransactionType" + type
            return ["@type": "tonWalletTransaction", "id": "demo\(n)", "peer_address": peer, "peer_user_id": user, "peer_domain": domain, "date": t - ago, "fee_amount": String(fee), "is_suspected_spam": spam, "state": state, "type": kind]
        }
        func transfer(_ amount: Int64, _ comment: String = "", secret: Bool = false, gasless: Bool = false) -> [String: Any] {
            ["amount": String(amount), "is_gasless": gasless, "comment": comment, "is_comment_encrypted": secret]
        }
        let peer = tonAddress("a5"), other = tonAddress("b6"), offer = tonAddress("d7")
        let gift = walletNft(0, collection: tonAddress("c1"), name: "Loom Shuttle #2048", gift: collectible(0)), crane = walletNfts()[2]
        var deals: [[String: Any]] = [
            deal(0, "Transfer", transfer(12_500_000_000, "For the loom, thank you!"), ago: hour, peer: peer, user: 2001),
            deal(1, "Transfer", transfer(-3_270_000_000, gasless: true), ago: 3 * hour, peer: other),
            deal(2, "Transfer", transfer(-50_000_000_000), ago: 5 * hour, peer: peer, domain: "demo-weaver.ton", fee: 3_912_400),
            deal(3, "Transfer", transfer(1_000), ago: 6 * hour, peer: other),
            deal(4, "Transfer", transfer(900_000_000, "Claim your prize"), ago: 6 * hour, peer: other, spam: true),
            deal(5, "TelegramGiftPurchase", ["nft": gift, "amount": "-24000000000"], ago: day, peer: peer, fee: 12_000_000),
            deal(6, "TelegramGiftListing", ["nft": gift, "old_price": "26000000000", "price": "31500000000", "amount": "0"], ago: day + hour, fee: 9_000_000),
            deal(7, "TelegramGiftOfferCreation", ["nft": gift, "offer_address": offer, "counterparty_address": peer, "price": "20000000000", "amount": "20100000000", "service_fee_amount": "100000000", "expiration_date": t + 2 * day], ago: 2 * day, fee: 8_000_000),
            deal(8, "TelegramGiftSale", ["nft": gift, "amount": "42000000000"], ago: 2 * day + hour, peer: other),
            deal(9, "NftTransfer", ["nft": crane, "is_outgoing": false, "comment": "", "is_comment_encrypted": false], ago: 3 * day, peer: other),
            deal(10, "TelegramGiftTransfer", ["nft": gift, "is_outgoing": true, "is_saved": true], ago: 3 * day + hour),
            deal(11, "StakingDeposit", ["amount": "-320000000000"], ago: 4 * day, fee: 20_000_000),
            deal(12, "StakingWithdrawalRequest", [:], ago: 3 * hour, fee: 11_000_000),
            deal(13, "Transfer", transfer(-7_000_000_000), ago: 5 * day, peer: other, failed: true),
            deal(14, "OnRampDeposit", ["amount": "30000000000", "provider_name": "MoonPay"], ago: 6 * day),
            deal(15, "KeyChange", [:], ago: 7 * day, fee: 4_200_000),
            deal(16, "Transfer", transfer(2_000_000_000, secret: true), ago: 8 * day, peer: other),
        ]
        deals.sort { ($0["date"] as? Int64 ?? 0) > ($1["date"] as? Int64 ?? 0) }
        for i in 17..<62 {
            let part: Int64 = i % 3 == 0 ? -110_000_000 : 230_000_000
            deals.append(deal(i, "Transfer", transfer(Int64(i) * part), ago: Int64(i) * day, peer: i % 2 == 0 ? peer : other, fee: i % 3 == 0 ? 3_900_000 : 0))
        }
        return deals
    }
}
