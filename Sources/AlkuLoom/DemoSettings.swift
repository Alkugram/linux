import AlkuCore
import Foundation
import TDClient

/// Demo mode's answers for the settings pages of branch mac7-settings (the unit tests use it too): the account's profile,
/// colours and emoji, kept and told back in updates as TDLib does, so the pages run the code a real account uses. Invented.
public final class DemoSettings {
    public static var shared: DemoSettings?
    let server: FakeTDServer
    weak var account: Account?
    static func object(_ type: String, _ fields: [String: Any] = [:]) -> [String: Any] { DemoSecurity.object(type, fields) }

    public init(_ server: FakeTDServer, account: Account) {
        self.server = server
        self.account = account
        installProfile()
        installNotifications()
        installStorage()
        installWallpapers()
        installLanguages()
        installFolders()
    }

    var me: Int64 { account?.store.myId ?? 0 }

    var themes: [[String: Any]] = []

    // MARK: Profile

    /// The account's `user`, as last told.
    public private(set) var user: [String: Any] = [:]
    public private(set) var full: [String: Any] = [:]
    /// Bundled animations that stand for custom emoji, by id.
    static let emoji: [(id: String, file: String)] = ["duck_empty", "pirate_flag", "keychain", "change_sim", "share_folder", "code_note", "email_recovery", "global_autoremove"]
        .enumerated().map { ("51000000000000000\($0 + 10)", $1) }
    public var takenUsernames: Set<String> = ["linux", "marina"]

    func editUser(_ body: (inout [String: Any]) -> Void) {
        body(&user)
        let update = TDObject("updateUser", ["user": user])
        account?.store.apply(update) // the pages open before the queue runs
        server.push(update)
    }
    public func editFull(_ body: (inout [String: Any]) -> Void) {
        body(&full)
        server.push(TDObject("updateUserFullInfo", ["user_id": me, "user_full_info": full]))
    }
    public func setPremium(_ on: Bool) { editUser { $0["is_premium"] = on } }

    static func colors() -> [TDObject] {
        func accent(_ id: Int, _ base: Int, _ light: [Int], _ dark: [Int]) -> [String: Any] {
            object("accentColor", ["id": id, "built_in_accent_color_id": base, "light_theme_colors": light, "dark_theme_colors": dark, "min_channel_chat_boost_level": 5])
        }
        func profile(_ id: Int, _ palette: [Int], _ background: [Int]) -> [String: Any] {
            let colors = object("profileAccentColors", ["palette_colors": palette, "background_colors": background, "story_colors": background])
            return object("profileAccentColor", ["id": id, "light_theme_colors": colors, "dark_theme_colors": colors, "min_supergroup_chat_boost_level": 5, "min_channel_chat_boost_level": 7])
        }
        return [
            TDObject("updateAccentColors", ["colors": [
                accent(7, 0, [0xe15052, 0xf9ae63], [0xff9380, 0x992f37]), accent(8, 1, [0xe0802b, 0xfac534], [0xecb04e, 0xc35714]),
                accent(9, 2, [0xa05ff3, 0xf48fff], [0xc697ff, 0x5e31c8]), accent(10, 3, [0x27a910, 0xa7dc57], [0xa7eb6e, 0x167e2d]),
                accent(12, 5, [0x3391d4, 0x7dd3f0], [0x52bfff, 0x0b5494]), accent(14, 5, [0x247bed, 0xf04856, 0xffffff], [0x52bfff, 0x0b5494, 0xffffff]),
            ], "available_accent_color_ids": [5, 3, 1, 0, 2, 4, 6, 12, 10, 8, 7, 9, 14]]),
            TDObject("updateProfileAccentColors", ["colors": [
                profile(0, [0xba5650], [0xba5650]), profile(1, [0xc27c3e], [0xc27c3e]), profile(2, [0x956ac8], [0x956ac8]), profile(3, [0x49a355], [0x49a355]),
                profile(4, [0x3e97ad], [0x3e97ad]), profile(5, [0x5a8fbb], [0x5a8fbb]), profile(8, [0xcf7244, 0xcc6b60], [0xcc6b60, 0xcf7244]), profile(10, [0x5e8ad1, 0x7a60c8], [0x7a60c8, 0x5e8ad1]),
            ], "available_accent_color_ids": [5, 3, 1, 0, 2, 4, 10, 8]]),
        ]
    }

    /// Tells the account what it is; after the demo's own updates (which name the user).
    public func begin(premium: Bool = false) {
        for update in Self.colors() { account?.store.apply(update) }
        user = account?.store.users[me]?.raw.fields ?? Self.object("user", ["id": me])
        user["phone_number"] = "99966123456" // Telegram's test numbers
        user["usernames"] = Self.object("usernames", ["active_usernames": ["alku_linux", "penguin"], "disabled_usernames": ["gnome"], "editable_username": "alku_linux",
                                                      "collectible_usernames": ["penguin", "gnome"], "secondary_username": ""])
        user["accent_color_id"] = 5
        user["profile_accent_color_id"] = -1
        full = Self.object("userFullInfo", ["bio": Self.object("formattedText", ["text": "Chats, on Linux", "entities": [Any]()]), "personal_chat_id": 4001, "first_profile_audio": Demo.profileSongs(1000)[0],
                                            "birthdate": Self.object("birthdate", ["day": 17, "month": 9, "year": 1991]), "gift_count": 7, "rating": Self.object("userRating", ["level": 6, "is_maximum_level_reached": false, "rating": 1450, "current_level_rating": 1200, "next_level_rating": 2000])])
        user["is_premium"] = premium
        account?.store.apply(TDObject("updateUser", ["user": user]))
        account?.store.apply(TDObject("updateEmojiChatThemes", ["chat_themes": themes]))
    }

    /// The QR studio's backdrops and the kept looks of one's own code and one's chats'.
    private func installShareThemes() {
        let backdrops: [(String, Int, Int, Int, Int)] = [("Black", 0x363738, 0x0e0f0f, 0x6c6868, 0x8c8f91), ("Aquamarine", 0x60b195, 0x46abb4, 0x1f7b7b, 0xd7f5f0), ("Persimmon", 0xe7a75a, 0xc5714b, 0x93441f, 0xffe5cf),
                                                         ("Indigo Dye", 0x537991, 0x416a8d, 0x223f5c, 0xd2e6f5), ("Orchid", 0xb789e4, 0x8a5abc, 0x54307e, 0xeeddff), ("Fandango", 0xe28ab6, 0xa75889, 0x74305a, 0xffdcee),
                                                         ("Lemongrass", 0xaeb85a, 0x519341, 0x2a6120, 0xecf5c6), ("Ivory White", 0xbab6b1, 0xa29b94, 0x6e6861, 0xffffff)]
        server.on("getProfileShareThemeBackdrops") { _ in
            TDObject("profileShareThemeBackdrops", ["backdrops": backdrops.enumerated().map { i, b in
                Self.object("profileShareThemeBackdrop", ["id": i, "name": b.0, "colors": Self.object("upgradedGiftBackdropColors", ["center_color": b.1, "edge_color": b.2, "symbol_color": b.3, "text_color": b.4])])
            }])
        }
        server.on("setProfileShareTheme") { [unowned self] request in
            guard request.int("chat_id") == me else { return TDObject("ok") }
            let theme = request.object("theme")
            editFull { full in
                guard let theme, theme.type == "inputProfileShareThemeEmoji" else { full["share_theme"] = nil; return }
                full["share_theme"] = Self.object("profileShareThemeEmoji", ["emojis": theme["emojis"] ?? [Any](), "use_default_background": theme.bool("use_default_background"), "background_backdrop_id": theme.int("background_backdrop_id") ?? 0])
            }
            return TDObject("ok")
        }
    }

    private func installProfile() {
        installShareThemes()
        // The other people's are DemoProfiles'.
        server.on("getUserFullInfo", when: { [unowned self] in $0.int("user_id") == me }) { [unowned self] _ in TDObject(full) }
        server.on("setMainProfileTab") { [unowned self] request in editFull { $0["main_profile_tab"] = request.object("main_profile_tab")?.fields }; return TDObject("ok") }
        server.on("getUserPrivacySettingRules") { request in
            let type = request.object("setting")?.type == "userPrivacySettingShowBirthdate" ? "userPrivacySettingRuleAllowContacts" : "userPrivacySettingRuleAllowAll"
            return TDObject("userPrivacySettingRules", ["rules": [["@type": type]]])
        }
        server.on("setName") { [unowned self] request in
            guard request.string("first_name")?.isEmpty == false else { return DemoSecurity.error("FIRSTNAME_INVALID") }
            editUser { $0["first_name"] = request.string("first_name"); $0["last_name"] = request.string("last_name") ?? "" }
            return TDObject("ok")
        }
        server.on("setBio") { [unowned self] request in
            editFull { $0["bio"] = Self.object("formattedText", ["text": request.string("bio") ?? "", "entities": [Any]()]) }
            return TDObject("ok")
        }
        server.on("setBirthdate") { [unowned self] request in
            editFull { $0["birthdate"] = request.object("birthdate")?.fields }
            return TDObject("ok")
        }
        server.on("setPersonalChat") { [unowned self] request in editFull { $0["personal_chat_id"] = request.int("chat_id") ?? 0 }; return TDObject("ok") }
        server.on("getSuitablePersonalChats") { [unowned self] _ in
            let channels = (account?.store.chats.values.filter { $0.raw.object("type")?.bool("is_channel") == true }.map(\.id) ?? []).sorted()
            return TDObject("chats", ["total_count": channels.count, "chat_ids": channels])
        }

        func names(_ key: String) -> [String] { (user["usernames"] as? [String: Any])?[key] as? [String] ?? [] }
        func setNames(_ body: (inout [String: Any]) -> Void) {
            var usernames = user["usernames"] as? [String: Any] ?? [:]
            body(&usernames)
            editUser { $0["usernames"] = usernames }
        }
        server.on("checkChatUsername") { [unowned self] request in
            let name = request.string("username") ?? ""
            return TDObject(takenUsernames.contains(name) ? "checkChatUsernameResultUsernameOccupied" : name == "telegram" ? "checkChatUsernameResultUsernamePurchasable" : "checkChatUsernameResultOk")
        }
        server.on("setUsername") { [unowned self] request in
            let name = request.string("username") ?? ""
            guard !takenUsernames.contains(name) else { return DemoSecurity.error("USERNAME_OCCUPIED") }
            setNames { fields in
                let old = fields["editable_username"] as? String ?? ""
                var active = (fields["active_usernames"] as? [String] ?? []).filter { $0 != old }
                if !name.isEmpty { active.insert(name, at: 0) }
                fields["active_usernames"] = active
                fields["editable_username"] = name
            }
            return TDObject("ok")
        }
        server.on("toggleUsernameIsActive") { request in
            let name = request.string("username") ?? "", on = request.bool("is_active")
            setNames { fields in
                fields["active_usernames"] = names("active_usernames").filter { $0 != name } + (on ? [name] : [])
                fields["disabled_usernames"] = names("disabled_usernames").filter { $0 != name } + (on ? [] : [name])
            }
            return TDObject("ok")
        }
        server.on("reorderActiveUsernames") { request in
            setNames { $0["active_usernames"] = request["usernames"] as? [String] ?? [] }
            return TDObject("ok")
        }

        server.on("setAccentColor") { [unowned self] request in
            guard user["is_premium"] as? Bool == true else { return DemoSecurity.error("PREMIUM_ACCOUNT_REQUIRED") }
            editUser { $0["accent_color_id"] = request.int("accent_color_id"); $0["background_custom_emoji_id"] = request["background_custom_emoji_id"] }
            return TDObject("ok")
        }
        server.on("setProfileAccentColor") { [unowned self] request in
            guard user["is_premium"] as? Bool == true else { return DemoSecurity.error("PREMIUM_ACCOUNT_REQUIRED") }
            editUser { $0["profile_accent_color_id"] = request.int("profile_accent_color_id"); $0["profile_background_custom_emoji_id"] = request["profile_background_custom_emoji_id"] }
            return TDObject("ok")
        }
        server.on("setEmojiStatus") { [unowned self] request in
            editUser { $0["emoji_status"] = request.object("emoji_status")?.fields }
            return TDObject("ok")
        }
        let ids = Self.emoji.map(\.id)
        for type in ["getThemedEmojiStatuses", "getDefaultEmojiStatuses", "getThemedChatEmojiStatuses", "getDefaultChatEmojiStatuses"] { server.on(type) { _ in TDObject("emojiStatusCustomEmojis", ["custom_emoji_ids": ids]) } }
        server.on("getRecentEmojiStatuses") { _ in TDObject("emojiStatuses", ["emoji_statuses": [Any]()]) }

        func sticker(_ index: Int) -> [String: Any] {
            Self.object("sticker", ["id": ids[index], "set_id": "1", "width": 512, "height": 512, "emoji": "🙂", "format": ["@type": "stickerFormatTgs"],
                                    "full_type": Self.object("stickerFullTypeCustomEmoji", ["custom_emoji_id": ids[index], "needs_repainting": false]),
                                    "sticker": Self.object("file", ["id": 880_000 + index, "size": 1, "expected_size": 1])])
        }
        for type in ["getDefaultBackgroundCustomEmojiStickers", "getDefaultProfilePhotoCustomEmojiStickers", "getDefaultChatPhotoCustomEmojiStickers"] {
            server.on(type) { _ in TDObject("stickers", ["stickers": ids.indices.map(sticker)]) }
        }
        let others = server.answer("getCustomEmojiStickers") // the demo's sticker sets
        server.on("getCustomEmojiStickers") { request in
            let asked = (request["custom_emoji_ids"] as? [Any] ?? []).map { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue ?? "" }
            return TDObject("stickers", ["stickers": asked.compactMap { ids.firstIndex(of: $0) }.map(sticker) + (others?(request).objects("stickers") ?? []).map(\.fields)])
        }
        server.on("downloadFile") { request in
            guard let id = request.int("file_id"), let item = Self.emoji.indices.contains(Int(id) - 880_000) ? Self.emoji[Int(id) - 880_000] : nil,
                  let path = AuthAnimationLayer.path(item.file) else { return TDObject("ok") }
            return TDObject("file", ["id": id, "local": Self.object("localFile", ["is_downloading_completed": true, "path": path])])
        }

        // A photo: the upload is told in steps, then it is the account's.
        server.on("preliminaryUploadFile") { [unowned self] request in
            uploads += 1
            let id = 890_000 + uploads, path = request.object("file")?.string("path") ?? ""
            uploaded[id] = path
            func file(_ part: Int) -> [String: Any] {
                Self.object("file", ["id": id, "size": 100, "expected_size": 100, "local": Self.object("localFile", ["path": path, "is_downloading_completed": true]),
                                     "remote": Self.object("remoteFile", ["is_uploading_active": part < 100, "is_uploading_completed": part >= 100, "uploaded_size": part])])
            }
            for (i, part) in [30, 70, 100].enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + uploadStep * Double(i + 1)) { [weak self] in
                    if self?.uploaded[id] != nil { self?.server.push(TDObject("updateFile", ["file": file(part)])) }
                }
            }
            return TDObject(file(0))
        }
        server.on("cancelPreliminaryUploadFile") { [unowned self] request in uploaded[Int(request.int("file_id") ?? 0)] = nil; return TDObject("ok") }
        server.on("setProfilePhoto") { [unowned self] request in
            guard let id = request.object("photo")?.object("photo")?.int("id"), let path = uploaded[Int(id)] else { return TDObject("ok") }
            // The app deletes its copy when it is done.
            let kept = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-demo-avatar-\(id).jpg").path
            try? FileManager.default.removeItem(atPath: kept)
            try? FileManager.default.copyItem(atPath: path, toPath: kept)
            let file = Self.object("file", ["id": Int(id) + 1000, "local": Self.object("localFile", ["is_downloading_completed": true, "path": kept])])
            editUser { $0["profile_photo"] = Self.object("profilePhoto", ["id": "1", "small": file, "big": file]) }
            return TDObject("ok")
        }
    }
    private var uploads = 0
    private var uploaded: [Int: String] = [:]
    /// How long each step of a demo upload takes.
    public var uploadStep = 0.4
}
