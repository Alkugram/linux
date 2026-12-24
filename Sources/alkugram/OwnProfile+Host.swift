import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// One's own profile page (Settings ▸ My Profile), and what a profile's header does beyond peer.info.page.loom: its
/// colours, the balance pill, the gifts round the photo. The page is a profile like any other, over the Settings section
/// that was open (PaneNavigator); Edit opens the form over it and Back returns.
///
/// Demo mode: `--profile-color <id>` and `--profile-worn` dress the open demo's people in a profile colour and a worn gift.
@MainActor final class OwnProfile {
    private unowned let app: AppContext
    private let profile: ProfileLibrary, column: ProfileColumnView
    private var themes: [String: LoomTheme] = [:]
    /// One's own page is shown, not Saved Messages' (from that chat's header).
    private var isShown: Bool { profile.kind == .saved && profile.current?.fromChat == false }

    init(_ app: AppContext, profile: ProfileLibrary, column: ProfileColumnView, stars: StarsLibrary?) {
        self.app = app
        self.profile = profile
        self.column = column
        column.fillsPane = true
        shell.infoIsPage = true
        column.themes = { [weak self] look in
            guard let self, let look else { return appTheme.loomTheme }
            if let theme = self.themes[look.key] { return theme }
            let theme = appTheme.colored(look.palette).theme
            if self.themes.count > 8 { self.themes = [:] }
            self.themes[look.key] = theme
            return theme
        }
        app.onTheme { [weak self] _ in
            self?.themes = [:]
            self?.column.restyle(force: true)
            self?.profile.update()
        }
        profile.ownBalance = { walletLibrary?.pillBalance }
        profile.isPlayingProfile = { voice.queue.profile == $0 && voice.isPlaying }
        profile.stickerName = { customEmoji.sticker($0) }
        profile.useStickers(of: customEmoji)
        // A photo that moves, and the photo's menu while a click opens the stories.
        let layers = column.photoView.hostedLayers
        column.photoView.hostedLayers = { mediaPlayback.hostedLayer($0) ?? layers?($0) }
        column.photoView.onEmit = { [weak profile, weak column] name, _ in
            guard name == "photoMenu", let profile, let column, profile.canOpenPhotoMenu, let peer = profile.current?.peer else { return }
            app.showMenu([MenuItem("photo", "PeerInfo.Context.OpenPhoto", "Open Photo", icon: "menu_shared_media")],
                         at: column.photoView.menuEvent.map { app.shell.convert($0.locationInWindow, from: nil) }) { [weak profile] _ in profile?.onPhoto?(peer) }
        }
        scriptPlaces["orbitgift"] = { [weak column] in column?.orbit.frontGift }
        column.orbit.song = { voice.queue.profile == $0 ? voice.player : nil }
        profile.onOpenGift = { [weak stars] in stars?.openReceived($0, owner: $1) }
        if stars != nil { profile.onGift = { [weak stars] in stars?.openCatalogue(for: $0) } }
        let kind = profile.editKind
        profile.editKind = { [weak self] page in
            if self?.isShown == true { return true }
            return kind?(page) ?? false
        }
        let act = profile.onAction
        profile.onAction = { [weak self] id, chat in
            guard let self else { return }
            switch id {
            case "edit" where self.isShown: self.edit()
            case "wallet": walletLibrary?.open()
            case "gift": self.profile.onGift?(chat)
            case "search":
                // The chat it came from again, else the chat over it (PeerInfoArguments.searchChat).
                navigator.showChat(chat)
                app.after(0.1) { app.pane.openSearch(); LoomTransaction.flush() }
            case "discussion":
                if let linked = self.profile.fullInfo?.int("linked_chat_id") { act?("openChat", linked) }
            case "archivedStories": storyPosting?.onList(true, of: chat)
            case "stats", "boosts", "manage:admins", "manage:members", "manage:stats", "manage:removed", "manage:log", "addMembers": adminHost?.manage(chat, id.replacingOccurrences(of: "manage:", with: ""))
            case "deleteGroup": chatMenu.perform("delete", chat: chat, at: profileMenuPoint(), in: shell.bounds.size)
            default: act?(id, chat)
            }
        }
        // Settings' header: the photo opens one's own stories, else the photos; its menu, the photos in any case.
        app.settings.rowOpeners["info-avatar"] = {
            guard let me = app.account.store.myId else { return false }
            if app.account.stories.active[me]?.ring.total ?? 0 > 0 { openStories(me) } else { peersHost?.openPhotos(me, own: true) }
            return true
        }
        app.onAccountChange { type in if type == "updateChatActiveStories" || type == "updateStoryDeleted" { tabPages.setNeedsUpdate() } }
        let menu = tabPages.onSettingsMenu
        tabPages.onSettingsMenu = { id in
            guard id == "info-avatar" else { return menu?(id) ?? false }
            guard let me = app.account.store.myId, app.account.stories.active[me]?.ring.total ?? 0 > 0 else { return true }
            app.showMenu([MenuItem("photo", "PeerInfo.Context.OpenPhoto", "Open Photo", icon: "menu_shared_media")], at: PointerScript.last ?? app.window.mouseLocationOutsideOfEventStream) { _ in
                peersHost?.openPhotos(me, own: true)
            }
            return true
        }
        guard app.demo != nil else { return }
        let color = app.option("--profile-color").flatMap(Int.init), worn = app.flag("--profile-worn")
        if color != nil || worn { app.after(0.15) { self.dress(color, worn: worn) } }
        DemoProfiles.moves = app.flag("--profile-photo-moving")
        // A person whose stories only their ring tells of, and a server that takes its time over them.
        if let wait = app.option("--slow-stories").flatMap(Double.init), let server = app.demo?.server {
            server.on("getChatActiveStories", TDObject("error", ["code": 404, "message": "Not Found"]))
            server.slow("getChatActiveStories", by: wait)
            stories.loadsFromServer = true
            app.after(0.1) {
                guard var user = app.account.store.users[2004]?.raw.fields else { return }
                user["active_story_state"] = ["@type": "activeStoryStateUnread"]
                app.account.store.apply(TDObject("updateUser", ["user": user]))
            }
        }
        if app.flag("--profile-photo") || DemoProfiles.moves { app.after(0.15) { self.givePhoto() } }
    }

    func open() {
        guard let me = app.account.store.myId else { return }
        app.openProfile(me)
    }

    private func edit() {
        pushSettingsPage("settings.editAccountInfo")
        navigator.pushSettings()
    }

    // MARK: - Demo

    /// `--profile-photo`: they get a photo with a file, drawn here.
    private func givePhoto() {
        guard let path = DemoProfiles.drawnPhoto() else { return }
        let file: [String: Any] = ["@type": "file", "id": 990_001, "local": ["@type": "localFile", "is_downloading_completed": true, "path": path] as [String: Any]]
        for id in [app.account.store.myId ?? 0, 2002, 2004, 2005] {
            guard var user = app.account.store.users[id]?.raw.fields else { continue }
            user["profile_photo"] = ["@type": "profilePhoto", "id": "990001", "small": file, "big": file] as [String: Any]
            app.account.store.apply(TDObject("updateUser", ["user": user]))
        }
        profile.update()
    }

    private func dress(_ color: Int?, worn: Bool) {
        for id in [app.account.store.myId ?? 0, 2001] {
            guard var user = app.account.store.users[id]?.raw.fields else { continue }
            if let color { user["profile_accent_color_id"] = color; user["profile_background_custom_emoji_id"] = String(DemoStickers.heart) }
            if worn {
                user["emoji_status"] = ["@type": "emojiStatus", "expiration_date": 0, "type": [
                    "@type": "emojiStatusTypeUpgradedGift", "upgraded_gift_id": "5880000000000000001", "gift_title": "Loom Shuttle", "gift_name": "LoomShuttle-2048", "model_custom_emoji_id": String(DemoStickers.heart),
                    "symbol_custom_emoji_id": String(DemoStickers.heart),
                    "backdrop_colors": ["@type": "upgradedGiftBackdropColors", "center_color": 0x7A7FE0, "edge_color": 0x3F3F9E, "symbol_color": 0x23236B, "text_color": 0xD6D8FF] as [String: Any],
                ] as [String: Any]] as [String: Any]
            }
            app.account.store.apply(TDObject("updateUser", ["user": user]))
        }
        profile.update()
    }
}

private(set) var ownProfile: OwnProfile?

/// After the wallet, Stars, the stories and the administration, whose pages the profile leads to.
@MainActor func installOwnProfile(_ app: AppContext, profile: ProfileLibrary, column: ProfileColumnView) {
    ownProfile = OwnProfile(app, profile: profile, column: column, stars: starsLibrary)
    // The Settings tab in a window with room for two columns opens General at once (MainViewController), and going back from
    // a section returns to what was there before: the chat and the tab.
    let select = tabBar.onSelect
    shownTab = tabBar.selectedKey
    tabBar.onSelect = { key in
        let before = shownTab
        shownTab = key
        select?(key)
        guard key == "settings", before != "settings" else { return }
        tabBeforeSettings = before
        // Over one's own profile too, which had stayed (updateTabNavigation pushes the page in any case).
        if shell.state != .single, shell.detail == nil || shell.detail === column { openSettings("general") }
    }
    let split = shell.onSplit
    shell.onSplit = {
        split?()
        if tabBar.selectedKey == "settings", shell.state != .single, shell.detail == nil, !leavesSettings { DispatchQueue.main.async { if shell.detail == nil, tabBar.selectedKey == "settings" { openSettings("general") } } }
    }
}
@MainActor private var shownTab = tabBar.selectedKey
@MainActor private var tabBeforeSettings = "chats"
@MainActor private var leavesSettings = false

/// The last page of Settings was left by Back: with two columns the list shows the tab it had before.
func returnFromSettings() {
    MainActor.assumeIsolated {
        guard shell.state != .single, tabBar.selectedKey == "settings" else { return }
        leavesSettings = true
        tabBar.select(tabBeforeSettings == "settings" ? "chats" : tabBeforeSettings)
        leavesSettings = false
    }
}
