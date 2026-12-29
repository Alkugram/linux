import Foundation

/// A token of the wallet other than Grams.
public struct AlkuGramJetton: Equatable {
    public var address, symbol, name: String
    /// The balance in base units and how many of its digits are the fraction.
    public var units: String
    public var decimals: Int
    /// What the balance costs.
    public var usd: Double?
    public var image: String?
}

/// A transfer of an NFT to or from the wallet.
public struct AlkuGramNftTransfer: Equatable {
    public var hash: String
    public var date: Int64
    public var incoming: Bool
    /// The other side in the user-friendly form, and its name when it has one.
    public var peer: String
    public var peerName: String?
    public var name, collection, address: String
}

/// What the assets of a request are called: a jetton by its master or by the user's jetton wallet, an NFT by its item.
/// Keys are raw addresses.
public struct AlkuGramAssetNames: Equatable {
    public struct Jetton: Equatable {
        public var symbol: String
        public var decimals: Int
        public var isVerified: Bool
    }

    public var jettons: [String: Jetton] = [:]
    public var nfts: [String: String] = [:]

    public init() {}
}

/// The wallet's tokens, its NFT transfers and the owners of NFTs from tonapi.io. The questions carry public addresses only.
public enum AlkuGramTonapi {
    private static let server = "https://tonapi.io/v2"
    static let mostItems = 24

    /// nil when there is no answer.
    public static func jettons(_ address: String, _ answer: @escaping ([AlkuGramJetton]?) -> Void) -> () -> Void {
        AlkuGramWeb.json("\(server)/accounts/\(escaped(address))/jettons?currencies=usd") { answer($0.flatMap(jettons)) }
    }

    public static func nftHistory(_ address: String, _ answer: @escaping ([AlkuGramNftTransfer]?) -> Void) -> () -> Void {
        AlkuGramWeb.json("\(server)/accounts/\(escaped(address))/nfts/history?limit=100") { answer($0.flatMap { nftHistory($0, own: address) }) }
    }

    /// The real owner of an NFT, user-friendly: Telegram sends the NFT's own address as the owner of some gifts.
    public static func owner(nft address: String, _ answer: @escaping (String?) -> Void) -> () -> Void {
        AlkuGramWeb.json("\(server)/nfts/\(escaped(address))") { json in
            answer(((json?["owner"] as? [String: Any])?["address"] as? String).map { AlkuGramTonAddress.friendly(raw: $0) ?? $0 })
        }
    }

    /// Tells the names as they arrive, each time with everything known so far. What stays unnamed shows its address.
    public static func names(wallet: String, jettons needsJettons: Bool, items: [String], _ answer: @escaping (AlkuGramAssetNames) -> Void) -> () -> Void {
        let lock = NSLock()
        var names = AlkuGramAssetNames()
        func add(_ change: (inout AlkuGramAssetNames) -> Void) {
            lock.lock()
            defer { lock.unlock() }
            change(&names)
            answer(names)
        }
        var stops: [() -> Void] = []
        if needsJettons {
            stops.append(AlkuGramWeb.json("\(server)/accounts/\(escaped(wallet))/jettons") { json in
                if let json { add { $0.jettons.merge(jettonNames(json)) { $1 } } }
            })
        }
        for item in Array(Set(items.compactMap(AlkuGramTonAddress.raw))).sorted().prefix(mostItems) {
            stops.append(AlkuGramWeb.json("\(server)/nfts/\(escaped(item))") { json in
                if let name = json.flatMap(nftName) { add { $0.nfts[item] = name } }
            })
        }
        return { stops.forEach { $0() } }
    }

    /// Most valuable first, without tokens listed as a scam and empty balances.
    static func jettons(_ json: [String: Any]) -> [AlkuGramJetton]? {
        guard let balances = json["balances"] as? [[String: Any]] else { return nil }
        let found = balances.compactMap { item -> AlkuGramJetton? in
            guard let jetton = item["jetton"] as? [String: Any], jetton["verification"] as? String != "blacklist",
                  let units = item["balance"] as? String, units.contains(where: { $0 != "0" }), units.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            let decimals = decimals(jetton), price = (((item["price"] as? [String: Any])?["prices"] as? [String: Any])?["USD"] as? NSNumber)?.doubleValue
            let usd = Double(units).flatMap { amount in price.map { amount / pow(10, Double(decimals)) * $0 } }
            return AlkuGramJetton(address: jetton["address"] as? String ?? "", symbol: plain(jetton["symbol"]) ?? "?", name: plain(jetton["name"]) ?? "",
                                  units: units, decimals: decimals, usd: usd.flatMap { $0.isFinite ? $0 : nil }, image: jetton["image"] as? String)
        }
        return found.enumerated().sorted { ($0.element.usd ?? 0, -$0.offset) > ($1.element.usd ?? 0, -$1.offset) }.map(\.element)
    }

    /// Newest first; a mint shows its collection as the sender.
    static func nftHistory(_ json: [String: Any], own address: String) -> [AlkuGramNftTransfer]? {
        guard let operations = json["operations"] as? [[String: Any]], let own = AlkuGramTonAddress.raw(address) else { return nil }
        return operations.compactMap { operation in
            guard let hash = operation["transaction_hash"] as? String, let item = operation["item"] as? [String: Any] else { return nil }
            func side(_ key: String) -> (address: String, name: String?)? {
                guard let side = operation[key] as? [String: Any], let address = side["address"] as? String else { return nil }
                return (AlkuGramTonAddress.raw(address) ?? address, plain(side["name"]))
            }
            let from = side("source"), to = side("destination"), collection = item["collection"] as? [String: Any], title = plain(collection?["name"]) ?? ""
            let incoming = to?.address == own && from?.address != own
            guard incoming || (from?.address == own && to != nil) else { return nil }
            let peer = incoming ? from : to, raw = peer?.address ?? collection?["address"] as? String ?? ""
            return AlkuGramNftTransfer(hash: hash, date: (operation["utime"] as? NSNumber)?.int64Value ?? 0, incoming: incoming,
                                       peer: AlkuGramTonAddress.friendly(raw: raw) ?? raw, peerName: peer == nil && !title.isEmpty ? title : peer?.name,
                                       name: plain((item["metadata"] as? [String: Any])?["name"]) ?? "NFT", collection: title, address: item["address"] as? String ?? "")
        }
    }

    static func jettonNames(_ json: [String: Any]) -> [String: AlkuGramAssetNames.Jetton] {
        var names: [String: AlkuGramAssetNames.Jetton] = [:]
        for balance in json["balances"] as? [[String: Any]] ?? [] {
            guard let jetton = balance["jetton"] as? [String: Any] else { continue }
            let name = AlkuGramAssetNames.Jetton(symbol: plain(jetton["symbol"]) ?? "?", decimals: decimals(jetton), isVerified: jetton["verification"] as? String == "whitelist")
            for address in [jetton["address"], (balance["wallet_address"] as? [String: Any])?["address"]] {
                if let raw = (address as? String).flatMap(AlkuGramTonAddress.raw) { names[raw] = name }
            }
        }
        return names
    }

    static func nftName(_ json: [String: Any]) -> String? {
        let name = plain((json["metadata"] as? [String: Any])?["name"]), collection = plain((json["collection"] as? [String: Any])?["name"])
        let parts = [name, collection].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func decimals(_ jetton: [String: Any]) -> Int {
        let number = (jetton["decimals"] as? NSNumber)?.intValue ?? (jetton["decimals"] as? String).flatMap(Int.init) ?? 9
        return min(max(number, 0), 255)
    }

    /// Anyone can name a token: one line without control and direction marks, so a name cannot rewrite the text around it.
    static func plain(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let kept = text.unicodeScalars.filter { ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) || $0.value == 0x200D }
        let line = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? nil : String(line.prefix(64))
    }

    private static func escaped(_ address: String) -> String {
        address.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_:"))) ?? ""
    }
}
