import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// People, groups and channels: what the profile's rows and buttons do.
func installPeers(_ app: AppContext, profile: ProfileLibrary, column: ProfileColumnView, ui: SettingsUILibrary) {
    app.modals.connect(ui)
    ui.onMenu = { [weak app, weak column] items, pick in
        guard let app else { return }
        app.showMenu(items, at: column?.menuEvent.map { app.shell.convert($0.locationInWindow, from: nil) } ?? profileMenuPoint()) { if let index = Int($0) { pick(index) } }
    }
    if let server = app.demo?.server { demoProfiles = DemoProfiles(account: app.account, server: server) }
    peersWheel = LoomInputEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
        !app.modals.isOpen && (app.shell.infoWidth > 0 || app.shell.detail === column) && app.shell.hitTest(event.locationInWindow)?.isDescendant(of: column) == true && column.route(event) ? nil : event
    }
    peersHost = PeersHost(app, profile)
    installPointer(app) { !profile.isLoading }
    app.onTheme { palette in tintProfile(palette); profile.update() }
}

/// For demo shots: `--pointer-steps <steps>` drives the window with real pointer and key events, one after another, from
/// `--pointer-after` seconds on (3) and once the profile has loaded:
/// click:<x>:<y>, double:<x>:<y>, move:<x>:<y>, drag:<x>:<y>:<x>:<y>…, right:<x>:<y>, wheel:<x>:<y>:<dy>, type:<text> (into the focused field, _ is a space), key:<code>, wait (a second).
func installPointer(_ app: AppContext, ready: @escaping () -> Bool) {
    guard let steps = app.option("--pointer-steps") else { return }
    guard app.demo != nil else { print("alkugram: --pointer-steps works in demo mode only"); return }
    let window = app.window
    func send(_ type: LoomInputEvent.EventType, _ x: Double = 0, _ y: Double = 0, dy: Double = 0, key: Int = 0, text: String? = nil, clicks: Int = 1) {
        window.sendEvent(LoomInputEvent(type: type, locationInWindow: CGPoint(x: x, y: y), timestamp: ProcessInfo.processInfo.systemUptime, window: window, clickCount: clicks, keyCode: UInt16(key),
                                        characters: text, charactersIgnoringModifiers: text, scrollingDeltaY: CGFloat(dy)))
        LoomTransaction.flush()
    }
    var settled = false
    func run(_ steps: ArraySlice<String>) {
        guard ready() else { settled = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { run(steps) }; return }
        guard settled else { settled = true; DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { run(steps) }; return }
        guard let step = steps.first else { print("alkugram: pointer done"); return }
        let parts = step.split(separator: ":", omittingEmptySubsequences: false).map(String.init), n = parts.dropFirst().compactMap(Double.init)
        var pause = 0.35
        switch (parts[0], n.count) {
        case ("wait", _): pause = 1
        case ("click", 2): send(.leftMouseDown, n[0], n[1]); send(.leftMouseUp, n[0], n[1])
        case ("double", 2): for _ in 0..<2 { send(.leftMouseDown, n[0], n[1], clicks: 2); send(.leftMouseUp, n[0], n[1], clicks: 2) }
        case ("move", 2): send(.mouseMoved, n[0], n[1])
        case ("drag", 4...) where n.count % 2 == 0:
            // Through the given points, ten moves from one to the next.
            send(.leftMouseDown, n[0], n[1])
            for i in stride(from: 2, to: n.count, by: 2) { for k in 1...10 { let t = Double(k) / 10; send(.leftMouseDragged, n[i - 2] + (n[i] - n[i - 2]) * t, n[i - 1] + (n[i + 1] - n[i - 1]) * t) } }
            send(.leftMouseUp, n[n.count - 2], n[n.count - 1])
        case ("right", 2): send(.rightMouseDown, n[0], n[1])
        case ("wheel", 3): send(.scrollWheel, n[0], n[1], dy: n[2])
        case ("type", _): for c in parts.dropFirst().joined(separator: ":") { send(.keyDown, text: c == "_" ? " " : String(c)) }
        case ("key", 1): send(.keyDown, key: Int(n[0]), text: "")
        default: print("alkugram: --pointer-steps \(step)?")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + pause) { run(steps.dropFirst()) }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + (Double(app.option("--pointer-after") ?? "") ?? 3)) { run(ArraySlice(steps.split(separator: ",").map(String.init))) }
}
private var demoProfiles: DemoProfiles?
private var peersWheel: Any?
private(set) var peersHost: PeersHost?

/// The profile's rows, photo and shared media.
final class PeersHost {
    let app: AppContext
    let profile: ProfileLibrary
    var strings: Strings { app.strings }

    init(_ app: AppContext, _ profile: ProfileLibrary) {
        self.app = app
        self.profile = profile
        profile.onOpenMedia = { viewer.open($0) }
        profile.onPlay = { [weak profile] m in
            voice.toggle(chatId: m.chatId, messageId: m.id, found: m)
            profile?.update()
        }
        profile.playing = { voice.playing.map { ($0.chatId, $0.messageId, voice.isPlaying) } }
        let live = voice.onLive
        voice.onLive = { [weak profile] value in
            live?(value)
            if let profile, profile.isOpen { profile.update() }
        }
        profile.onMessage = { [weak self] in self?.message($0, $1) }
        profile.onPhoto = { [weak self] in self?.openPhotos($0) }
        // Contacts have an editor; groups and channels their administration (Admin+Host.swift), with the rights for it.
        profile.editKind = { [weak app] page in
            if let user = page.userId { return page.kind == .user && page.isContact || app?.account.ownsBot(user) == true }
            return page.current.flatMap { app?.account.chatRights($0.peer) }?.canEdit == true
        }
        app.actions.onDemoDelete = { [weak profile] _, ids in profile?.removeMessages(Set(ids)) }
        let updates = app.account.client.onUpdate
        app.account.client.onUpdate = { [weak profile] update in
            updates?(update)
            if update.type == "updateDeleteMessages", update.bool("is_permanent"), update.int("chat_id") == profile?.mediaChatId { profile?.removeMessages(Set(update.ids("message_ids"))) }
        }
        peerActions?.onChanged = { [weak profile] _ in profile?.reloadInfo() }
        peerActions?.onRemoved = { closeChat($0) }
    }

    /// One of the profile's own actions; false when it is not one.
    func perform(_ id: String, _ peer: Int64) -> Bool {
        switch id {
        case "edit" where peer < 0 || app.account.store.users[peer] == nil: // the demo's groups have positive ids
            adminHost?.edit(peer)
        case "edit" where app.account.ownsBot(peer): adminHost?.editBot(peer)
        case "addContact", "edit": contactsHost?.edit(peer)
        case "contactPhoto": contactPhoto(peer)
        case "deleteContact": contactsHost?.delete(peer)
        case "block": peerActions?.block(peer)
        case "unblock": peerActions?.unblock(peer)
        case "join": peerActions?.join(peer)
        case "report": report(peer)
        case "openChat":
            // Over the profile: Back returns to it.
            navigator.over { if peer > 0 { peerActions?.openPerson(peer) } else { openKnown(peer) } }
        case "qr": showQR()
        case "location": openLocation()
        case "noteMenu": noteMenu(peer)
        case "music": playMusic(peer)
        case "premium": openPremiumPage()
        default: return false
        }
        return true
    }

    private func openKnown(_ chat: Int64) {
        let over = navigator.opensOver
        Task { @MainActor in
            await app.account.loadChats([chat])
            if app.account.store.chats[chat] != nil { alkugram.openChat(chat, over: over) }
        }
    }

    private func report(_ peer: Int64) {
        Task { @MainActor in
            guard let chat = peer > 0 ? await app.account.privateChat(peer) : peer else { return }
            app.actions.reportMessages([], chatId: chat)
        }
    }

    // MARK: - Rows

    private func noteMenu(_ user: Int64) {
        guard let note = profile.fullInfo?.object("note")?.string("text") else { return }
        app.showMenu([
            MenuItem("copy", "PeerInfo.NotesCopy", "Copy Notes", icon: "menu_copy"),
            MenuItem("edit", "Navigation.Edit", "Edit", icon: "menu_edit"),
            MenuItem("delete", "Modal.Delete", "Delete", destructive: true, icon: "menu_delete"),
        ], at: profileColumn.menuEvent.map { shell.convert($0.locationInWindow, from: nil) } ?? profileMenuPoint()) { [weak self] picked in
            guard let self else { return }
            if picked == "copy" { copyTelling(note); return }
            Task { @MainActor in
                var text = ""
                if picked == "edit" {
                    guard let edited = await self.app.modals.input(title: self.strings("PeerInfo.NotesLabel", fallback: "notes").capitalized, placeholder: self.strings("AddContact.AddNotesPlaceholder", fallback: "Add notes only visible to you"),
                                                                   value: note, limit: 128, allowsEmpty: true) else { return }
                    text = edited
                }
                do { try await self.app.account.setNote(user, text); self.profile.reloadInfo() } catch { self.app.modals.toast(peerError(error, self.strings)) }
            }
        }
    }

    /// The business's place on a map, in the browser.
    private func openLocation() {
        guard let location = profile.fullInfo?.object("business_info")?.object("location") else { return }
        if let point = location.object("location"), let lat = point.double("latitude"), let lon = point.double("longitude"), lat != 0 || lon != 0 {
            openExternal("https://www.openstreetmap.org/?mlat=\(lat)&mlon=\(lon)#map=16/\(lat)/\(lon)")
        } else if let address = location.string("address") {
            copyTelling(address)
        }
    }

    private func showQR() {
        guard let peer = profile.current?.peer else { return }
        openQR(app, peer: peer, link: profile.shareLink())
    }

    /// The profile's songs: the first starts and the others follow, a second click pauses them.
    private func playMusic(_ user: Int64) {
        guard let audio = profile.fullInfo?.object("first_profile_audio") else { return }
        voice.toggleProfile(user, first: audio)
    }

    // MARK: - Shared media

    private func message(_ what: String, _ message: HistoryMessage) {
        // A chat that forbids saving content.
        if what == "forward", app.account.store.chats[message.chatId]?.raw.bool("has_protected_content") == true { return }
        if ["save", "finder", "preview"].contains(what), app.account.keepsContent(message.chatId) { return }
        switch what {
        case "forward": app.actions.forward([message.id], from: message.chatId)
        case "delete": app.actions.confirmDelete([message.id], chatId: message.chatId, found: [message])
        case "select":
            profile.onOpenMessage?(message.chatId, message.id)
            app.after(1) { self.app.actions.toggleSelection(message.id) }
        case "save": withFile(message) { path in
            do {
                let saved = try MediaViewer.saveToDownloads(path, name: Self.fileName(message, path))
                print("alkugram: profile: saved \(saved)")
                self.app.modals.toast(self.strings("GalleryView.FastSave.Image1", fallback: "Saved to Downloads").replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]()", with: ""))
            } catch { self.app.modals.toast(self.strings("UnknownError")) }
        }
        case "finder", "preview": withFile(message) { viewer.showInFolder($0) }
        default: break
        }
    }

    private func withFile(_ message: HistoryMessage, _ body: @escaping (String) -> Void) {
        if let path = profile.path(message) { body(path) } else { profile.fetch(message, done: body) }
    }

    private static func fileName(_ message: HistoryMessage, _ path: String) -> String {
        for key in ["document", "audio", "video", "animation"] {
            if let name = message.content?.object(key)?.string("file_name"), !name.isEmpty { return name }
        }
        return (path as NSString).lastPathComponent
    }

    // MARK: - Photos

    /// The profile's photos, newest first, in the media viewer: a person's from getUserProfilePhotos, page by page; a
    /// group's or channel's from the messages that changed them.
    func openPhotos(_ peer: Int64, own: Bool = false) {
        guard own || profile.current != nil else { return }
        let isUser = own || profile.userId != nil
        let known = own ? nil : profile.fullInfo
        Task { @MainActor in
            let info = own ? try? await app.account.client.request(TDObject("getUserFullInfo", ["user_id": peer])) : known
            var shown = 0
            var seen: Set<String> = []
            func show(_ photos: [TDObject]) {
                let messages = photos.filter { seen.insert($0.string("id") ?? "\($0.int("id") ?? 0)").inserted }.map { photo -> HistoryMessage in
                    shown += 1
                    return Self.photoMessage(photo, peer: peer, index: shown)
                }
                guard !messages.isEmpty else { return }
                if shown == messages.count { viewer.open(photos: messages, of: peer) } else { viewer.add(photos: messages, of: peer) }
            }
            if isUser {
                // The photo this account set for a contact comes first: only it sees it.
                if let own = info?.object("personal_photo") { show([own]) }
                var offset = 0
                while offset < 1000 {
                    guard let page = try? await app.account.client.request(TDObject("getUserProfilePhotos", ["user_id": peer, "offset": offset, "limit": 100])) else { break }
                    let photos = page.objects("photos")
                    show(photos)
                    offset += photos.count
                    if photos.isEmpty || offset >= Int(page.int("total_count") ?? 0) || !viewer.isOpen { break }
                }
                if shown == 0, let photo = info?.object("photo") ?? info?.object("public_photo") { show([photo]) }
            } else {
                if let photo = info?.object("photo") { show([photo]) }
                var from: Int64 = 0
                while shown < 1000 {
                    guard let page = try? await app.account.client.request(TDObject("searchChatMessages", [
                        "chat_id": peer, "query": "", "from_message_id": from, "offset": 0, "limit": 100, "filter": ["@type": "searchMessagesFilterChatPhoto"],
                    ])) else { break }
                    show(page.objects("messages").compactMap { $0.object("content")?.object("photo") })
                    from = page.int("next_from_message_id") ?? 0
                    if from == 0 || !viewer.isOpen { break }
                }
            }
            LoomTransaction.flush()
        }
    }

    /// A `chatPhoto` as a photo message the viewer can show; its id is below zero.
    static func photoMessage(_ photo: TDObject, peer: Int64, index: Int) -> HistoryMessage {
        HistoryMessage(TDObject("message", [
            "id": -index, "chat_id": peer, "date": photo.int("added_date") ?? 0, "sender_id": Account.sender(peer),
            "content": ["@type": "messagePhoto", "photo": ["@type": "photo", "sizes": photo.objects("sizes").map(\.fields)] as [String: Any],
                        "caption": ["@type": "formattedText", "text": "", "entities": [Any]()] as [String: Any]] as [String: Any],
        ]))
    }
}
