import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient

/// The colours of a collectible username's card, picked by the name as Telegram for Android does (AlkuGramUsernameCard on
/// the Mac): Java's `String.hashCode` of the lowercased name, modulo 19 gift backdrops.
struct UsernameCardPalette: Equatable {
    let center: UInt32, edge: UInt32, pattern: UInt32, text: UInt32

    static let all: [UsernameCardPalette] = [
        .init(center: 0xc2af64, edge: 0x887e45, pattern: 0x594c04, text: 0xf5ebbc), // Light Olive
        .init(center: 0xdab345, edge: 0xb1802a, pattern: 0x7a3100, text: 0xffedc7), // Amber
        .init(center: 0x95b457, edge: 0x3d9755, pattern: 0x046b06, text: 0xc2efbe), // Malachite
        .init(center: 0x78c585, edge: 0x42a171, pattern: 0x006532, text: 0xb9f9d9), // Emerald
        .init(center: 0x5abea6, edge: 0x3d95ba, pattern: 0x02648d, text: 0xb6efff), // Pacific Cyan
        .init(center: 0x6c9edd, edge: 0x5c6ec9, pattern: 0x1239a2, text: 0xd3e1ff), // Navy Blue
        .init(center: 0xa980f3, edge: 0x5b62d8, pattern: 0x3722ab, text: 0xd8d8ff), // Electric Indigo
        .init(center: 0xca70c6, edge: 0x9662d4, pattern: 0x620fb4, text: 0xebceff), // Electric Purple
        .init(center: 0xe36692, edge: 0xc9497c, pattern: 0x750230, text: 0xffd6e6), // Mexican Pink
        .init(center: 0xf05f4f, edge: 0xc43949, pattern: 0x690009, text: 0xffb7a6), // Fire Engine
        .init(center: 0xa35e66, edge: 0x6d414a, pattern: 0x340307, text: 0xe7bcc0), // Burgundy
        .init(center: 0xda896b, edge: 0xc4654f, pattern: 0x891200, text: 0xffd9d2), // Coral Red
        .init(center: 0x97a2ac, edge: 0x63727c, pattern: 0x334552, text: 0xdfe4e8), // Steel Grey
        .init(center: 0x6ba97c, edge: 0x3e7970, pattern: 0x0b4833, text: 0xd8f5e5), // Pine Green
        .init(center: 0xa46e58, edge: 0x74443b, pattern: 0x3e0a02, text: 0xe4b6ac), // Chocolate
        .init(center: 0x363738, edge: 0x0e0f0f, pattern: 0x6c6868, text: 0x8c8f91), // Black
        .init(center: 0x537991, edge: 0x416479, pattern: 0x031b29, text: 0xc2dcee), // Indigo Dye
        .init(center: 0x7596f9, edge: 0x6862e4, pattern: 0x2828bc, text: 0xcfddff), // Neon Blue
        .init(center: 0x9d74c1, edge: 0x794da0, pattern: 0x3e0a6b, text: 0xe0bdfe), // Grape
    ]

    static func palette(username: String) -> UsernameCardPalette {
        let hash = username.lowercased().utf16.reduce(Int32(0)) { $0 &* 31 &+ Int32($1) }, count = Int32(all.count)
        return all[Int((hash % count + count) % count)]
    }

    static func hex(_ value: UInt32) -> String { String(format: "#%06X", value & 0xFFFFFF) }
}

extension StarsLibrary {
    /// The Mac's window of a username bought on Fragment (fragment.collectible.loom). What it cost comes from Telegram alone
    /// (`getCollectibleItemInfo`); the dollar price of the purchase's day, as on the Mac, once `market` may ask for it. `otherwise`
    /// runs when Telegram knows nothing of it.
    public func openUsername(_ username: String, owner: Int64, otherwise: @escaping () -> Void) {
        openCollectible(["@type": "collectibleItemTypeUsername", "username": username], owner, { $0.usernameCard(username, owner, $1) }, otherwise)
    }

    /// The same window for a +888 number: without the coloured card, as on the Mac.
    public func openNumber(_ digits: String, owner: Int64, otherwise: @escaping () -> Void) {
        openCollectible(["@type": "collectibleItemTypePhoneNumber", "phone_number": digits], owner, { $0.numberCard(digits, owner, $1) }, otherwise)
    }

    private func openCollectible(_ type: [String: Any], _ owner: Int64, _ card: @escaping (StarsLibrary, TDObject) -> Value, _ otherwise: @escaping () -> Void) {
        account.client.send(TDObject("getCollectibleItemInfo", ["type": type])) { [weak self] info in
            guard let self else { return }
            guard info.type == "collectibleItemInfo" else { return otherwise() }
            self.need([owner])
            self.open("fragment.collectible", libraries: ["collectible"]) { [weak self] libraries in
                self?.source(libraries, "collectible.info") { [weak self] _ in self.map { card($0, info) } ?? .null }
                self?.action(libraries, "collectible.copy") { me, args, _ in if let text = args.first?.asString, !text.isEmpty { me.copy(text) } }
            }
        }
    }

    func numberCard(_ digits: String, _ owner: Int64, _ info: TDObject) -> Value {
        collectible("phoneNumber", digits, formatted: .string(ChatHistoryLibrary.formatPhone(digits)), owner, info, card: .null)
    }

    func usernameCard(_ username: String, _ owner: Int64, _ info: TDObject) -> Value {
        let colors = UsernameCardPalette.palette(username: username), date = StarsFormat.mediumDate(info.int("purchase_date") ?? 0)
        return collectible("username", username, formatted: .null, owner, info, card: .record([
            "center": .string(UsernameCardPalette.hex(colors.center)), "edge": .string(UsernameCardPalette.hex(colors.edge)), "pattern": .string(UsernameCardPalette.hex(colors.pattern)),
            "text": .string(UsernameCardPalette.hex(colors.text)), "subtitle": .string(alkuL("Коллекционный юзернейм · куплен \(date)", "Collectible username · bought \(date)")),
        ]))
    }

    private func collectible(_ kind: String, _ subject: String, formatted: Value, _ owner: Int64, _ info: TDObject, card: Value) -> Value {
        var peer: [String: Value] = ["avatar": .string(avatar(owner, 30))]
        if let user = account.store.users[owner]?.raw {
            var fields: [String: Value] = ["anonymous": .bool(false)]
            for (key, field) in [("firstName", "first_name"), ("lastName", "last_name"), ("phone", "phone_number")] {
                fields[key] = user.string(field).flatMap { $0.isEmpty ? nil : .string($0) } ?? .null
            }
            peer["user"] = .record(LoomRecord(fields))
        } else { peer["title"] = .string(name(owner)) }
        // TON's amounts are in billionths; another coin's too, as the Mac takes them.
        let coin = info.string("cryptocurrency").flatMap { $0.isEmpty ? nil : $0 } ?? "TON"
        return .record([
            "ready": .bool(true), "kind": .string(kind), "subject": .string(subject), "formattedPhone": formatted, "date": .string(StarsFormat.mediumDate(info.int("purchase_date") ?? 0)),
            "crypto": .string(StarsFormat.decimal(info.int("cryptocurrency_amount") ?? 0) + (coin == "TON" ? "" : " " + coin)),
            "fiat": .string(market?.purchasePrice(info) { [weak self] in self?.setNeedsUpdate() } ?? ServiceText.money(info.int("amount") ?? 0, info.string("currency") ?? "USD")), "url": .string(info.string("url") ?? ""), "peer": .record(LoomRecord(peer)),
            "card": card,
        ])
    }
}

extension ProfileLibrary {
    private var usernames: TDObject? { (userId == nil ? group : userRaw)?.object("usernames") }

    /// The Mac's row of someone with several names: "@anna", and under it "also @anya".
    func usernamesText(_ first: String) -> String {
        let others = (usernames?["active_usernames"] as? [String] ?? []).filter { $0 != first }.map { "@" + $0 }
        guard !others.isEmpty else { return "@" + first }
        return StarsFormat.fill(string("PeerInfo.Usernames.List", "%1$@\nalso %2$@"), "@" + first, others.joined(separator: ", "))
    }

    /// The row's text in pieces: every name is a link of its own.
    func usernamePieces(_ row: Row, _ color: (link: RGBA, text: RGBA)) -> [TextPiece] {
        var pieces: [TextPiece] = [], rest = Substring(row.value)
        while let at = rest.firstIndex(of: "@") {
            if at > rest.startIndex { pieces.append(TextPiece(String(rest[..<at]), Self.regular14, color.text)) }
            let end = rest[rest.index(after: at)...].firstIndex { !($0.isLetter || $0.isNumber || $0 == "_") } ?? rest.endIndex, name = String(rest[at..<end])
            pieces.append(TextPiece(name, Self.regular14, color.link, link: "username:" + name.dropFirst()))
            rest = rest[end...]
        }
        if !rest.isEmpty { pieces.append(TextPiece(String(rest), Self.regular14, color.text)) }
        return pieces
    }

    /// A name was clicked: a bought one opens its card, any other is copied (UserInfoEntries, ChannelInfoEntries).
    func openUsername(_ name: String, copies text: String) {
        guard let onCollectible, let owner = userId ?? chat?.id, (usernames?["collectible_usernames"] as? [String])?.contains(where: { $0.lowercased() == name.lowercased() }) == true else { onCopy?(text); return }
        onCollectible(name, owner) { [weak self] in self?.onCopy?(text) }
    }

    /// A +888 number opens its window (UserInfoEntries.phoneNumber); any other is copied.
    func openNumber(_ row: Row) {
        let digits = String((row.copy ?? "").dropFirst()), copy = { [weak self] () -> Void in self?.onCopy?(row.copy ?? row.value) }
        guard digits.hasPrefix("888"), let onCollectibleNumber, let userId else { return copy() }
        onCollectibleNumber(digits, userId, copy)
    }
}
