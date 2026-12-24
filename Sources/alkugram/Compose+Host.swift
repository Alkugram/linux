import AlkuCore
import AlkuLoom
import CGtk
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// New Group and New Channel (ComposeActions.swift): the pages show in the right column, over the open chat.
/// `--new group|channel` starts one; `--new-photo <file>` answers the photo dialog (demo mode only).
func installCompose(_ app: AppContext, bar: LoomView) {
    let host = ComposeHost(app, bar: bar)
    composeHost = host
    if let what = app.option("--new") { app.after(1.5) { host.start(what) } }
}
private(set) var composeHost: ComposeHost?

final class ComposeHost {
    private let app: AppContext
    private let detail: SettingsDetailView
    private let bar: LoomView
    private let library: ComposeLibrary
    private let ui = SettingsUILibrary()
    private var strings: Strings { app.strings }

    init(_ app: AppContext, bar: LoomView) {
        self.app = app
        self.bar = bar
        detail = SettingsDetailView(bar: bar)
        library = ComposeLibrary(account: app.account, avatars: app.avatars, strings: app.strings)
        app.modals.connect(ui)
        bar.runtime.set("back", .string(strings("Navigation.back", fallback: "Back")))
        bar.onEmit = { [weak self] name, _ in
            if name == "back" { self?.back() }
            if name == "done" { self?.detail.top?.handle("done") }
        }
        library.onPickPhoto = { [weak self] done in self?.pickPhoto(done) }
        library.onAddMembers = { [weak self] except, done in
            Task { @MainActor in done(await self?.pickMembers(except: except, ok: self?.strings("Modal.Add", fallback: "Add")) ?? []) }
        }
        library.onError = { [weak self] in self?.app.modals.info(text: $0) }
        library.onTooMany = { inactiveChats?.open(reason: "Create.ChannelsTooMuch") }
        library.onLink = { linkOpener?.open($0) }
        library.onIntroNext = { [weak self] in self?.push("channel.create", done: "Navigation.Next") }
        library.onGroup = { [weak self] chat, refused in self?.created(chat, refused: refused) }
        ui.onResult = { [weak self] value in
            guard let self, let chat = Int64(value.text) else { return }
            Task { @MainActor in await self.finishChannel(chat) }
        }
        app.onKey { [weak self] event in
            guard event.keyCode == 53, let self, self.isOpen, self.app.shell.overlay == nil else { return false }
            self.back()
            return true
        }
        app.onAccountChange { [weak self] type in if type == "updateUser" || type == "updateUserStatus" { self?.library.update() } }
        let photos = app.avatars.onChange
        app.avatars.onChange = { [weak self] in photos?(); self?.library.update() }
    }

    var isOpen: Bool { app.shell.detail === detail }

    /// New Story (StoryPosting).
    var onStory: (() -> Void)?

    func start(_ what: String) {
        switch what {
        case "story": onStory?()
        case "group":
            Task { @MainActor in
                guard let ids = await pickMembers(except: [], ok: strings("Compose.Next", fallback: "Next")) else { return }
                startGroup(with: ids)
            }
        case "channel":
            detail.clear()
            push("compose.channel_intro", done: "Channel.Create")
        case "secret": secretChatsHost?.pick()
        default:
            FileHandle.standardError.write(Data("alkugram: compose \(what) is not built yet\n".utf8))
        }
    }

    /// Create Group in the menu of a private chat (the Mac's createGroupDirectly): the group's page with them in it.
    func startGroup(with ids: [Int64]) {
        detail.clear()
        library.firstMembers = ids
        push("group.create", done: "Compose.Create", state: ["peerIds": .list(ids.map { .string("\($0)") })])
    }

    private func push(_ document: String, done: String, state: [String: Value] = [:]) {
        let libraries = Screens.declarations(ComposeLibrary.libraryNames)
        library.install(into: libraries)
        ui.install(into: libraries)
        do {
            let view = try app.makeView(document, libraries: libraries)
            for (key, value) in state { view.runtime.set(key, value) }
            detail.push(view, title: strings(view.runtime.document.title ?? ""))
            detail.setDone(strings(done))
            app.shell.detail = detail
        } catch { print("alkugram: \(document).loom: \(error)") }
        LoomTransaction.flush()
    }

    private func back() {
        if detail.stack.count > 1 { detail.pop() } else { close() }
    }

    func close() {
        guard isOpen else { return }
        app.shell.detail = nil
        detail.clear()
    }

    @MainActor
    private func pickMembers(except: [Int64], ok: String?) async -> [Int64]? {
        var request = PeerPickerRequest(title: strings("Compose.SelectUsers", fallback: "Select users"), ok: ok, source: .contacts, kinds: .users, limit: 200)
        request.excluded = Set(except)
        return await app.pickers.pick(request)
    }

    private func created(_ chat: Int64, refused: [Int64]) {
        print("alkugram: created \(chat), not added: \(refused.count)")
        close()
        app.openChat(chat)
        if !refused.isEmpty {
            app.modals.info(text: strings("Privacy.GroupsAndChannels.InviteToChannel.MultipleError", fallback: "Sorry, some users couldn't be added because of their privacy settings."))
        }
    }

    // MARK: - A new channel

    /// The channel exists: its type and link, then its first subscribers (the Mac's channel visibility page, then the
    /// contacts), then the channel.
    @MainActor
    private func finishChannel(_ chat: Int64) async {
        await askLink(chat)
        var refused: [Int64] = []
        if let ids = await pickMembers(except: [], ok: strings("Modal.Add", fallback: "Add")), !ids.isEmpty {
            do { refused = try await app.account.addMembers(ids, to: chat) } catch { app.modals.toast(peerError(error, strings)) }
        }
        created(chat, refused: refused)
    }

    @MainActor
    private func askLink(_ chat: Int64) async {
        let isChannel = app.account.store.chats[chat]?.raw.object("type")?.bool("is_channel") != false
        var form = ModalForm(title: strings("Telegram.ChannelVisibilityController", fallback: "Channel"), sections: [
            .init(header: strings(isChannel ? "Channel.TypeHeaderChannel" : "Channel.TypeHeaderGroup"),
                  footer: strings(isChannel ? "Channel.PublicAboutChannel" : "Channel.PublicAboutGroup") + "\n" + strings(isChannel ? "Channel.PrivateAboutChannel" : "Channel.PrivateAboutGroup"),
                  rows: [.choice("type", options: [("public", strings("Channel.Public")), ("private", strings("Channel.Private"))], selected: "private")]),
            .init(header: "t.me/", footer: strings(isChannel ? "Channel.UsernameAboutChannel" : "Channel.UsernameAboutGroup"),
                  rows: [.text("link", placeholder: strings("CreateGroup.Requires.Username.Placeholder", fallback: "link"), limit: 32)]),
        ], ok: strings("Navigation.Next", fallback: "Next"))
        form.check = { [app] values in
            guard values.choice("type") == "public" else { return nil }
            let name = values.text("link")
            let status = await app.account.checkUsername(name, chat: chat)
            guard status == "available" else { return .init("link", usernameError(status, app.strings)) }
            do { try await app.account.setUsername(chat, name) } catch { return .init("link", peerError(error, app.strings)) }
            return nil
        }
        _ = await app.modals.form(form)
    }

    // MARK: - The photo

    func pickPhoto(_ done: @escaping (String?) -> Void) { pickPhoto(video: false) { done($0?.path) } }

    /// `video`: a video may be cut to a video photo too.
    func pickPhoto(video: Bool, _ photo: @escaping (PhotoFile?) -> Void) {
        let done: (String?) -> Void = { photo($0.map { PhotoFile(path: $0) }) }
        let use: ([String]) -> Void = { paths in
            guard let path = paths.first else { done(nil); return }
            if let editors = self.app.settings.photoEditors {
                if video { editors.photo(path) { photo($0); LoomTransaction.flush() } } else { editors.square(path) { done($0); LoomTransaction.flush() } }
                return
            }
            let square = squarePhoto(path)
            if square == nil { self.app.modals.toast(self.strings("UnknownError", fallback: "An error occurred.")) }
            done(square)
        }
        if app.demo != nil, let path = app.option("--new-photo") { use([path]); return }
        FileChooser.open(title: strings("Peer.CreatePeer.Context.UpdatePhoto", fallback: "Update photo"), media: true, use)
    }
}

/// The middle square of a picture, at most 640 points, as a JPEG in the temporary directory; nil for no picture.
func squarePhoto(_ path: String) -> String? {
    guard let raw = gdk_pixbuf_new_from_file(path, nil) else { return nil }
    let image = gdk_pixbuf_apply_embedded_orientation(raw) ?? raw
    defer { g_object_unref(UnsafeMutableRawPointer(image)); if image != raw { g_object_unref(UnsafeMutableRawPointer(raw)) } }
    let width = gdk_pixbuf_get_width(image), height = gdk_pixbuf_get_height(image), side = min(width, height)
    guard side > 0, let middle = gdk_pixbuf_new_subpixbuf(image, (width - side) / 2, (height - side) / 2, side, side) else { return nil }
    defer { g_object_unref(UnsafeMutableRawPointer(middle)) }
    let size = min(side, 640)
    guard let scaled = gdk_pixbuf_scale_simple(middle, size, size, GDK_INTERP_BILINEAR) else { return nil }
    defer { g_object_unref(UnsafeMutableRawPointer(scaled)) }
    // JPEG has no transparency: white under it.
    guard let flat = gdk_pixbuf_composite_color_simple(scaled, size, size, GDK_INTERP_NEAREST, 255, 8, 0xFFFFFF, 0xFFFFFF) else { return nil }
    defer { g_object_unref(UnsafeMutableRawPointer(flat)) }
    let file = NSTemporaryDirectory() + "/alkugram-photo-\(UUID().uuidString).jpg"
    var ok: gboolean = 0
    var keys: [UnsafeMutablePointer<CChar>?] = [strdup("quality"), nil], values: [UnsafeMutablePointer<CChar>?] = [strdup("90"), nil]
    ok = gdk_pixbuf_savev(flat, file, "jpeg", &keys, &values, nil)
    free(keys[0]); free(values[0])
    return ok != 0 ? file : nil
}

func usernameError(_ status: String, _ strings: Strings) -> String {
    let keys = ["underscoreStart": "UnderscopeStart", "underscoreEnd": "UnderscopeEnd", "digitStart": "NumberStart", "tooShort": "MinimumLength", "taken": "AlreadyTaken"]
    if status == "purchaseAvailable" { return strings("Channel.Username.UsernamePurchaseAvailable", fallback: "This link is already taken.") }
    if status == "tooMany" { return strings("Channel.PublicNamesLimitError", fallback: "You have reserved too many public links.") }
    return strings("Error.Username." + (keys[status] ?? "Invalid"), fallback: "This link is invalid.")
}

/// What to tell about a refused change of a person, group or channel.
func peerError(_ error: Error, _ strings: Strings) -> String {
    let message = (error as? TDError)?.message ?? ""
    if message.hasPrefix("FLOOD") || message.hasPrefix("Too Many Requests") { return strings("JoinLink.FloodError", fallback: "Limit exceeded. Please try again later.") }
    switch message {
    case "CHANNELS_TOO_MUCH": return strings("Join.ChannelsTooMuch", fallback: "Sorry, you are a member of too many groups and channels.")
    case "USERS_TOO_MUCH": return strings("Group.UsersTooMuchError", fallback: "Sorry, this group is full.")
    default: return strings("UnknownError", fallback: "An error occurred.")
    }
}
