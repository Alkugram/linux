import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// The administration of groups and channels, as Telegram for macOS has it: a stack of pages over the profile column
/// (`onPush`), each one the Mac's own document with the library it asks for, and the Mac's modals.
///
/// `Admin` is what the pages share: the account, the window's modals and pickers, the chats' full info. A page
/// (`AdminPage`) belongs to one chat, says what it shows from what TDLib told, and asks before anything that cannot be
/// taken back.
public final class Admin {
    public let account: Account
    public let avatars: Avatars
    public let strings: Strings
    public let modals: ModalHost
    public let pickers: PeerPicker

    /// Opens a page over the ones there.
    public var onPush: ((AdminPage) -> Void)?
    /// Closes the page and those over it.
    public var onPop: ((AdminPage) -> Void)?
    /// A basic group became a supergroup with another chat id: pages of the old one follow.
    public var onChatReplaced: ((_ old: Int64, _ new: Int64) -> Void)?
    /// The chat is gone (deleted).
    public var onChatDeleted: ((Int64) -> Void)?
    /// Something of the chat changed that its profile shows.
    public var onChanged: ((Int64) -> Void)?
    public var onCopy: ((String) -> Void)?
    public var onShare: ((String) -> Void)?
    public var onProfile: ((Int64) -> Void)?
    public var onOpenLink: ((String) -> Void)?
    /// Shows a link's QR code.
    public var onQR: ((_ link: String, _ chat: Int64) -> Void)?
    /// A Settings page by its id ("privacy").
    public var onSettings: ((String) -> Void)?
    /// A menu of items at the pointer.
    public var onMenu: ((_ items: [MenuItem], _ pick: @escaping (String) -> Void) -> Void)?
    /// Recent Actions, in the chat's own pane.
    public var onLog: ((Int64) -> Void)?
    /// The community a chat is in, and what its rows on the Edit page do (community, communityAdd, communityRemove).
    public var community: ((_ chat: Int64) -> (id: Int64, name: String)?)?
    public var onCommunity: ((_ chat: Int64, _ row: String) -> Void)?
    public var onOpenChat: ((Int64) -> Void)?
    public var onMessage: ((_ chat: Int64, _ message: Int64) -> Void)?
    /// A new group's id.
    public var onCreateGroup: ((_ title: String, _ done: @escaping (Int64) -> Void) -> Void)?
    /// The reactions' picker by an element of a view.
    public var onPickReaction: ((_ emojis: [String], _ chosen: Set<String>, _ view: LoomView, _ element: String, _ pick: @escaping (String) -> Void) -> Void)?
    /// The media name of a sticker set's sticker.
    public var onSticker: ((TDObject) -> String)?
    /// A new photo: made in the avatar constructor for this chat, or (nil) of a file the user picks.
    public var onPickPhoto: ((_ constructor: Int64?, @escaping (PhotoFile?) -> Void) -> Void)?
    /// The window of a Stars transaction (`starTransaction`).
    public var onTransaction: ((TDObject) -> Void)?
    /// Opens the room where a chat's welcome messages are written.
    public var onWelcome: ((_ chat: Int64) -> Void)?
    /// The still scenes behind the documents' `Media` names (StarsLibrary's).
    public var onArt: ((String) -> LoomHostedLayer?)?
    /// The Settings pages' choosers of colours, emoji and wallpapers.
    public weak var settings: SettingsLibrary?
    /// Makes a bot's preview in the story editor; nothing comes when it is closed.
    public var onPickPreview: ((@escaping (StoryDraft) -> Void) -> Void)?
    /// The image name for a preview (StoryTiles).
    public var tile: ((TDObject) -> String)?

    /// The pages open now, the top one last.
    public private(set) var pages: [AdminPage] = []
    /// The modals open over them (kept: a view does not hold its page).
    var modalPages: [AdminPage] = []
    /// What `getSupergroupFullInfo` or `getBasicGroupFullInfo` said, by chat.
    public private(set) var full: [Int64: TDObject] = [:]

    public init(account: Account, avatars: Avatars, strings: Strings, modals: ModalHost, pickers: PeerPicker) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
        self.modals = modals
        self.pickers = pickers
    }

    public func push(_ page: AdminPage) {
        pages.append(page)
        onPush?(page)
        page.start()
    }
    /// The window closed the page.
    public func closed(_ page: AdminPage) {
        page.isClosed = true
        pages.removeAll { $0 === page }
        page.closed()
    }
    public func pop(_ page: AdminPage) { onPop?(page) }

    // MARK: Chats

    public func rights(_ chat: Int64) -> ChatRights? { account.chatRights(chat) }
    func title(_ chat: Int64) -> String { account.store.chats[chat]?.title ?? "" }

    /// Reads the chat's full info again; the open pages follow.
    @MainActor public func reload(_ chat: Int64) async {
        await account.loadGroup(chat)
        if let info = await account.fullInfo(chat) { full[chat] = info }
        update(chat)
    }
    /// `updateSupergroupFullInfo`, `updateBasicGroupFullInfo`: TDLib tells about chats it has been asked about.
    public func apply(_ update: TDObject) {
        for (type, id, info) in [("updateSupergroupFullInfo", "supergroup_id", "supergroup_full_info"), ("updateBasicGroupFullInfo", "basic_group_id", "basic_group_full_info")] where update.type == type {
            for chat in full.keys where account.store.chats[chat]?.raw.object("type")?.int(id) == update.int(id) {
                full[chat] = update.object(info)
                self.update(chat)
            }
        }
    }
    /// The store changed: the pages say again what they show.
    public func update(_ chat: Int64? = nil) { for page in pages + modalPages where chat == nil || page.chat == chat { page.update() } }

    /// Changes the server and tells the pages and the profile; false when TDLib refused, and why was shown.
    @MainActor @discardableResult
    func change(_ chat: Int64, _ body: @MainActor () async throws -> Void) async -> Bool {
        do {
            try await body()
            await reload(chat)
            onChanged?(chat)
            return true
        } catch {
            fail(error)
            update(chat)
            return false
        }
    }
    public func fail(_ error: Error) { modals.info(text: Self.text(error, strings)) }

    /// What to tell about a refusal.
    static func text(_ error: Error, _ strings: Strings) -> String {
        let message = (error as? TDError)?.message ?? ""
        if message.hasPrefix("FLOOD") || message.hasPrefix("Too Many Requests") { return strings("Login.FloodWait", fallback: "Limit exceeded. Please try again later.") }
        let keys = ["CHAT_ADMIN_REQUIRED": "Channel.Error.DontHavePermissions", "USER_PRIVACY_RESTRICTED": "Group.ErrorAddBlocked", "CHANNELS_TOO_MUCH": "Join.ChannelsTooMuch",
                    "USER_CHANNELS_TOO_MUCH": "Invite.ChannelsTooMuch", "USERS_TOO_MUCH": "Channel.ErrorAddTooMuch", "Not enough rights": "Channel.Error.DontHavePermissions"]
        if let key = keys.first(where: { message.hasPrefix($0.key) })?.value { return strings(key) }
        return strings("UnknownError", fallback: "An error occurred. Please try again.")
    }

    /// The chat as a supergroup; a basic group becomes one, and the pages follow to its new chat.
    @MainActor func supergroup(_ page: AdminPage) async throws -> Int64 {
        let old = page.chat, new = try await account.supergroupChat(old)
        guard new != old else { return old }
        if let info = await account.fullInfo(new) { full[new] = info }
        for page in pages where page.chat == old { page.chat = new }
        page.chat = new
        onChatReplaced?(old, new)
        return new
    }

    @MainActor func confirm(_ title: String = "", _ text: String, ok: String, destructive: Bool = true) async -> Bool {
        await modals.confirm(title: title, text: text, ok: ok, destructive: destructive)
    }

    // MARK: Peers

    func name(_ peer: Int64) -> String {
        if isChat(peer) { return title(peer) }
        guard let user = account.store.users[peer] else { return strings("Peer.DeletedUser", fallback: "Deleted Account") }
        return user.type == "userTypeDeleted" ? strings("Peer.DeletedUser", fallback: "Deleted Account") : user.name
    }
    func avatar(_ peer: Int64, _ size: Int = 36) -> String {
        if isChat(peer) { return account.store.chats[peer].map { avatars.name(for: $0, size: size) } ?? avatars.name(letters: "?", size: size) }
        return avatars.name(forUser: account.store.users[peer], id: peer, size: size)
    }
    func username(_ peer: Int64) -> String {
        guard isChat(peer) else { return account.store.users[peer]?.username ?? "" }
        guard let rights = rights(peer), rights.kind != .basicGroup else { return "" }
        return account.store.supergroups[rights.groupId]?.object("usernames")?.strings("active_usernames").first ?? ""
    }
    /// (The demo's groups have positive ids.)
    func isChat(_ peer: Int64) -> Bool { peer < 0 || account.store.users[peer] == nil && account.store.chats[peer] != nil }
    func isBot(_ peer: Int64) -> Bool { account.store.users[peer]?.type == "userTypeBot" }
    func presence(_ peer: Int64) -> (text: String, online: Bool) {
        if peer < 0 { return ("", false) }
        if isBot(peer) { return (strings("Presence.bot", fallback: "bot"), false) }
        let status = PeerStatus.presence(account.store.statuses[peer], strings: strings)
        return (status.0, status.1)
    }
    /// "1240 subscribers", "56 members".
    func size(_ chat: Int64) -> String {
        guard let rights = rights(chat) else { return "" }
        let count = account.store.memberCounts[(rights.kind == .basicGroup ? "b" : "s") + "\(rights.groupId)"] ?? 0
        return strings.plural(rights.isChannel ? "Peer.Status.Subscribers" : "Peer.Status.Member", count, separated: true)
    }
    static func peer(_ member: TDObject) -> Int64 { member.object("member_id").map { $0.int("user_id") ?? $0.int("chat_id") ?? 0 } ?? 0 }
    @MainActor func load(_ peers: [Int64]) async {
        await account.loadUsers(peers.filter { $0 > 0 })
        await account.loadChats(peers.filter { $0 < 0 })
    }

    /// "1.5K": a count as Telegram shortens it.
    static func short(_ count: Int) -> String { Numbers.short(count) }
    func date(_ seconds: Int64, _ template: String = "dMMMyyjmm") -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: strings.language)
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }
}

/// One page (or modal) of a chat's administration: a document and the libraries it calls.
open class AdminPage {
    public let admin: Admin
    public internal(set) var chat: Int64
    /// The document's name.
    public let document: String
    /// The libraries it imports, besides `ui` and `motion`.
    public let libraries: [String]
    /// Its first state.
    public var state: [String: Value] = [:]
    /// The bar's title, when it is not the document's.
    public var title: String?
    /// The bar's Done for a page whose document has none (the Mac's controller gives it one): sends `event("done")`.
    public var done: String?
    /// The page draws a chat's preview, covers or custom emoji as the Settings pages do.
    public var needsPreviews = false
    /// The page's view, once the host made it.
    public weak var view: LoomView?
    /// The page's view closed; what a request still answers is dropped.
    public internal(set) var isClosed = false

    private var sources: [String: (emit: [UUID: (Value) -> Void], read: () -> Value, last: Value?)] = [:]

    var account: Account { admin.account }
    var strings: Strings { admin.strings }
    var rights: ChatRights? { admin.rights(chat) }
    var full: TDObject? { admin.full[chat] }

    init(_ admin: Admin, _ chat: Int64, _ document: String, _ libraries: [String]) {
        self.admin = admin
        self.chat = chat
        self.document = document
        self.libraries = libraries
    }

    /// Taps a row, for shots.
    public func open(row: String) { _ = view?.handle("open", [.string(row)]); LoomTransaction.flush() }
    /// An event the document leaves to its controller.
    public func event(_ name: String, _ args: [Value]) {}
    /// Reads what the page shows; called once it is open.
    func start() {}
    func closed() {}
    /// Gives the document its libraries (before its view takes them).
    public func install(into libraries: LoomLibraries) {}

    /// Everything the page shows, again.
    public func update() {
        for (name, source) in sources {
            let value = source.read()
            guard value != source.last else { continue }
            sources[name]?.last = value
            for emit in source.emit.values { emit(value) }
        }
        LoomTransaction.flush()
    }

    // MARK: Library helpers

    static func text(_ args: [Value], _ i: Int) -> String { args.indices.contains(i) && !args[i].isNull ? args[i].text : "" }
    static func optional(_ args: [Value], _ i: Int) -> String? { args.indices.contains(i) && !args[i].isNull ? args[i].text : nil }
    static func flag(_ args: [Value], _ i: Int) -> Bool { args.indices.contains(i) && args[i] == .bool(true) }
    static func number(_ args: [Value], _ i: Int) -> Int? { args.indices.contains(i) ? args[i].asDouble.map { Int($0) } : nil }
    static func strings(_ args: [Value], _ i: Int) -> [String] { args.indices.contains(i) ? (args[i].asList ?? []).map(\.text) : [] }

    /// A source without arguments, read again by `update`.
    func source(_ libraries: LoomLibraries, _ name: String, _ read: @escaping () -> Value) {
        sources[name] = ([:], read, nil)
        libraries.implementSource(name) { [weak self] _, _, emit in
            let id = UUID(), value = read()
            self?.sources[name]?.emit[id] = emit
            self?.sources[name]?.last = value
            emit(value)
            return { self?.sources[name]?.emit[id] = nil }
        }
    }
    func action(_ libraries: LoomLibraries, _ name: String, _ body: @escaping ([Value]) -> Void) {
        libraries.implementAction(name) { args, call in body(args); call.reply() }
    }
    /// An action that answers with an event named by its first argument.
    func answering(_ libraries: LoomLibraries, _ name: String, _ body: @escaping @MainActor ([Value]) async -> [Value]?) {
        libraries.implementAction(name) { args, call in
            let event = Self.text(args, 0)
            Task { @MainActor in
                if let answer = await body(args), !event.isEmpty { call.send(event, answer) }
                LoomTransaction.flush()
            }
            call.reply()
        }
    }
    /// Runs on the main thread, and draws what it changed.
    func run(_ body: @escaping @MainActor () async -> Void) { Task { @MainActor in await body(); LoomTransaction.flush() } }

    /// `peers.get`.
    func installPeers(_ libraries: LoomLibraries) {
        libraries.implementSource("peers.get") { [weak self] args, _, emit in
            guard let self else { return {} }
            let ids = (args.first?.asList ?? []).compactMap { Int64($0.text) }
            Task { @MainActor in
                await self.admin.load(ids)
                emit(.list(ids.map { id in
                    let status = self.admin.presence(id)
                    return .record(["id": .string("\(id)"), "title": .string(self.admin.name(id)), "status": .string(status.text), "statusColor": .string(status.online ? "accent" : "secondary"),
                                    "avatar": .string(self.admin.avatar(id, 40)), "username": .string(self.admin.username(id)), "group": .bool(self.admin.isChat(id) && self.admin.rights(id)?.isChannel != true), "bot": .bool(self.admin.isBot(id)), "user": .bool(!self.admin.isChat(id))])
                }))
                LoomTransaction.flush()
            }
            return {}
        }
    }

    /// Opens a modal document of this chat; `done` gets `ui.done`'s value.
    @discardableResult
    func openModal(_ page: AdminPage, title: String? = nil, button: String? = nil, done: ((Value?) -> Void)? = nil) -> Modal? {
        // Before its document is drawn: the window's pictures are asked of the page.
        admin.modalPages.append(page)
        let modal = admin.modals.open(page.document, title: title, button: button, state: page.state, libraries: page.libraries, implement: { page.install(into: $0) }) { [admin] value in
            page.isClosed = true
            admin.modalPages.removeAll { $0 === page }
            page.closed()
            done?(value)
        }
        page.modal = modal
        page.view = modal?.view
        if let view = modal?.view {
            SettingsDetailView.watchScrollEnd(view)
            let own = view.hostedLayers
            view.hostedLayers = { [weak admin] in admin?.onArt?($0.style.image) ?? own?($0) }
        }
        if modal == nil { admin.modalPages.removeAll { $0 === page } }
        page.start()
        return modal
    }
    weak var modal: Modal?
}

extension Admin {
    /// The first page of the chat's administration: name, photo, description and the rest.
    public func edit(_ chat: Int64) { push(AdminEditPage(self, chat)) }
}

extension Strings {
    /// The string with its arguments put in ("%@", "%1$@", "%d").
    func filled(_ key: String, _ args: String...) -> String {
        var text = self(key)
        for (i, arg) in args.enumerated() {
            for mark in ["%\(i + 1)$@", "%\(i + 1)$d"] { text = text.replacingOccurrences(of: mark, with: arg) }
            for mark in ["%@", "%d"] { if let at = text.range(of: mark) { text.replaceSubrange(at, with: arg); break } }
        }
        return text
    }
}

extension Admin {
    /// Recent Actions.
    public func openLog(_ chat: Int64) { if rights(chat)?.isAdmin == true, rights(chat)?.kind != .basicGroup { onLog?(chat) } }
}

extension TDObject {
    func strings(_ key: String) -> [String] { fields[key] as? [String] ?? [] }
}
