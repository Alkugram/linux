import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Your Name Color (`selectColor`, settings.selectcolor.loom): the colour and icon of the account's name and replies, and of
/// its profile page. Choices stay on the page until Apply.
extension SettingsLibrary {
    struct ColorDraft: Equatable {
        var name = 0
        var nameIcon: String?
        /// -1: none.
        var profile = -1
        var profileIcon: String?
        var saving = false
    }

    private func savedColors() -> ColorDraft {
        let raw = me?.raw
        func icon(_ key: String) -> String? { raw?.int(key).flatMap { $0 == 0 ? nil : String($0) } }
        return ColorDraft(name: Int(raw?.int("accent_color_id") ?? 0), nameIcon: icon("background_custom_emoji_id"),
                          profile: Int(raw?.int("profile_accent_color_id") ?? -1), profileIcon: icon("profile_background_custom_emoji_id"))
    }

    var colors: AccountColors { AccountColors(account.store) }

    /// The swatch on Edit Profile and Appearance: the name's colour, and the profile's beside it.
    func nameColorImage() -> (name: String, width: Int) {
        let saved = savedColors(), dark = isDark
        var parts = [AccountColors.hex(colors.name(saved.name, dark: dark))]
        if let profile = colors.profile(saved.profile, dark: dark) { parts.append(AccountColors.hex(profile.palette)) }
        return ("settings:nameColor:" + parts.joined(separator: ":"), parts.count == 2 ? 42 : 24)
    }

    func openColors() {
        colorDraft = savedColors()
        onPush?("settings.selectcolor", "Appearance.YourNameColor", [:])
    }

    func editDraft(_ body: (inout ColorDraft) -> Void) {
        var draft = colorDraft ?? savedColors()
        body(&draft)
        colorDraft = draft
        publish(["selectColor.state"])
    }

    func colorData() -> Value {
        guard let user = me else { return .record(["ready": .bool(false)]) }
        let saved = savedColors(), draft = colorDraft ?? saved, dark = isDark
        var same = draft
        same.saving = false
        let cover = colors.profile(draft.profile, dark: dark)?.background ?? []
        // A light cover takes black text, any other white (the page's own colours without a cover).
        let light = cover.first.map { rgb in Double(max(rgb >> 16 & 0xff, rgb >> 8 & 0xff, rgb & 0xff)) + Double(min(rgb >> 16 & 0xff, rgb >> 8 & 0xff, rgb & 0xff)) > 408 } ?? false
        let status = CustomEmoji.status(user.raw)
        let palette = self.palette
        return .record([
            "ready": .bool(true), "source": .string("account"), "destination": .string("all"), "isPremium": .bool(isPremium),
            "changed": .bool(same != saved), "saving": .bool(draft.saving), "peerTitle": .string(user.name), "subscribers": .null,
            "bubbled": .bool(bubbled), "chatBackground": .string(palette?["chatBackground"].hex ?? "#ffffff"),
            "previewChatMedia": .string("chatPreview:name:\(draft.name)"),
            "nameColors": colors.swatches(profile: false, dark: dark), "selectedNameColor": .string(String(draft.name)),
            "nameIconImage": .string(draft.nameIcon.map { emojiImage($0) } ?? ""), "nameIconBadge": .string(""), "nameIconBadgeWidth": .int(0),
            "canResetName": .bool(draft.name != saved.name),
            "profileAvatar": .string(avatars.name(forUser: user, id: user.id, size: 120)),
            "profileBgMedia": .string("profileCover:\(AccountColors.hex(cover)):\(draft.profileIcon ?? "")"),
            "profileTextColor": .string(cover.isEmpty ? "text" : light ? "#000000" : "#ffffff"),
            "profileSubtextColor": .string(cover.isEmpty ? "listGray" : light ? "#00000066" : "#ffffffaa"),
            "profileStatusMedia": .string(status), "profileStatusWidth": .int(status.isEmpty ? 0 : 20), "profileStatusHeight": .int(status.isEmpty ? 0 : 20),
            "profileColors": colors.swatches(profile: true, dark: dark), "selectedProfileColor": .string(draft.profile < 0 ? "" : String(draft.profile)),
            "profileIconImage": .string(draft.profileIcon.map { emojiImage($0) } ?? ""), "profileIconBadge": .string(""), "profileIconBadgeWidth": .int(0),
            "canResetProfile": .bool(draft.profile >= 0),
            "wallpaperBadge": .string(""), "wallpaperBadgeWidth": .int(0), "emojiPackIconImage": .string(""), "emojiPackBadge": .string(""), "emojiPackBadgeWidth": .int(0),
            "showGifts": .bool(false), "hasCollections": .bool(false), "collections": .list([]), "selectedCollection": .int(0), "selectedCollectionId": .int(-1),
            "resaleLoading": .bool(false), "resaleEmpty": .bool(false), "giftRows": .list([]), "selectedGiftId": .string(""), "buyPrice": .string(""),
        ])
    }

    func installSelectColor(_ libraries: LoomLibraries) {
        source(libraries, "selectColor.state") { [weak self] _ in self?.colorData() ?? .null }
        action(libraries, "selectColor.toggleColor") { [weak self] args in
            guard args.count == 2, let id = Int(args[0].text) else { return }
            self?.editDraft { if args[1].text == "name" { $0.name = id } else { $0.profile = $0.profile == id ? -1 : id } }
        }
        action(libraries, "selectColor.resetColor") { [weak self] args in
            guard let saved = self?.savedColors() else { return }
            self?.editDraft {
                if args.first?.text == "name" { $0.name = saved.name; $0.nameIcon = saved.nameIcon } else { $0.profile = -1; $0.profileIcon = nil }
            }
        }
        action(libraries, "selectColor.showEmojiPanel") { [weak self] args in
            guard let self else { return }
            let name = args.first?.text == "name", draft = self.colorDraft ?? self.savedColors()
            self.chooseEmoji(title: self.strings(name ? "SelectColor.Icon.Select.Replies" : "SelectColor.Icon.Select.Profile"),
                             sections: [("", TDObject("getDefaultBackgroundCustomEmojiStickers"))], removes: (name ? draft.nameIcon : draft.profileIcon) != nil) { [weak self] pick in
                guard let pick else { return }
                self?.editDraft { if name { $0.nameIcon = pick.id } else { $0.profileIcon = pick.id } }
            }
        }
        libraries.implementAction("selectColor.apply") { [weak self] args, call in
            defer { call.reply() }
            guard let self, let draft = self.colorDraft, args.count == 3 else { return }
            let saved = self.savedColors()
            var requests: [TDObject] = []
            if draft.name != saved.name || draft.nameIcon != saved.nameIcon {
                requests.append(TDObject("setAccentColor", ["accent_color_id": draft.name, "background_custom_emoji_id": draft.nameIcon ?? "0"]))
            }
            if draft.profile != saved.profile || draft.profileIcon != saved.profileIcon {
                requests.append(TDObject("setProfileAccentColor", ["profile_accent_color_id": draft.profile, "profile_background_custom_emoji_id": draft.profileIcon ?? "0"]))
            }
            self.editDraft { $0.saving = true }
            Task { @MainActor in
                var sent = true
                for request in requests where sent {
                    do { _ = try await self.account.client.request(request) } catch {
                        FileHandle.standardError.write(Data("alkugram: \(request.type): \(error)\n".utf8))
                        sent = false
                    }
                }
                self.editDraft { $0.saving = false }
                call.send(args[sent ? 0 : 1].text, [])
            }
        }
        for name in ["showChannelWallpaper", "showEmojiPack", "boost", "selectCollection", "browseGifts", "wearCollectible", "buyAndApply", "loadMore", "cancel"] {
            action(libraries, "selectColor." + name) { _ in }
        }
    }
}

extension SettingsLibrary {
    /// What a page's chat preview shows (ChatPreviews).
    public func previewScene(_ name: String) -> ChatPreviews.Scene? {
        let edited = name.hasPrefix("editThemePreview:") ? themeDraft.map { bubbled ? $0.palette : $0.palette.withoutBubbles } : nil
        guard let palette = edited ?? (name.hasPrefix("appearance.preview:accent") ? accentDraft?.palette ?? self.palette : self.palette) else { return nil }
        var scene = ChatPreviews.Scene(palette: palette)
        if name.hasPrefix("appearance.preview:") {
            // AppearancePreviewRows.messages.
            scene.sender = strings("AppearanceSettings.ChatPreview.UserName2")
            scene.colorId = 5
            scene.me = strings("AppearanceSettings.ChatPreview.UserName1")
            scene.messages = [(strings("AppearanceSettings.ChatPreview.1"), true, nil), (strings("AppearanceSettings.ChatPreview.2"), false, 0), (strings("AppearanceSettings.ChatPreview.3"), true, nil)]
        }
        if name.hasPrefix("editThemePreview:") {
            // EditThemeLoomLibrary.editThemePreviewMessages.
            scene.sender = strings("AppearanceSettings.ChatPreview.UserName2")
            scene.colorId = 5
            scene.me = strings("AppearanceSettings.ChatPreview.UserName1")
            scene.messages = [(strings("AppearanceSettings.ChatPreview.FirstText"), false, nil), (strings("AppearanceSettings.ChatPreview.SecondText"), true, nil)]
        }
        if name.hasPrefix("wpPreview:") {
            let kind = name.hasPrefix("wpPreview:photo") ? "Chat.WP." : "Chat.WP.Color."
            scene.messages = [(strings(kind + "FirstMessage"), false, nil), (strings(kind + "SecondMessage"), true, nil)]
        }
        if name.hasPrefix("chatPreview:name:") {
            // SelectColorSession.previewItem: a reply to your own message, in your name's colour (or a channel's: "…:<colour>:<chat>").
            let parts = name.split(separator: ":")
            scene.sender = parts.count > 3 ? Int64(parts[3]).flatMap { account.store.chats[$0]?.title } ?? "" : me?.name ?? ""
            scene.colorId = parts.count > 2 ? Int(parts[2]) ?? 0 : 0
            scene.messages = [(strings("SelectColor.Message1"), false, nil), (strings("SelectColor.Message2"), false, 0)]
        }
        return scene
    }
}
