import AlkuCore
import Foundation
import TDClient

/// `--demo-marks`: emoji statuses, scam and fake people, a verified group and a bot an organisation verified.
public enum DemoMarks {
    public static func updates(_ store: Store) -> [TDObject] {
        func user(_ id: Int64, status: Int64? = nil, premium: Bool? = nil, _ marks: [String: Any]? = nil) -> TDObject? {
            guard var fields = store.users[id]?.raw.fields else { return nil }
            if let status { fields["emoji_status"] = Self.status(status) }
            if let premium { fields["is_premium"] = premium }
            if let marks { fields["verification_status"] = marks.merging(["@type": "verificationStatus"]) { a, _ in a } }
            return TDObject("updateUser", ["user": fields])
        }
        var all = [
            user(2001, status: DemoStickers.heart, premium: true),
            user(2002, ["is_scam": true]),
            user(2003, premium: true),
            user(2004, ["bot_verification_icon_custom_emoji_id": String(DemoStickers.mono)]),
            user(2005, status: DemoStickers.mono, ["is_verified": true]),
            user(2006, ["is_fake": true]),
        ].compactMap { $0 }
        for (chat, status) in [(2001, DemoStickers.heart), (2005, DemoStickers.mono)] as [(Int64, Int64)] {
            all.append(TDObject("updateChatEmojiStatus", ["chat_id": chat, "emoji_status": Self.status(status)]))
        }
        // Marina's replies stand on an emoji, the look channel's in a collectible's colours with its symbol.
        if var marina = all.first?.object("user")?.fields {
            marina["background_custom_emoji_id"] = String(DemoStickers.mono)
            all.append(TDObject("updateUser", ["user": marina]))
        }
        all.append(TDObject("updateChatAccentColors", ["chat_id": Demo.lookChat, "accent_color_id": 0, "background_custom_emoji_id": "0", "upgraded_gift_colors": [
            "@type": "upgradedGiftColors", "id": "1", "model_custom_emoji_id": String(DemoStickers.heart), "symbol_custom_emoji_id": String(DemoStickers.mono),
            "light_theme_accent_color": 0x7a4bd0, "light_theme_colors": [0x7a4bd0, 0xd04b9a], "dark_theme_accent_color": 0xb79bf0, "dark_theme_colors": [0xb79bf0, 0xf09bc8]] as [String: Any]]))
        if var group = store.supergroups[1]?.fields {
            group["verification_status"] = ["@type": "verificationStatus", "is_verified": true]
            all.append(TDObject("updateSupergroup", ["supergroup": group]))
        }
        return all
    }

    /// `--demo-accounts`: two other accounts for Settings, one with SCAM and one with an emoji status.
    public static var accounts: [AccountFolder] {
        func folder(_ name: String, _ id: Int64, _ first: String, _ last: String, _ fields: [String: Any]) -> AccountFolder {
            let user = TDObject("user", fields)
            return AccountFolder(name: name, url: URL(fileURLWithPath: "/nonexistent/" + name),
                                 info: AccountInfo(userId: id, firstName: first, lastName: last, phone: "1555010\(id)", testDC: false, marks: PeerMarks.remembered(user)))
        }
        return [folder("demo-2", 21, "Alku", "Work", ["verification_status": ["@type": "verificationStatus", "is_scam": true] as [String: Any]]),
                folder("demo-3", 22, "Alku", "Tests", ["emoji_status": status(DemoStickers.heart), "is_premium": true])]
    }

    static func status(_ id: Int64) -> [String: Any] {
        ["@type": "emojiStatus", "expiration_date": 0, "type": ["@type": "emojiStatusTypeCustomEmoji", "custom_emoji_id": String(id)] as [String: Any]]
    }
}
