import Foundation

/// Where an NFT is up for sale.
public enum AlkuGramSaleVenue: String {
    case getgems, getgemsAuction, fragmentSale, fragmentAuction, marketplace

    /// A short label for a gift's ribbon.
    public var shortTitle: String {
        switch self {
        case .getgems, .getgemsAuction: return "GetGems"
        case .fragmentSale, .fragmentAuction: return "Fragment"
        case .marketplace: return alkuL("маркет", "market")
        }
    }

    /// Where and how it is sold.
    public var title: String {
        switch self {
        case .getgems: return alkuL("на продаже на GetGems", "for sale on GetGems")
        case .getgemsAuction: return alkuL("на аукционе GetGems", "at auction on GetGems")
        case .fragmentSale: return alkuL("на продаже на Fragment", "for sale on Fragment")
        case .fragmentAuction: return alkuL("на аукционе Fragment", "at auction on Fragment")
        case .marketplace: return alkuL("на продаже на маркетплейсе", "for sale on a marketplace")
        }
    }

    /// A sentence for the collectible's info sheet.
    public var note: String {
        switch self {
        case .getgems: return alkuL("🏷 На продаже на GetGems: лежит на контракте продажи, это не аренда", "🏷 For sale on GetGems: held by a sale contract, not a rental")
        case .getgemsAuction: return alkuL("🏷 На аукционе GetGems: лежит на контракте аукциона, это не аренда", "🏷 At auction on GetGems: held by an auction contract, not a rental")
        case .fragmentSale: return alkuL("🏷 На продаже на Fragment по фиксированной цене, это не аренда", "🏷 For sale on Fragment at a fixed price, not a rental")
        case .fragmentAuction: return alkuL("🏷 На аукционе Fragment, это не аренда", "🏷 At auction on Fragment, not a rental")
        case .marketplace: return alkuL("🏷 На продаже: лежит на контракте продажи маркетплейса, это не аренда", "🏷 For sale: held by a marketplace's sale contract, not a rental")
        }
    }

    /// The sentence for an NFT on its Marketapp listing contract.
    public static var marketappNote: String {
        alkuL("🏷 Выставлен на Marketapp: лежит на контракте-витрине, сейчас никому не сдан", "🏷 Listed on Marketapp: held by its listing contract, not rented out right now")
    }
}

/// Who holds an anonymous +888 number on chain.
///
/// Fragment names the owner's address. A contract that is no wallet is how rental services hold numbers they lend out, so
/// the account behind it can be taken back. Services that hand out login codes leave the number on their own wallet, so a
/// wallet with many numbers is a farm, unless the user's own username or linked wallet is there. A number up for sale is
/// not rented.
public enum AlkuGramNumberOwnership: Equatable {
    /// `numbers` is how many anonymous numbers the wallet holds, `usernames` the Fragment usernames on it, in lower case.
    case wallet(address: String, numbers: Int?, usernames: Set<String>)
    case contract(address: String)
    /// Fragment names no owner during its sale.
    case onSale(address: String?, venue: AlkuGramSaleVenue)
    case marketapp(address: String)

    public enum Verdict: Equatable {
        case ownedConfirmed, owned
        /// With a count: a wallet holding that many numbers.
        case rented(numbers: Int?)
        case onSale(AlkuGramSaleVenue)
        case marketapp
    }

    /// Numbers on one wallet from which it counts as a farm.
    public static let farm = 5

    public var address: String? {
        switch self {
        case let .wallet(address, _, _), let .contract(address), let .marketapp(address): return address
        case let .onSale(address, _): return address
        }
    }

    public func verdict(usernames: [String], linkedWallet: String?) -> Verdict {
        switch self {
        case .contract: return .rented(numbers: nil)
        case let .onSale(_, venue): return .onSale(venue)
        case .marketapp: return .marketapp
        case let .wallet(address, numbers, held):
            if usernames.contains(where: { held.contains($0.lowercased()) }) || linkedWallet.map({ AlkuGramTonAddress.isSame($0, address) }) == true { return .ownedConfirmed }
            return numbers.map { $0 >= Self.farm } == true ? .rented(numbers: numbers) : .owned
        }
    }

    /// The label of the profile row whose value is the address.
    public func label(usernames: [String], linkedWallet: String? = nil) -> String {
        switch verdict(usernames: usernames, linkedWallet: linkedWallet) {
        case .owned, .ownedConfirmed: return alkuL("кошелёк владельца номера", "number owner wallet")
        case .rented(.some): return alkuL("⚠️ ферма номеров — коды выдаёт владелец", "⚠️ number farm — the owner hands out codes")
        case .rented(nil): return alkuL("⚠️ контракт аренды — аккаунт могут забрать", "⚠️ rental contract — account can be taken")
        case let .onSale(venue): return alkuL("🏷 контракт продажи — ", "🏷 sale contract — ") + venue.title
        case .marketapp: return alkuL("🏷 витрина Marketapp — сейчас не сдан", "🏷 Marketapp listing — not rented right now")
        }
    }

    /// The digits of an anonymous number, or nil for any other phone.
    public static func number(phone: String) -> String? {
        let digits = phone.filter { $0.isASCII && $0.isNumber }
        return digits.hasPrefix("888") && digits.count > 3 ? digits : nil
    }
}

/// The page of a number or username on Fragment: the owner of a sold one, or its sale, which names no owner.
public struct AlkuGramFragmentLot: Equatable {
    public var owner: String?
    public var sale: AlkuGramSaleVenue?

    public static let numbersCollection = "0:0E41DC1DC3C9067ED24248580E12B3359818D83DEE0304FABCF80845EAFAFDB2"
    public static let usernamesCollection = "0:80D78A35F955A14B679FAA887FF4CD5BFC0F43B4A4EEA2A7E6927F3701B273C2"

    init(owner: String? = nil, sale: AlkuGramSaleVenue? = nil) { (self.owner, self.sale) = (owner, sale) }

    init(page: String) {
        if let status = page.range(of: "tm-section-header-status") {
            let text = page[status.upperBound...].drop { $0 != ">" }.dropFirst().prefix { $0 != "<" }
            sale = ["for sale": .fragmentSale, "on auction": .fragmentAuction][text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
        }
        if let column = page.range(of: ">Owner</th>"), let wallet = page[column.upperBound...].range(of: "class=\"tm-wallet\""),
           let link = page[column.upperBound ..< wallet.lowerBound].range(of: "href=\"", options: .backwards),
           let address = page[link.upperBound...].prefix(while: { $0 != "\"" }).split(separator: "/").last.map(String.init), AlkuGramTonAddress.raw(address) != nil {
            owner = address
        }
    }

    /// `number/<digits>` or `username/<name>`.
    public static func load(_ path: String, _ answer: @escaping (AlkuGramFragmentLot?) -> Void) -> () -> Void {
        AlkuGramWeb.data("https://fragment.com/" + path, headers: ["User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"]) {
            answer($0.flatMap { String(data: $0, encoding: .utf8) }.map(AlkuGramFragmentLot.init(page:)))
        }
    }

    /// The Fragment usernames among a wallet's items as toncenter lists them.
    public static func usernames(_ json: [String: Any]?) -> Set<String> {
        Set((json?["nft_items"] as? [[String: Any]] ?? []).compactMap { item in
            guard let uri = (item["content"] as? [String: Any])?["uri"] as? String, let name = uri.range(of: "/username/") else { return nil }
            let text = uri[name.upperBound...].replacingOccurrences(of: ".json", with: "").lowercased()
            return text.isEmpty ? nil : text
        })
    }
}
