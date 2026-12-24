import AlkuCore
import Foundation
import LoomCore
import TDClient

/// What a peer picker offers and how many may be chosen. Peers are ids as chats have them: a user's id is the id of
/// the private chat with them (which may not exist yet: `PeerPicker.chat(for:)`), groups and channels are negative.
public struct PeerPickerRequest {
    public struct Kinds: OptionSet {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let users = Kinds(rawValue: 1), bots = Kinds(rawValue: 2), groups = Kinds(rawValue: 4), channels = Kinds(rawValue: 8)
        /// Saved Messages.
        public static let me = Kinds(rawValue: 16)
        public static let all: Kinds = [.users, .bots, .groups, .channels, .me]
    }

    public enum Source: Equatable {
        /// The chat lists; a search also asks the server.
        case chats
        /// The user's contacts.
        case contacts
        /// Contacts, then the chats that are not contacts.
        case contactsAndChats
        /// A group's or channel's members.
        case members(of: Int64)
        case peers([Int64])
    }

    /// A row above the peers that does something else ("Create Group"); it closes the picker when `closes`.
    public struct Action {
        public var title: String
        public var icon: String
        public var closes: Bool
        public var run: () -> Void
        public init(title: String, icon: String = "", closes: Bool = true, run: @escaping () -> Void) {
            self.title = title
            self.icon = icon
            self.closes = closes
            self.run = run
        }
    }

    /// A kind of chats, chosen like a peer (its id must be no chat's).
    public struct Category {
        public var id: Int64
        public var title: String
        public var avatar: String
        public init(id: Int64, title: String, avatar: String) { self.id = id; self.title = title; self.avatar = avatar }
    }

    /// The header; "Select Chat" when nil.
    public var title: String?
    /// The button; "OK" when nil.
    public var ok: String?
    public var source: Source
    public var kinds: Kinds
    /// Only chats the user can post in.
    public var canPost = false
    /// 1: a tap on a row chooses it and closes; 0: any number; else at most so many.
    public var limit: Int
    /// Shown when the limit stops a pick ("%@" or "%d" is the limit).
    public var limitText: String?
    public var selected: [Int64] = []
    /// Shown but not selectable (already members, …).
    public var disabled: Set<Int64> = []
    /// Not shown.
    public var excluded: Set<Int64> = []
    /// A last word on each peer.
    public var allows: ((Int64) -> Bool)?
    public var actions: [Action] = []
    /// Shown over the peers, under a header; the peers then have one too.
    public var categories: [Category] = []
    public var categoriesTitle = ""
    public var peersTitle = ""
    /// The line under a name in place of the presence.
    public var status: ((Int64) -> String)?
    /// Asked before the picker closes: false keeps it open ("Inviting…" is shown meanwhile). It may ask the server.
    public var confirm: (@MainActor ([Int64]) async -> Bool)?

    public init(title: String? = nil, ok: String? = nil, source: Source = .chats, kinds: Kinds = .all, limit: Int = 1) {
        self.title = title
        self.ok = ok
        self.source = source
        self.kinds = kinds
        self.limit = limit
    }
}

/// Choosing chats, users, contacts or members: the Mac's SelectPeersUI modal (app.peer_picker.loom) with this client's data.
///
///     let ids = await pickers.pick(.init(title: "Add Members", source: .contacts, kinds: .users, limit: 0))
public final class PeerPicker {
    let account: Account
    let avatars: Avatars
    let pane: ChatPaneLibrary
    let strings: Strings
    let modals: ModalHost
    public private(set) var session: Session?

    public init(account: Account, avatars: Avatars, pane: ChatPaneLibrary, strings: Strings, modals: ModalHost) {
        self.account = account
        self.avatars = avatars
        self.pane = pane
        self.strings = strings
        self.modals = modals
    }

    /// The chosen peers in the order they were picked; nil when cancelled.
    @MainActor
    public func pick(_ request: PeerPickerRequest) async -> [Int64]? {
        await withCheckedContinuation { continuation in open(request) { continuation.resume(returning: $0) } }
    }

    /// `pick` for one peer.
    @MainActor
    public func pickOne(_ request: PeerPickerRequest) async -> Int64? {
        var request = request
        request.limit = 1
        return await pick(request)?.first
    }

    @discardableResult
    public func open(_ request: PeerPickerRequest, done: @escaping ([Int64]?) -> Void) -> Modal? {
        let session = Session(self, request)
        self.session = session
        let modal = modals.open("app.peer_picker", title: request.title, button: request.limit == 1 ? "" : nil, libraries: ["selectPeers"], implement: session.install) { [weak self] value in
            if self?.session === session { self?.session = nil }
            done(value.map { ($0.asList ?? []).compactMap { Int64($0.text) } })
        }
        session.modal = modal
        session.load()
        return modal
    }

    /// Draws the open picker's rows again (a photo, a status or a chat changed).
    public func setNeedsUpdate() { session?.setNeedsUpdate() }

    /// The chat with a picked peer: known, or looked up for a user without one (createPrivateChat sends nothing).
    @MainActor
    public func chat(for peer: Int64) async -> Int64? {
        if account.store.chats[peer] != nil { return peer }
        return try? await account.client.request(TDObject("createPrivateChat", ["user_id": peer, "force": false])).int("id")
    }

    /// One opened picker: the `selectPeers` library's state.
    public final class Session {
        unowned let picker: PeerPicker
        let request: PeerPickerRequest
        public internal(set) weak var modal: Modal?
        public private(set) var query = ""
        private var emit: ((Value) -> Void)?
        /// Contacts' or members' user ids, once loaded; what the server found for the query.
        private var loaded: [Int64] = []
        private var found: [Int64] = []
        private var ready = false
        private var generation = 0
        private var revision = 0
        private var scheduled = false

        init(_ picker: PeerPicker, _ request: PeerPickerRequest) {
            self.picker = picker
            self.request = request
        }

        private var store: Store { picker.account.store }
        private var peers: PeerList { PeerList(store: store, strings: picker.strings) }

        // MARK: Library

        func install(into libraries: LoomLibraries) {
            let strings = picker.strings
            libraries.implementSource("selectPeers.initial") { [weak self] _, _, emit in
                guard let self else { return {} }
                emit(.record([
                    "ready": .bool(true), "selected": .list(self.request.selected.map { .record(["peerId": .string(String($0)), "title": .string(self.name($0))]) }),
                    "limit": .int(self.request.limit), "okTitle": .string(self.request.ok ?? strings("Modal.OK", fallback: "OK")), "behaviorTitle": .null,
                    "preventsConcurrent": .bool(self.request.confirm != nil), "isNewGroup": .bool(false), "maxGroupMembers": .int(0), "maxSupergroupMembers": .int(0),
                ]))
                return {}
            }
            libraries.implementSource("selectPeers.entries") { [weak self] _, _, emit in
                self?.emit = emit
                self?.publish()
                return { [weak self] in self?.emit = nil }
            }
            libraries.implementAction("selectPeers.search") { [weak self] args, call in
                self?.search(args.first?.asString ?? "")
                call.reply()
            }
            libraries.implementAction("selectPeers.confirm") { [weak self] args, call in
                let event = args.first?.asString ?? "", ids = args.count > 1 ? args[1] : .list([])
                if let confirm = self?.request.confirm {
                    let chosen = (ids.asList ?? []).compactMap { Int64($0.text) }
                    Task { @MainActor in call.send(event, [.bool(await confirm(chosen)), ids]) }
                } else {
                    call.send(event, [.bool(true), ids])
                }
                call.reply()
            }
            libraries.implementAction("selectPeers.action") { [weak self] args, call in
                if let index = args.first?.text.split(separator: ":").last.flatMap({ Int($0) }), let self, self.request.actions.indices.contains(index) {
                    self.request.actions[index].run()
                }
                call.reply()
            }
            libraries.implementAction("selectPeers.limitReached") { [weak self] _, call in
                if let self {
                    let text = self.request.limitText ?? strings("SelectPeers.LimitReached", fallback: "Sorry, you can't select more than %@ users")
                    self.picker.modals.toast(text.replacingOccurrences(of: "%@", with: String(self.request.limit)).replacingOccurrences(of: "%d", with: String(self.request.limit)))
                }
                call.reply()
            }
            for name in ["proceed", "peerAction", "menu"] { libraries.implementAction("selectPeers." + name) { _, call in call.reply() } }
            libraries.implement("selectPeers.groupedCount") { args in .string(args.first?.asInt.map { Numbers.separated($0) } ?? "") }
        }

        // MARK: Data

        func load() {
            switch request.source {
            case .chats, .peers:
                ready = true
                publish()
            case .contacts, .contactsAndChats:
                ask(TDObject("getContacts")) { $0.loaded = ChatSearch.ids($1["user_ids"]) }
            case let .members(chat):
                ask(members(chat, "")) { $0.loaded = Self.memberIds($1) }
            }
        }

        private func members(_ chat: Int64, _ query: String) -> TDObject {
            TDObject("searchChatMembers", ["chat_id": chat, "query": query, "limit": 200, "filter": ["@type": "chatMembersFilterMembers"]])
        }

        static func memberIds(_ result: TDObject) -> [Int64] {
            result.objects("members").compactMap { member in
                let sender = member.object("member_id")
                return sender?.int("user_id") ?? sender?.int("chat_id")
            }
        }

        private func ask(_ request: TDObject, _ keep: @escaping (Session, TDObject) -> Void) {
            let current = generation
            Task { @MainActor [weak self, client = picker.account.client] in
                let result = try? await client.request(request)
                guard let self, self.generation == current else { return }
                if let result { keep(self, result) }
                self.ready = true
                self.publish()
            }
        }

        public func search(_ text: String) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text != query else { return }
            query = text
            found = []
            generation += 1
            ready = true
            publish()
            guard !text.isEmpty else { return }
            let current = generation
            // A short pause so typing does not send a request per key.
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
                guard let self, self.generation == current else { return }
                switch self.request.source {
                case .peers: break
                case .contacts: self.ask(TDObject("searchContacts", ["query": text, "limit": 100])) { $0.found += ChatSearch.ids($1["user_ids"]) }
                case let .members(chat): self.ask(self.members(chat, text)) { $0.found += Self.memberIds($1) }
                case .chats, .contactsAndChats:
                    self.ask(TDObject("searchContacts", ["query": text, "limit": 50])) { $0.found += ChatSearch.ids($1["user_ids"]) }
                    self.ask(TDObject("searchChatsOnServer", ["query": text, "limit": 50])) { $0.found += ChatSearch.ids($1["chat_ids"]) }
                }
            }
        }

        private func name(_ id: Int64) -> String {
            if let category = request.categories.first(where: { $0.id == id }) { return category.title }
            if let chat = store.chats[id] { return peers.title(chat) }
            return store.users[id]?.name ?? ""
        }

        /// Whether the request offers this peer.
        func offers(_ id: Int64) -> Bool {
            guard !request.excluded.contains(id), request.allows?(id) ?? true else { return false }
            let kind: PeerPickerRequest.Kinds
            if id == store.myId { kind = .me }
            else if let user = store.users[store.chats[id]?.userId ?? id] {
                if user.type == "userTypeDeleted" { return false }
                kind = user.type == "userTypeBot" ? .bots : .users
            }
            else if let type = store.chats[id]?.raw.object("type") {
                kind = type.bool("is_channel") ? .channels : type.type == "chatTypeSupergroup" || type.type == "chatTypeBasicGroup" ? .groups : .users
                if type.type == "chatTypeSecret" { return false }
            }
            else { return false }
            guard request.kinds.contains(kind) else { return false }
            if request.canPost, let chat = store.chats[id] { return peers.canPost(chat) }
            return true
        }

        /// The sections of peers shown: a header ("" for none) and ids, each peer once.
        func sections() -> [(header: String, ids: [Int64])] {
            var seen = Set<Int64>()
            func take(_ ids: [Int64], matching: Bool = true) -> [Int64] {
                ids.filter { !self.picker.account.client.veil.conceals($0) && (!matching || PeerList.matches(name($0), query)) && offers($0) && seen.insert($0).inserted }
            }
            let chats = { [self] in peers.chats(first: store.myId.map { [$0] } ?? [], query: query).map(\.id) }
            let byName = { (ids: [Int64]) in ids.sorted { self.name($0).localizedCaseInsensitiveCompare(self.name($1)) == .orderedAscending } }
            let contacts = picker.strings("SelectPeers.Contacts", fallback: "CONTACTS"), others = picker.strings("SelectPeers.Chats", fallback: "CHATS")
            switch request.source {
            case .chats: return [("", take(chats()) + take(found, matching: false))]
            case let .peers(ids): return [("", take(ids))]
            case .contacts: return [("", take(byName(loaded)) + take(found, matching: false))]
            case .members: return [("", take(loaded) + take(found, matching: false))]
            case .contactsAndChats:
                let own = take(byName(loaded))
                return [(contacts, own), (others, take(chats()) + take(found, matching: false))].filter { !$0.ids.isEmpty }
            }
        }

        private func record(_ category: PeerPickerRequest.Category) -> Value {
            .record([
                "id": .string("peer:\(category.id)"), "kind": .string("peer"), "peerId": .string(String(category.id)), "title": .string(category.title), "shortTitle": .string(category.title),
                "avatar": .string(category.avatar), "isSavedMessages": .bool(false), "badge": .string(""), "mark": .string(""), "leftMark": .string(""), "markWidth": .int(16),
                "trustFlags": .int(0), "presence": .string(""), "presenceAccent": .bool(false), "enabled": .bool(true), "selectLeft": .bool(false), "passLeft": .bool(false), "actions": .list([]),
            ])
        }

        private func record(_ id: Int64) -> Value {
            let chat = store.chats[id], user = store.users[chat?.userId ?? id], isSelf = id == store.myId
            var status = "", online = false
            if isSelf {}
            else if let user {
                if user.type == "userTypeBot" { status = (user.username.map { "@\($0) " } ?? "") + picker.strings("Presence.bot") }
                else { (status, online) = PeerStatus.presence(store.statuses[user.id], strings: picker.strings) }
            } else if let chat { (status, online) = picker.pane.status(chat) }
            if let own = request.status { (status, online) = (own(id), false) }
            let marks = PeerMarks(id, store)
            return .record([
                "id": .string("peer:\(id)"), "kind": .string("peer"), "peerId": .string(String(id)), "title": .string(name(id)),
                "shortTitle": .string(isSelf || user == nil ? name(id) : user!.firstName.nonEmpty ?? user!.name),
                "avatar": .string(chat.map { picker.avatars.name(for: $0, size: 32) } ?? picker.avatars.name(forUser: user, id: id, size: 32)),
                "isSavedMessages": .bool(isSelf), "badge": .string(marks.badge), "mark": .string(marks.mark), "leftMark": .string(marks.leftMark), "markWidth": .int(marks.width),
                "trustFlags": .int(marks.trustFlags), "presence": .string(status), "presenceAccent": .bool(online),
                "enabled": .bool(!request.disabled.contains(id)), "selectLeft": .bool(false), "passLeft": .bool(false), "actions": .list([]),
            ])
        }

        /// What `selectPeers.entries` shows.
        func entries() -> Value {
            revision += 1
            guard ready else { return .record(["ready": .bool(false), "revision": .int(revision), "items": .list([])]) }
            var items: [Value] = []
            if query.isEmpty {
                for (index, action) in request.actions.enumerated() {
                    items.append(.record(["id": .string("action:\(index)"), "kind": .string("actionButton"), "title": .string(action.title), "color": .string("accent"),
                                          "icon": .string(action.icon), "iconWidth": .int(28), "iconHeight": .int(28), "closes": .bool(action.closes)]))
                }
            }
            var count = 0
            let categories = request.categories.filter { PeerList.matches($0.title, query) }
            if !categories.isEmpty {
                items.append(.record(["id": .string("header:categories"), "kind": .string("separator"), "title": .string(request.categoriesTitle)]))
                items += categories.map(record)
                count += categories.count
            }
            let sections = sections()
            if !request.categories.isEmpty, sections.contains(where: { !$0.ids.isEmpty }) {
                items.append(.record(["id": .string("header:peers"), "kind": .string("separator"), "title": .string(request.peersTitle)]))
            }
            for section in sections {
                if !section.header.isEmpty { items.append(.record(["id": .string("header:" + section.header), "kind": .string("separator"), "title": .string(section.header)])) }
                items += section.ids.prefix(500 - min(500, count)).map(record)
                count += section.ids.count
            }
            if count == 0 {
                items.append(.record(["id": .string("empty"), "kind": .string("searchEmpty"), "icon": .string("icon.emptySearch"), "iconWidth": .int(84), "iconHeight": .int(82)]))
            }
            return .record(["ready": .bool(true), "revision": .int(revision), "items": .list(items)])
        }

        private func publish() { emit?(entries()) }

        func setNeedsUpdate() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) { [weak self] in
                self?.scheduled = false
                self?.publish()
            }
        }
    }
}
