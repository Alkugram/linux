import Foundation

/// TON addresses: raw ("0:hash in hex") and user-friendly (base64url of 36 bytes, with flags and a checksum).
enum TonAddress {
    static func raw(_ address: String) -> String? {
        let text = address.trimmingCharacters(in: .whitespaces)
        if text.contains(":") {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, Int8(parts[0]) != nil, parts[1].count == 64, parts[1].allSatisfy(\.isHexDigit) else { return nil }
            return "\(parts[0]):\(parts[1].lowercased())"
        }
        guard let data = Data(base64Encoded: text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")), data.count == 36 else { return nil }
        let bytes = [UInt8](data)
        return "\(Int8(bitPattern: bytes[1])):" + bytes[2..<34].map { String(format: "%02x", $0) }.joined()
    }

    static func isSame(_ a: String, _ b: String) -> Bool { raw(a).map { $0 == raw(b) } ?? (a == b) }

    /// "UQ…", as wallets show it.
    static func friendly(_ address: String) -> String? {
        guard let parts = raw(address)?.split(separator: ":"), let chain = Int8(parts[0]) else { return nil }
        let digits = Array(parts[1])
        var bytes: [UInt8] = [0x51, UInt8(bitPattern: chain)] + stride(from: 0, to: 64, by: 2).compactMap { UInt8(String(digits[$0...$0 + 1]), radix: 16) }
        var crc: UInt16 = 0
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 { crc = crc & 0x8000 != 0 ? crc << 1 ^ 0x1021 : crc << 1 }
        }
        bytes += [UInt8(crc >> 8), UInt8(crc & 0xff)]
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    static func short(_ address: String) -> String { address.count > 12 ? "\(address.prefix(6))…\(address.suffix(6))" : address }
}

/// Where a number or a gift is up for sale (AlkuGramNftSaleVenue and its titles).
enum SaleVenue: Equatable {
    case getgems, getgemsAuction, fragment, fragmentAuction, marketplace

    var title: String {
        switch self {
        case .getgems: return alkuL("на продаже на GetGems", "for sale on GetGems")
        case .getgemsAuction: return alkuL("на аукционе GetGems", "at auction on GetGems")
        case .fragment: return alkuL("на продаже на Fragment", "for sale on Fragment")
        case .fragmentAuction: return alkuL("на аукционе Fragment", "at auction on Fragment")
        case .marketplace: return alkuL("на продаже на маркетплейсе", "for sale on a marketplace")
        }
    }

    /// Of a contract, by the interfaces toncenter names.
    init?(interfaces: [String]) {
        guard let name = interfaces.first(where: { $0.hasPrefix("nft_sale") || $0.hasPrefix("nft_auction") }) else { return nil }
        guard name.contains("getgems") else { self = .marketplace; return }
        self = name.hasPrefix("nft_auction") ? .getgemsAuction : .getgems
    }
}

/// Who holds an anonymous +888 number on the blockchain (AlkuGramNumberOwnership). Fragment's page names the wallet. A contract
/// there means the number is rented and can be taken back; so does a wallet with many numbers, whose owner hands out the codes.
struct NumberOwner: Equatable {
    enum Holder: Equatable {
        /// How many +888 numbers it holds (nil: not known) and the Fragment usernames on it, in lower case.
        case wallet(numbers: Int?, usernames: Set<String>)
        case contract, marketapp
        case onSale(SaleVenue)
    }
    /// None while Fragment sells the number.
    var address: String?
    var holder: Holder
    var date: Date

    /// Numbers on one wallet from which it counts as a farm.
    static let farm = 5

    func label(usernames: [String]) -> String {
        switch holder {
        case let .wallet(numbers, names):
            if numbers ?? 0 >= Self.farm, !usernames.contains(where: { names.contains($0.lowercased()) }) { return alkuL("⚠️ ферма номеров — коды выдаёт владелец", "⚠️ number farm — the owner hands out codes") }
            return alkuL("кошелёк владельца номера", "number owner wallet")
        case .contract: return alkuL("⚠️ контракт аренды — аккаунт могут забрать", "⚠️ rental contract — account can be taken")
        case .marketapp: return alkuL("🏷 витрина Marketapp — сейчас не сдан", "🏷 Marketapp listing — not rented right now")
        case .onSale(let venue): return (address == nil ? alkuL("🏷 номер ", "🏷 number ") : alkuL("🏷 контракт продажи — ", "🏷 sale contract — ")) + venue.title
        }
    }
}

/// The questions about owners, over MarketService.
final class Owners {
    private let service: MarketService
    init(service: MarketService) { self.service = service }

    /// The owner of the NFT at this address, from tonapi.io.
    @MainActor func nft(_ address: String) async throws -> (address: String, date: Date)? {
        guard let raw = TonAddress.raw(address) else { return nil }
        let answer = try await service.ask(.tonapi, "/nfts/" + (TonAddress.friendly(raw) ?? raw), for: nil)
        guard let owner = (answer.object?["owner"] as? [String: Any])?["address"] as? String, let friendly = TonAddress.friendly(owner) else { return nil }
        return (friendly, answer.date)
    }

    /// A +888 number's holder; nil when it is not such a number or its page does not say.
    @MainActor func number(_ phone: String) async throws -> NumberOwner? {
        let digits = phone.filter { $0.isASCII && $0.isNumber }
        guard digits.hasPrefix("888"), digits.count > 3 else { return nil }
        let answer = try await service.ask(.fragment, "/number/" + digits, headers: ["Accept": "text/html"], for: .showNumberOwnerWallet)
        let lot = Self.lot(String(decoding: answer.data, as: UTF8.self))
        if let sale = lot.sale { return NumberOwner(address: nil, holder: .onSale(sale), date: answer.date) }
        guard let address = lot.owner, let kind = try await holder(address) else { return nil }
        return NumberOwner(address: address, holder: kind, date: answer.date)
    }

    /// Fragment's page of a number: the state in its header and the first wallet after "Owner".
    static func lot(_ html: String) -> (owner: String?, sale: SaleVenue?) {
        var sale: SaleVenue?, owner: String?
        if let status = html.range(of: "tm-section-header-status") {
            let word = html[status.upperBound...].drop { $0 != ">" }.dropFirst().prefix { $0 != "<" }.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            sale = ["for sale": .fragment, "on auction": .fragmentAuction][word]
        }
        if let column = html.range(of: ">Owner</th>"), let wallet = html.range(of: "class=\"tm-wallet\"", range: column.upperBound..<html.endIndex),
           let link = html.range(of: "href=\"", options: .backwards, range: column.upperBound..<wallet.lowerBound) {
            let address = html[link.upperBound...].prefix { $0 != "\"" }.split(separator: "/").last.map(String.init) ?? ""
            if TonAddress.raw(address) != nil { owner = address }
        }
        return (owner, sale)
    }

    // MARK: toncenter

    private static let numbers = "0:0E41DC1DC3C9067ED24248580E12B3359818D83DEE0304FABCF80845EAFAFDB2"
    private static let usernames = "0:80D78A35F955A14B679FAA887FF4CD5BFC0F43B4A4EEA2A7E6927F3701B273C2"
    /// The code of rental contracts seen holding numbers; Marketapp's factory, and its code at another address.
    private static let rentals: Set = ["7Zoi0+jCVvzuR22v+YSt64jlmx10voy77J+DE9R4hVM=", "EqNWTBJkEgG/eZu4Z0MlCGGsgpFcst4F/hZVywYuIko="]
    private static let marketapp = "0:EE007F6B7BF272A50821E2558373FB1C0C64EAA62951E008EAC7F3451A516E46", marketappCode = "7Jj1I3I5zySNPpF+cFblB8ZjAoxhfwCv9rjbO6kxtN0="

    @MainActor private func toncenter(_ path: String, _ query: [(String, String)]) async throws -> [String: Any] {
        guard let object = try await service.ask(.toncenter, path, query: query, for: .showNumberOwnerWallet).object else { throw MarketService.Failure.unreadable }
        return object
    }
    @MainActor private func account(_ address: String) async throws -> [String: Any]? {
        (try await toncenter("/accountStates", [("address", address), ("include_boc", "false")])["accounts"] as? [[String: Any]])?.first
    }

    @MainActor private func holder(_ address: String) async throws -> NumberOwner.Holder? {
        guard let account = try await account(address) else { return nil }
        let interfaces = account["interfaces"] as? [String] ?? []
        if let venue = SaleVenue(interfaces: interfaces) { return .onSale(venue) }
        if let code = account["code_hash"] as? String, Self.rentals.contains(code) { return .contract }
        if interfaces.contains("wallet_highload_v2") { return try await isMarketapp(address) ? .marketapp : .contract }
        // An address nobody has used yet can only be a wallet's; "tg_wallet" is Telegram's own.
        let isWallet = interfaces.contains { $0.hasPrefix("wallet_v") || $0.hasPrefix("wallet_highload_v3") || $0.contains("multisig") || $0 == "tg_wallet" }
        guard isWallet || account["status"] as? String != "active" else { return .contract }
        // What else it holds; without an answer it is simply a wallet.
        let numbers = try? await items(address, Self.numbers), names = try? await items(address, Self.usernames)
        return .wallet(numbers: numbers?.count, usernames: Set((names ?? []).compactMap { item in
            // "https://nft.fragment.com/username/<name>.json"
            guard let uri = (item["content"] as? [String: Any])?["uri"] as? String, let range = uri.range(of: "/username/") else { return nil }
            return uri[range.upperBound...].replacingOccurrences(of: ".json", with: "").lowercased()
        }))
    }

    @MainActor private func items(_ owner: String, _ collection: String) async throws -> [[String: Any]] {
        guard let items = try await toncenter("/nft/items", [("owner_address", owner), ("collection_address", collection), ("limit", "1000")])["nft_items"] as? [[String: Any]] else { throw MarketService.Failure.unreadable }
        return items
    }

    /// Marketapp's factory made this contract: the number is offered there. The renters' contracts are made by that one.
    @MainActor private func isMarketapp(_ address: String) async throws -> Bool {
        let first = (try await toncenter("/transactions", [("account", address), ("limit", "1"), ("sort", "asc")])["transactions"] as? [[String: Any]])?.first
        guard let source = (first?["in_msg"] as? [String: Any])?["source"] as? String else { return false }
        if source.uppercased() == Self.marketapp { return true }
        return try await account(source)?["code_hash"] as? String == Self.marketappCode
    }
}
