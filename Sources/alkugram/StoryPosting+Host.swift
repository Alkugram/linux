import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// New stories: the composer, who can see it, posting, and the ones on their way in the strip. Nothing is posted from a
/// shot of a real account. Command line, demo mode only (views `modal` for --pointer):
///   --story-new <photo or video> [--story-caption <text>]   the composer (a caption with "fail": the upload fails)
///     --story-cover   the window for a video's cover
///   --story-new <path> --story-privacy   goes on to "who can see it"; --story-post: and posts it
///   --story-camera   the camera window (the demo's invented camera), whose photo goes to the composer
///   --story-collage <photo>[,…]   a collage with these photos in its tiles
///   --story-list posted|archive[:<chat id>]   My Stories or the archive, or a channel's (on a real account a shot of it
///   only reads); --story-album <album id>   with that album chosen
///   --story-viewers <chat id>   who saw the newest story of yours (1000) or of your channel (4001)
///   --story 1000 --story-do manage|privacy|viewers|delete   what the viewer offers for your story
final class StoryPosting {
    let app: AppContext
    let poster: StoryPoster
    private let editors: PhotoEditors
    private let strip: StoryStrip
    private(set) var composer: StoryComposer?
    private var picker: StoryElementPicker?
    private(set) var privacy: StoryPrivacyPage?
    private var strings: Strings { app.strings }
    private var demoServer: DemoStoryServer?

    init(_ app: AppContext, editors: PhotoEditors, strip: StoryStrip) {
        self.app = app
        self.editors = editors
        self.strip = strip
        poster = StoryPoster(account: app.account)
        let source = StoryElementSource(account: app.account, customEmoji: customEmoji, strings: app.strings)
        stories.onCustomEmoji = { customEmoji.pictureLayer($0) }
        stories.customStill = { source.still($0, then: $1) }
        poster.mayPost = app.demo != nil || shot == nil
        if let server = app.demo?.server { demoServer = DemoStoryServer(account: app.account, server: server) }
        appTheme.generated["storyCreation"] = { PhotoEditorImages.image($0) }
        let raw = app.account.onRawUpdate
        app.account.onRawUpdate = { [weak self] update in
            raw?(update)
            self?.poster.apply(update)
            // After the store has taken it.
            guard update.type.hasPrefix("updateStory") else { return }
            DispatchQueue.main.async { self?.watch(update); LoomTransaction.flush() }
        }
        strip.uploads = { [weak self] in self.map { $0.poster.uploads(of: $0.app.account.store.myId ?? 0) } ?? [] }
        poster.onChange = { strip.update(); LoomTransaction.flush() }
        poster.onFailed = { [weak self] upload in self?.failed(upload) }
        strip.onCompose = { [weak self] in self?.start() }
        let menu = strip.onMenu
        strip.onMenu = { [weak self] chat in
            guard let self, chat == self.app.account.store.myId else { menu?(chat); return }
            self.ownMenu()
        }
        if let what = app.option("--story-list") {
            let parts = what.split(separator: ":").map(String.init), album = app.option("--story-album").flatMap { Int($0) }
            app.after(1.2) { [weak self] in
                self?.onList(parts[0] == "archive", of: parts.count > 1 ? Int64(parts[1]) : nil, album: album)
            }
        }
        if let id = app.option("--story-viewers").flatMap({ Int64($0) }) {
            app.after(2) { [weak self] in
                guard let self, self.app.demo != nil, let story = self.app.account.stories.active[id]?.stories.last,
                      let item = self.app.account.stories.story(id, story.id).flatMap(StoryItem.init) else { return }
                self.manage("viewers", item)
            }
        }
        composeHost?.onStory = { [weak self] in self?.start() }
        if let paths = app.option("--story-collage"), app.demo != nil { app.after(1) { [weak self] in self?.openCollage(paths.split(separator: ",").map(String.init)) } }
        if app.flag("--story-camera"), app.demo != nil { app.after(1) { [weak self] in self?.takePhoto() } }
        if let path = app.option("--story-new") {
            let caption = app.option("--story-caption"), post = app.flag("--story-post"), who = app.flag("--story-privacy") || post
            guard app.demo != nil else { print("alkugram: --story-new works in demo mode only"); return }
            app.after(1) { [weak self] in
                self?.compose(path)
                if let caption { self?.composer?.caption.set(FormattedText(caption).readingMarkdown) }
                if app.flag("--story-cover") { self?.app.after(1.2) { self?.composer?.press("cover") } }
                guard who else { return }
                self?.app.after(1.5) { self?.composer?.press("next") }
                if post { self?.app.after(3) { self?.privacy?.modal?.press() } }
            }
        }
    }

    /// Stories to be finished later; the demo's go with it.
    private(set) lazy var drafts = StoryDrafts(directory: app.demo == nil ? app.account.config.directory.appendingPathComponent("alkugram/story-drafts")
        : FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-demo-story-drafts"))

    private func draftItems(_ list: [StoryDrafts.Draft]) -> [MenuItem] {
        let date = DateFormatter()
        date.locale = TimeFormat.locale
        date.dateStyle = .medium
        date.timeStyle = .short
        return list.map { MenuItem("draft:" + $0.id.uuidString, "", strings("Story.CreationView.Drafts") + " · " + date.string(from: $0.created), icon: "menu_file") }
    }

    private func openDraft(_ picked: String, _ list: [StoryDrafts.Draft]) {
        if let draft = list.first(where: { "draft:" + $0.id.uuidString == picked }) { compose(draft) }
    }

    /// The + of the strip: a file, or a story that waits to be finished.
    func start() {
        let saved = drafts.list()
        let own = [MenuItem("files", "StoryCreationController.ChooseFiles", "Choose Files…", icon: "menu_add"), MenuItem("collage", "Story.CreationView.Collage", "Collage", icon: "menu_shared_media"),
                   MenuItem("camera", "StoryCreationCamera.TakePhoto", "Take Photo", icon: "menu_camera")]
        app.showMenu(own + (saved.isEmpty ? [] : [.separator]) + draftItems(saved), at: menuPoint) { [weak self] in
            if $0 == "files" { self?.choose() } else if $0 == "collage" { self?.openCollage() } else if $0 == "camera" { self?.takePhoto() } else { self?.openDraft($0, saved) }
        }
    }

    /// Asks for a picture or a video, then opens the composer.
    private func choose() {
        FileChooser.open(title: strings("StoryChatListView.NewStory", fallback: "New Story"), media: true) { [weak self] paths in
            if let path = paths.first { self?.compose(path) }
            LoomTransaction.flush()
        }
    }

    /// The attach menu's camera window; its photo goes to the composer.
    private func takePhoto() { attach.takePhoto? { [weak self] in self?.compose($0); LoomTransaction.flush() } }

    private(set) var collage: StoryCollage?
    /// The picture the last one made; the composer needs it until another begins.
    private var collagePicture: String?

    func openCollage(_ photos: [String] = []) {
        let page = StoryCollage(editors: editors, strings: strings)
        page.onChoose = { [weak self] done in
            guard let self else { return }
            FileChooser.open(title: self.strings("Story.CreationView.Collage"), media: true) { if !$0.isEmpty { done($0) }; LoomTransaction.flush() }
        }
        page.onMenu = { [weak self, weak page] index, point in
            guard let self else { return }
            self.app.showMenu([MenuItem("replace", "RichTextEditor.Replace", "Replace", icon: "menu_replace"), MenuItem("delete", "Modal.Remove", "Remove", destructive: true, icon: "menu_delete")],
                              at: self.app.shell.convert(point, from: nil)) {
                if $0 == "replace" { page?.choose(at: index) } else { page?.remove(at: index) }
                LoomTransaction.flush()
            }
        }
        collage = page
        page.open { [weak self] path in
            guard let self else { return }
            if let old = self.collagePicture { try? FileManager.default.removeItem(atPath: old) }
            self.collagePicture = path
            self.compose(path)
        }
        if !photos.isEmpty { page.put(photos) }
    }

    func compose(_ draft: StoryDrafts.Draft) { compose(drafts.path(draft), draft) }

    func compose(_ path: String, _ draft: StoryDrafts.Draft? = nil) {
        let modals = app.modals, strings = strings
        // The composer is dark in every theme.
        let caption = StoryCaption(app, theme: editors.darkTheme?())
        let composer = StoryComposer(path: path, editors: editors, strings: strings, captionView: caption?.view, drafts: drafts, draft: draft)
        caption?.attach(composer.caption)
        composer.onEmoji = { [weak composer] in if let view = composer?.modal?.view { caption?.openEmoji(over: view, "emojiButton") } }
        self.composer = composer
        composer.onFailed = { modals.info(text: strings("UnknownError")) }
        composer.onLeave = { done in
            modals.openAlert(text: strings("StoryCreationController.SaveDraftConfirmation"), buttons: [
                .init("save", strings("StoryCreationController.SaveDraft"), .accent), .init("discard", strings("Alert.Discard"), .red), .init("cancel", strings("Alert.Cancel")),
            ]) { button, _ in done(button == "save" ? .save : button == "discard" ? .discard : nil); LoomTransaction.flush() }
        }
        composer.onSave = { [weak self] path in self?.save(path) }
        composer.onNext = { [weak self, weak composer] draft in self?.choose(draft) { if $0 { composer?.posted(draft); composer?.modal?.finish(nil) } } }
        picker = StoryElementPicker(app, composer)
        composer.open()
        caption?.modal = composer.modal
    }

    /// A bot's preview: the editor without what only a story has.
    func pickPreview(_ done: @escaping (StoryDraft) -> Void) {
        FileChooser.open(title: strings("AlkuGram.Bot.AddPreview"), media: true) { [weak self] paths in
            if let path = paths.first { self?.composePreview(path, done) }
            LoomTransaction.flush()
        }
    }
    func composePreview(_ path: String, _ done: @escaping (StoryDraft) -> Void) {
        let modals = app.modals, strings = strings
        let composer = StoryComposer(path: path, editors: editors, strings: strings, captionView: nil)
        composer.isPicture = true
        composer.onFailed = { modals.info(text: strings("UnknownError")) }
        composer.onSave = { [weak self] path in self?.save(path) }
        composer.onNext = { [weak composer] draft in composer?.modal?.finish(nil); done(draft) }
        picker = StoryElementPicker(app, composer)
        self.composer = composer
        composer.open()
    }

    func save(_ path: String, name: String? = nil) {
        do {
            _ = try MediaViewer.saveToDownloads(path, name: name ?? "story-\(Int(Date().timeIntervalSince1970)).\((path as NSString).pathExtension)")
            storyNotice(app, strings("GalleryView.FastSave.Image1", fallback: "Saved to Downloads").replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]()", with: ""))
        } catch { storyNotice(app, strings("UnknownError")) }
    }

    /// The page of who can see it.
    func page() -> StoryPrivacyPage {
        let page = StoryPrivacyPage(account: app.account, avatars: app.avatars, strings: strings, modals: app.modals, pickers: app.pickers, poster: poster)
        page.pickSender = { [weak self] chats, _, done in
            guard let self else { return }
            let store = self.app.account.store
            let items = chats.map { id in
                MenuItem(String(id), "", id == store.myId ? store.users[id].map { "\($0.firstName) \($0.lastName)".trimmingCharacters(in: .whitespaces) } ?? "" : store.chats[id]?.title ?? "")
            }
            self.app.showMenu(items, at: self.app.modalMenuPoint) { if let id = Int64($0) { done(id); LoomTransaction.flush() } }
        }
        page.onPremium = { openPremiumPage() }
        var caption: StoryCaption?
        page.makeCaption = { [app] in
            caption = StoryCaption(app)
            return caption.map { $0.attach(ComposerField()); return ($0.view, $0.field) }
        }
        page.onEmoji = { _, view in caption?.modal = view === page.modal?.view ? page.modal : nil; caption?.openEmoji(over: view, "emoji") }
        page.onBoost = { [weak self] _ in self?.app.modals.info(text: self?.strings("AlkuGram.Story.NeedsBoosts") ?? "") }
        privacy = page
        return page
    }

    private func choose(_ draft: StoryDraft, done: @escaping (Bool) -> Void) {
        guard privacy?.modal == nil else { return }
        page().open(draft, done: done)
    }

    // MARK: Your own item of the strip

    private var menuPoint: CGPoint { CGPoint(x: app.shell.listX + 60, y: 110) }

    private func ownMenu() {
        let uploads = strip.uploads(), saved = drafts.list()
        var items: [MenuItem] = []
        if uploads.contains(where: { $0.isFailed && $0.draft != nil }) { items.append(MenuItem("retry", "Alert.SendError.Resend", "Resend", icon: "menu_replace")) }
        if !uploads.isEmpty { items.append(MenuItem("drop", "AlkuGram.Story.Cancel", "Cancel Posting", destructive: true, icon: "menu_delete")) }
        if !items.isEmpty { items.append(MenuItem("-", "", "", kind: .separator)) }
        items += [
            MenuItem("new", "StoryChatListView.NewStory", "New Story", icon: "menu_add"),
            MenuItem("collage", "Story.CreationView.Collage", "Collage", icon: "menu_shared_media"),
            MenuItem("camera", "StoryCreationCamera.TakePhoto", "Take Photo", icon: "menu_camera"),
        ] + draftItems(saved) + [
            MenuItem("posted", "StoryList.Context.SavedStories", "Posted Stories", icon: "menu_stories"),
            MenuItem("archive", "StoryList.Context.ArchivedStories", "Archived Stories", icon: "menu_archive"),
        ]
        app.showMenu(items, at: menuPoint) { [weak self] picked in
            guard let self else { return }
            switch picked {
            case "retry": Task { @MainActor in for upload in uploads { self.poster.retry(upload) } }
            case "drop": Task { @MainActor in for upload in uploads { self.poster.remove(upload) } }
            case "new": self.choose()
            case "collage": self.openCollage()
            case "camera": self.takePhoto()
            case "posted": self.onList(false)
            case "archive": self.onList(true)
            case let picked where picked.hasPrefix("draft:"): self.openDraft(picked, saved)
            default: break
            }
        }
    }

    // MARK: Stories already posted

    private(set) lazy var tiles: StoryTiles = {
        let tiles = StoryTiles(account: app.account)
        appTheme.generated["storyTile"] = { tiles.image($0) }
        return tiles
    }()
    private(set) var list: StoryListPage?
    private(set) var viewers: StoryViewersPage?

    /// My Stories, or the archive.
    /// `chat`: nil for your own.
    func onList(_ archive: Bool, of chat: Int64? = nil, album: Int? = nil) {
        let page = StoryListPage(account: app.account, strings: strings, modals: app.modals, poster: poster, tiles: tiles, chat: chat, archive: archive)
        page.onShareLink = { [weak self] in self?.app.actions.shareLink($0) }
        page.onOpen = { [weak self] ids, story in
            guard let self, self.app.demo != nil || shot == nil else { return }
            page.modal?.finish(nil)
            stories.open(page.chatId, posted: ids, at: story)
        }
        list = page
        page.open()
        if let album { page.choose(album: album) }
    }

    /// A modal over the viewer: the story waits until it closes.
    private func hold(_ body: (@escaping () -> Void) -> Void) {
        stories.pause("modal", true)
        body { stories.pause("modal", false); LoomTransaction.flush() }
    }

    /// The viewer's buttons and menu for a story you manage.
    func manage(_ what: String, _ item: StoryItem) {
        switch what {
        case "viewers":
            guard item.canSeeViewers else { app.modals.toast(strings("Story.Alert.ViewsExpired")); return }
            let page = StoryViewersPage(account: app.account, avatars: app.avatars, strings: strings, modals: app.modals, poster: poster, tiles: tiles, story: item)
            page.customEmoji = { customEmoji.pictureLayer(String($0)) }
            page.date = { stories.relativeDate($0) }
            page.onOpenPeer = { [weak self] peer in stories.close(); self?.app.openProfile(peer) }
            page.onOpenStory = { chat, story in
                guard demo || shot == nil else { return }
                stories.close()
                if let story { stories.open(chat, posted: [story], at: story) } else { openStories(chat) }
            }
            page.onPremium = { openPremiumPage() }
            viewers = page
            hold { page.open(closed: $0) }
        case "privacy":
            guard let audience = item.audience, item.canSetPrivacy else { return }
            hold { done in self.page().open(story: item.id, audience: audience) { _ in done() } }
        case "delete":
            hold { done in
                Task { @MainActor in
                    if await self.app.modals.confirm(text: self.strings("Story.Confirm.Delete"), ok: self.strings("Modal.Delete"), destructive: true) {
                        await self.change(TDObject("deleteStory", ["story_poster_chat_id": item.chatId, "story_id": item.id]), "")
                    }
                    done()
                }
            }
        case "caption":
            hold { done in
                guard let caption = StoryCaption(self.app) else { done(); return }
                caption.edit(item.formattedCaption, title: self.strings("AlkuGram.Story.EditCaption"), limit: self.poster.captionLimit) { text in
                    if text != item.formattedCaption { await self.change(item.edited(caption: self.poster.allowed(text)), "") }
                } closed: { done() }
            }
        case "cover":
            guard let path = stories.path(item) else { return }
            hold { done in
                guard let window = StoryCover(posted: path, editors: self.editors, strings: self.strings) else { done(); return }
                window.open { time in
                    done()
                    guard let time else { return }
                    Task { @MainActor in await self.change(TDObject("editStoryCover", ["story_poster_chat_id": item.chatId, "story_id": item.id, "cover_frame_timestamp": time]), "") }
                }
            }
        case "page":
            let mine = item.chatId == app.account.store.myId, on = !item.onPage
            Task { @MainActor in
                await change(TDObject("toggleStoryIsPostedToChatPage", ["story_poster_chat_id": item.chatId, "story_id": item.id, "is_posted_to_chat_page": on]),
                             "Story.Tooltip." + (on ? "SavedToProfile" : "RemovedFromProfile") + (mine ? "" : ".Channel"))
            }
        case "save": if let path = stories.path(item) { save(path, name: "Story \(item.id).\((path as NSString).pathExtension.isEmpty ? "jpg" : (path as NSString).pathExtension)") }
        case "link":
            if let name = username(item.chatId) {
                app.actions.copy("https://t.me/\(name)/s/\(item.id)")
                storyNotice(app, strings("Story.Tooltip.LinkCopied"))
            }
        default: break
        }
    }

    @MainActor private func change(_ request: TDObject, _ said: String) async {
        let ok = await poster.change(request)
        if !ok { storyNotice(app, strings("UnknownError")) } else if !said.isEmpty { storyNotice(app, strings(said)) }
        LoomTransaction.flush()
    }

    private func username(_ chat: Int64) -> String? {
        let store = app.account.store, type = store.chats[chat]?.raw.object("type")
        let peer = chat == store.myId ? store.users[chat]?.raw : type?.int("supergroup_id").flatMap { store.supergroups[$0] }
        return (peer?.object("usernames")?.fields["active_usernames"] as? [String])?.first
    }

    /// The menu's items for what you may do with a story of yours (StoryViewerLoomLibrary's contextMenu); StoryViewer+Host adds the rest.
    func items(_ item: StoryItem) -> [MenuItem] {
        let mine = item.chatId == app.account.store.myId, place = mine ? "Story.MyInput." : "Story.ChannelInput."
        var items: [MenuItem] = []
        if item.canPost {
            items.append(item.onPage ? MenuItem("page", place + "RemoveFromProfile", "Remove From Profile", icon: "menu_clear_history") : MenuItem("page", place + "SaveToProfile", "Post to Profile", icon: "menu_save_to_profile"))
        }
        if item.canEdit { items.append(MenuItem("caption", "AlkuGram.Story.EditCaption", "Edit Caption", icon: "menu_edit")) }
        if item.canEdit, stories.path(item) != nil, case .video = item.media { items.append(MenuItem("cover", "Story.CreationCoverController.StoryCover", "Story Cover", icon: "menu_change_colors")) }
        if item.canSetPrivacy { items.append(MenuItem("privacy", "AlkuGram.Story.EditPrivacy", "Who Can See It", icon: "menu_eye")) }
        if stories.path(item).map({ !$0.hasPrefix("demo:") }) == true, mine { items.append(MenuItem("save", "Story.MyInput.SaveMedia", "Save Media...", icon: "menu_save_as")) }
        if item.privacy == .everyone, username(item.chatId) != nil { items.append(MenuItem("link", "Story.MyInput.CopyLink", "Copy Link", icon: "menu_copy_link")) }
        if item.canDelete, !mine { items.append(MenuItem("delete", "Modal.Delete", "Delete", destructive: true, icon: "menu_delete")) }
        return items
    }

    private func watch(_ update: TDObject) {
        list?.apply(update)
        switch update.type {
        case "updateStory": if let story = update.object("story") { stories.storyChanged(story.int("poster_chat_id") ?? 0, Int(story.int("id") ?? 0)) }
        case "updateStoryDeleted": stories.storyDeleted(update.int("story_poster_chat_id") ?? 0, Int(update.int("story_id") ?? 0))
        default: break
        }
    }

    private func failed(_ upload: StoryPoster.Upload) {
        guard case let .failed(reason) = upload.state else { return }
        if let permission = StoryPermission(rawValue: reason), permission != .error { page().explain(permission); return }
        app.modals.toast(strings("AlkuGram.Story.Failed"))
        if !reason.isEmpty { print("alkugram: a story was not posted: \(reason)") }
    }
}
private(set) var storyPosting: StoryPosting?

func installStoryPosting(_ app: AppContext, editors: PhotoEditors, strip: StoryStrip) { storyPosting = StoryPosting(app, editors: editors, strip: strip) }
