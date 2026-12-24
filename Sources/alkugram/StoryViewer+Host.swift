import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// What the story viewer offers besides watching: the menu of a chat's stories, sharing, reposting, files as a reply,
/// reporting, hiding, the stealth mode (StoryActions, StoryPosting). Demo options:
///   --story <chat> --story-do share|repost|attach|report|stealth|hide|menu
///   --story <chat> --story-attach <file>   the preview with a file for the author
final class StoryViewerFeatures {
    let app: AppContext
    let actions: StoryActions
    private let share: LoomView, report: LoomView
    private let preview: PreviewHost
    private var posting: StoryPosting? { storyPosting }
    private var strings: Strings { app.strings }

    init(_ app: AppContext, poster: StoryPoster, strip: StoryStrip, share: LoomView, report: LoomView, preview: PreviewHost) {
        self.app = app
        self.share = share
        self.report = report
        self.preview = preview
        actions = StoryActions(account: app.account, strings: app.strings, modals: app.modals, poster: poster, share: app.actions.share, report: app.actions.modal)
        actions.notice = { storyNotice(app, $0) }
        actions.onPremium = { [weak self] in self?.premium() }
        // The share and report pages lie under the viewer: raised while a story asks for them.
        watch(share, { app.actions.share.isOpen }, app.actions.share.onChange) { app.actions.share.onChange = $0 }
        watch(report, { app.actions.modal.isOpen }, app.actions.modal.onChange) { app.actions.modal.onChange = $0 }
        let key = app.window.onKey
        app.window.onKey = { event in
            guard stories.isOpen, !app.menu.isOpen, !app.modals.isOpen, app.actions.share.isOpen || app.actions.modal.isOpen else { return key?(event) ?? false }
            guard event.keyCode == 53 else { return false }
            if app.actions.modal.isOpen { app.actions.modal.close() } else { app.actions.share.close() }
            LoomTransaction.flush()
            return true
        }
        let own = strip.onMenu
        strip.onMenu = { [weak self] chat in
            if chat == app.account.store.myId { own?(chat) } else { self?.menu(chat, at: CGPoint(x: app.shell.listX + 60, y: 110)) }
        }
        stories.onMenu = { [weak self] item, point in self?.menu(item.chatId, item, at: point) }
        stories.onMusic = { [weak self] item, point in self?.music(item, at: point) }
        stories.onLoading = { [weak profile] in profile?.setRingLoading($0, $1) }
        // A profile's Posts tab: the whole page with its albums, and for who may, the archive.
        profile.onStoriesMenu = { [weak self] in
            guard let self, let chat = profile.mediaChatId else { return }
            var items = [MenuItem("posted", "StoryList.Context.SavedStories", "Posted Stories", icon: "menu_stories")]
            if StoryListPage.canManage(chat, app.account.store) { items.append(MenuItem("archived", "StoryList.Context.ArchivedStories", "Archived Stories", icon: "menu_archive")) }
            let corner = app.shell.convert(CGPoint(x: profileColumn.strip.bounds.width - 22, y: 36), from: profileColumn.strip)
            app.showMenu(items, at: corner) { self.perform($0, chat, nil) }
        }
        linkOpener?.openStory = { chat, story in
            guard app.demo != nil || shot == nil else { return }
            stories.open(chat, posted: [story], at: story)
        }
        linkOpener?.openStoryAlbum = { [weak self] chat, album in self?.posting?.onList(false, of: chat, album: album) }
        if app.demo != nil, let path = app.option("--story-attach") { app.after(2) { [weak self] in if let item = stories.current { self?.reply(item, with: [path], asMedia: true) } } }
    }

    /// Pauses the story while a page of the app's is open over it, and lifts the page above the viewer.
    private func watch(_ view: LoomView, _ isOpen: @escaping () -> Bool, _ before: ((Value) -> Void)?, _ set: (@escaping (Value) -> Void) -> Void) {
        var open = false
        set { [app] value in
            before?(value)
            guard isOpen() != open else { return }
            open.toggle()
            guard stories.isOpen else { return }
            stories.pause("page", open)
            guard open else { return }
            app.shell.overlays = app.shell.overlays.filter { $0 !== view } + [view]
            view.frame = app.shell.bounds
        }
    }

    func premium() {
        stories.close()
        openPremiumPage()
    }

    // MARK: The menu

    /// A chat's menu of the strip and the viewer (StoryViewerLoomLibrary's contextMenu and StoryChatListView's).
    func menu(_ chatId: Int64, _ item: StoryItem? = nil, at point: CGPoint) {
        let store = app.account.store, mine = chatId == store.myId, canHide = actions.canHide(chatId)
        let channel = store.chats[chatId]?.raw.object("type")?.bool("is_channel") == true
        // What you may do with the story itself comes first.
        var groups: [[MenuItem]] = []
        var own: [MenuItem] = item.map { posting?.items($0) ?? [] } ?? []
        let delete = own.last { $0.id == "delete" }
        own.removeAll { $0.id == "delete" }
        if let item {
            if item.canForward { own.append(MenuItem("share", "Story.MyInput.Share", "Share", icon: "menu_share")) }
            if !mine, item.canForward, let path = stories.path(item), !path.hasPrefix("demo:") { own.append(MenuItem("save", "Story.MyInput.SaveMedia", "Save Media...", icon: "menu_save_as")) }
            if !mine { own.append(MenuItem("stealth", "Story.Controls.Menu.StealtMode", "Hide My View", icon: "menu_eye_slash")) }
        }
        groups.append(own)
        var chat: [MenuItem] = []
        if !mine {
            chat = [channel ? MenuItem("chat", "StoryList.Context.OpenChannel", "Open Channel", icon: "menu_channel") : MenuItem("chat", "StoryList.Context.SendMessage", "Send Message", icon: "menu_read"),
                    MenuItem("profile", "StoryList.Context.ViewProfile", "View Profile", icon: "menu_show_info")]
            chat.append(MenuItem("posted", "StoryList.Context.SavedStories", "Posted Stories", icon: "menu_stories"))
            if StoryListPage.canManage(chatId, store) { chat.append(MenuItem("archived", "StoryList.Context.ArchivedStories", "Archived Stories", icon: "menu_archive")) }
            if canHide {
                chat.append(actions.isHidden(chatId) ? MenuItem("unhide", "Story.Controls.Menu.Unarchive", "Unhide Stories", icon: "menu_unarchive")
                    : MenuItem("hide", "Story.Controls.Menu.Archive", "Hide Stories", icon: "menu_archive"))
            }
        }
        groups.append(chat)
        if let delete { groups.append([delete]) } else if item != nil, !mine { groups.append([MenuItem("report", "Story.Controls.Menu.Report", "Report", icon: "menu_report")]) }
        let items = groups.filter { !$0.isEmpty }.enumerated().flatMap { $0.offset == 0 ? $0.element : [MenuItem("-", "", "", kind: .separator)] + $0.element }
        guard !items.isEmpty else { return }
        stories.pause("menu", true)
        app.showMenu(items, at: point) { [weak self] in self?.perform($0, chatId, item) }
    }

    func perform(_ what: String, _ chatId: Int64, _ item: StoryItem?) {
        switch what {
        case "chat": stories.close(); app.openChat(chatId)
        case "profile": stories.close(); app.openProfile(chatId)
        case "posted", "archived": stories.close(); posting?.onList(what == "archived", of: chatId)
        case "hide", "unhide": Task { @MainActor in await actions.setHidden(chatId, what == "hide"); LoomTransaction.flush() }
        default: if let item { act(what, item) }
        }
    }

    /// The viewer's buttons and its menu; what changes a story of yours goes on to StoryPosting.
    func act(_ what: String, _ item: StoryItem) {
        switch what {
        case "share": actions.share(item) { [weak self] in self?.repost(item) }
        case "repost": repost(item)
        case "attach": attach(item)
        case "report": actions.report(item)
        case "stealth":
            stories.pause("modal", true)
            actions.stealth { stories.pause("modal", false) }
        case "save" where item.chatId != app.account.store.myId && app.account.store.users[app.account.store.myId ?? 0]?.isPremium != true:
            storyNotice(app, strings("Story.Tooltip.SaveToGallery.Premium"))
        default: posting?.manage(what, item)
        }
    }

    // MARK: Reposting

    private func repost(_ item: StoryItem) {
        guard item.canForward else { storyNotice(app, strings("Story.Input.CantShare")); return }
        // It is sent anew, so it must be here.
        guard let posting, let path = stories.path(item), let story = app.account.stories.story(item.chatId, item.id) else { return }
        stories.pause("modal", true)
        posting.page().open(repost: item.repost(path: path), of: item, picture: posting.tiles.name(story)) { stories.pause("modal", false); LoomTransaction.flush() }
    }

    // MARK: Music

    private func music(_ item: StoryItem, at point: CGPoint) {
        guard let music = item.music else { return }
        stories.pause("menu", true)
        app.showMenu([MenuItem("saved", "StoryListView.AddToSavedMessages", "Add to Saved Messages", icon: "menu_read"), MenuItem("profile", "StoryListView.AddToProfile", "Add to Profile", icon: "menu_music")],
                     at: CGPoint(x: point.x, y: point.y - 74)) { [weak self] picked in
            guard let self, self.app.demo != nil || shot == nil, let me = self.app.account.store.myId else { return }
            let request = StoryActions.keep(music, toProfile: picked == "profile", me: me)
            self.app.account.client.send(request) { [weak self] answer in
                guard let self else { return }
                stories.showToast(answer.type == "error" ? self.strings("UnknownError") : self.strings(picked == "profile" ? "Audio.Playlist.Alert.AddedToProfile" : "AlkuGram.Story.MusicSaved"))
                LoomTransaction.flush()
            }
        }
    }

    // MARK: Files as a reply

    private func attach(_ item: StoryItem) {
        let frame = stories.layout.input
        stories.pause("menu", true)
        app.showMenu([MenuItem("media", "Story.Input.Attach", "Photo or Video", icon: "menu_shared_media"), MenuItem("file", "Story.Input.File", "File", icon: "menu_file")],
                     at: CGPoint(x: frame.minX + 4, y: frame.minY - 74)) { [weak self] picked in
            guard let self else { return }
            stories.pause("file", true)
            FileChooser.open(title: self.strings("Story.Input." + (picked == "file" ? "File" : "Attach")), media: picked == "media") { [weak self] paths in
                self?.reply(item, with: paths, asMedia: picked == "media")
                LoomTransaction.flush()
            }
        }
    }

    /// The preview window with the files; they go to the author's chat, in reply to the story.
    func reply(_ item: StoryItem, with paths: [String], asMedia: Bool) {
        guard !paths.isEmpty else { stories.pause("file", false); return }
        stories.pause("file", true)
        preview.open(paths, asMedia: asMedia, to: .init(chat: item.chatId, send: { [app, actions] batches, change in
            guard stories.mayReply else { return false }
            var options = SendOptions()
            options.reply = .story(item.id, poster: item.chatId)
            change?(&options)
            for batch in batches {
                if batch.count == 1 { app.account.send(content: batch[0], to: item.chatId, options: options) } else { app.account.sendAlbum(batch, to: item.chatId, options: options) }
                options = options.following
            }
            actions.notice(app.strings("Story.Tooltip.MediaSent"))
            return true
        }, closed: { stories.pause("file", false) }))
    }
}
private(set) var storyViewerFeatures: StoryViewerFeatures?

/// Says something over the story, or in the window when none is open.
func storyNotice(_ app: AppContext, _ text: String) { if stories.isOpen { stories.showToast(text) } else { app.modals.toast(text) } }

func installStoryViewer(_ app: AppContext, strip: StoryStrip, share: LoomView, report: LoomView, preview: PreviewHost) {
    guard let poster = storyPosting?.poster else { return }
    storyViewerFeatures = StoryViewerFeatures(app, poster: poster, strip: strip, share: share, report: report, preview: preview)
    stories.onManage = { storyViewerFeatures?.act($0, $1) }
}
