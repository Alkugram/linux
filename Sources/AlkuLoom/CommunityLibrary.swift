import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// The Mac's community documents (community.view, .add, .create and .requests.loom) over CommunityStore, as modals.
/// What they open besides is the host's.
public final class CommunityLibrary {
    let account: Account
    let strings: Strings
    let modals: ModalHost
    public let store: CommunityStore
    public var openChat: (Int64) -> Void = { _ in }
    public var setMuted: (Int64, Bool) -> Void = { _, _ in }
    /// The bot's Mini App.
    public var openApp: (Int64) -> Void = { _ in }
    public var pickChat: (_ title: String, _ excluded: Set<Int64>) async -> Int64? = { _, _ in nil }
    public var pickUser: (_ title: String, _ excluded: Set<Int64>) async -> Int64? = { _, _ in nil }
    public var pickPhoto: (@escaping (String?) -> Void) -> Void = { $0(nil) }
    public var openProfile: (Int64) -> Void = { _ in }
    /// Image names: a community's by its name and small photo, a person's.
    public var avatar: (_ title: String, _ photo: TDObject?, _ size: Int) -> String = { _, _, _ in "" }
    public var userAvatar: (_ id: Int64, _ size: Int) -> String = { id, _ in "peer:\(id)" }
    /// Pictures on their way to a community.
    var uploads: [Int64: String] = [:]
    public var now: () -> Date = { Date() }
    private var emitters: [Int: () -> Void] = [:]
    private var count = 0

    public init(account: Account, strings: Strings, modals: ModalHost, store: CommunityStore) {
        self.account = account
        self.strings = strings
        self.modals = modals
        self.store = store
        store.onChange = { [weak self] in self?.emitters.values.forEach { $0() } }
    }

    func refresh() {
        emitters.values.forEach { $0() }
        LoomTransaction.flush()
    }

    func source(_ libraries: LoomLibraries, _ name: String, _ value: @escaping (_ args: [Value]) -> Value) {
        libraries.implementSource(name) { [weak self] args, _, emit in
            guard let self else { return {} }
            self.count += 1
            let key = self.count
            self.emitters[key] = { emit(value(args)) }
            emit(value(args))
            return { [weak self] in self?.emitters[key] = nil }
        }
    }

    func attempt(_ call: LoomCall? = nil, _ body: @escaping () async throws -> Void) {
        Task { @MainActor [weak self] in
            do { try await body() } catch {
                if let call { call.send("communityViewFailed", []) } else if let self { self.modals.toast(self.strings("CommunityView.SomethingWentWrong")) }
            }
        }
    }

    static func id(_ value: Value?) -> Int64? { value.flatMap { Int64($0.text) } }

    func members(_ chatId: Int64) -> Int? {
        guard let type = account.store.chats[chatId]?.raw.object("type") else { return nil }
        if let id = type.int("supergroup_id") { return account.store.memberCounts["s\(id)"].flatMap { $0 > 0 ? $0 : nil } }
        return type.int("basic_group_id").flatMap { account.store.memberCounts["b\($0)"] }
    }

    // MARK: The community

    public func open(_ id: Int64) {
        modals.open("community.view", button: store.canAdd(id) ? nil : "", state: ["canAddChats": .bool(store.canAdd(id))],
                    libraries: ["community", "navigate"], implement: { self.installView($0, id) }, done: { _ in })
        attempt { [store] in try await store.load(id) }
    }

    func installView(_ libraries: LoomLibraries, _ id: Int64) {
        source(libraries, "community.viewState") { [weak self] _ in self?.viewState(id) ?? .null }
        libraries.implementAction("navigate.chat") { [weak self] args, call in
            if let chat = Self.id(args.first) { DispatchQueue.main.async { self?.openChat(chat) } }
            call.reply()
        }
        func action(_ name: String, _ body: @escaping (CommunityLibrary, [Value], LoomCall) -> Void) {
            libraries.implementAction("community." + name) { [weak self] args, call in
                if let self { body(self, args, call) }
                call.reply()
            }
        }
        action("setViewCollapsed") { me, args, call in
            let on = args.first?.isTruthy == true
            me.attempt(call) { try await me.store.setCollapsed(id, on) }
        }
        action("toggleViewMute") { me, args, _ in
            if let chat = Self.id(args.first), let known = me.account.store.chats[chat] { me.setMuted(chat, !known.muted) }
        }
        action("changeViewLink") { me, args, call in
            guard let chat = Self.id(args.first), args.count == 2 else { return }
            let visible = args[1]
            me.attempt(call) {
                if visible == .null { try await me.store.remove(id, chat: chat) } else { try await me.store.add(id, chat: chat, hidden: !visible.isTruthy) }
            }
        }
        action("openViewEdit") { me, _, _ in me.openEdit(id) }
        action("openViewRequests") { me, _, call in me.openRequests(id) { if $0?.asString == "settings" { call.send("communityViewRequestSettings", []) } } }
        action("openMiniApp") { me, args, _ in if let chat = Self.id(args.first) { me.openApp(chat) } }
        action("pickViewChat") { me, args, call in
            Task { @MainActor in
                if let chat = await me.pickChat(args.first?.text ?? "", Set(me.store.chats(id).map(\.chatId))) { call.send("communityViewChatPicked", [.string(String(chat))]) }
            }
        }
        action("openViewAddChat") { me, args, _ in if let chat = Self.id(args.first) { me.openAdd(chat, to: id) } }
    }

    func viewState(_ id: Int64) -> Value {
        guard let community = store.communities[id] else { return .record(["title": .null, "chats": .list([])]) }
        return .record([
            "title": .string(community.string("name") ?? ""), "admin": .bool(store.isAdmin(id)), "collapsed": .bool(community.bool("are_chats_collapsed")),
            "pending": .int(Int(store.full[id]?.int("add_chat_request_count") ?? 0)), "chats": .list(store.chats(id).map(row)),
        ])
    }

    private func row(_ link: CommunityStore.Link) -> Value {
        guard let chat = account.store.chats[link.chatId] else { return .null }
        let type = chat.raw.object("type"), user = chat.userId.flatMap { account.store.users[$0] }
        var participation = Value.null, address: Value = .null
        if let group = type?.int("supergroup_id").flatMap({ account.store.supergroups[$0] }) {
            let status = group.object("status")
            switch status?.type {
            case "chatMemberStatusLeft": participation = .int(1)
            case "chatMemberStatusBanned": participation = .int(2)
            case "chatMemberStatusCreator", "chatMemberStatusRestricted": participation = .int(status?.bool("is_member") == false ? 1 : 0)
            default: participation = .int(0)
            }
            if let name = (group.object("usernames")?["active_usernames"] as? [String])?.first { address = .string(name) }
        }
        let last = chat.lastMessage
        var preview: [Value] = []
        if let last { preview = CustomEmoji.styledSpans(MessagePreview.words([last], reveal: HiddenMessages.preview)) }
        return .record([
            "id": .string(String(chat.id)), "title": .string(chat.title), "participation": participation,
            "botHasWebApp": user.map { .bool($0.raw.object("type")?.bool("has_main_web_app") ?? false) } ?? .null, "addressName": address,
            "canViewHistory": .bool(link.canViewHistory), "visible": .bool(!link.isHidden), "members": members(chat.id).map(Value.int) ?? .null,
            "preview": .list(preview), "timestamp": last?.int("date").map { .int(Int($0)) } ?? .null,
            "date": last?.int("date").map { .string(ChatListLibrary.formatDate(Int($0), now: now())) } ?? .null,
            "unread": .int(chat.unreadCount), "markedUnread": .bool(chat.raw.bool("is_marked_as_unread")), "muted": .bool(chat.muted),
        ])
    }

    // MARK: Adding and creating

    private func installForm(_ libraries: LoomLibraries) {
        source(libraries, "peers.get") { [weak self] args in
            .list((args.first?.asList ?? []).compactMap { value in
                guard let id = Self.id(value), let chat = self?.account.store.chats[id] else { return nil }
                return .record(["id": .string(String(id)), "title": .string(chat.title), "avatar": .string("peer:\(id)")])
            })
        }
        source(libraries, "community.addChatMemberCount") { [weak self] args in Self.id(args.first).flatMap { self?.members($0) }.map(Value.int) ?? .null }
    }

    /// The documents' names of TDLib's errors.
    static func status(_ error: Error) -> String {
        switch (error as? TDError)?.message {
        case "COMMUNITY_REQUEST_CREATED": return "requestCreated"
        case "COMMUNITY_PEERS_TOO_MUCH": return "peersTooMuch"
        case "CHAT_ADMIN_REQUIRED": return "adminRequired"
        default: return "generic"
        }
    }

    public func openAdd(_ chat: Int64, to id: Int64, done: @escaping () -> Void = {}) {
        var added = false
        modals.open("community.add", state: ["communityId": .string(String(id)), "peerId": .string(String(chat))], libraries: ["community", "peers"], implement: { [weak self] libraries in
            self?.installForm(libraries)
            libraries.implementAction("community.addChat") { args, call in
                let hidden = args.count > 2 && !args[2].isTruthy
                call.reply()
                Task { @MainActor in
                    do {
                        try await self?.store.add(id, chat: chat, hidden: hidden)
                        added = true
                        call.send("addChatResult", [.string("added")])
                    } catch { added = Self.status(error) == "requestCreated"; call.send("addChatResult", [.string(Self.status(error))]) }
                }
            }
        }, done: { _ in if added { done() } })
    }

    /// A new community around a chat the user owns.
    public func openCreate(_ chat: Int64, done: @escaping () -> Void = {}) {
        var created = false
        modals.open("community.create", state: ["peerId": .string(String(chat))], libraries: ["community", "peers"], implement: { [weak self] libraries in
            self?.installForm(libraries)
            libraries.implementAction("community.create") { args, call in
                let name = args.count > 1 ? args[1].text : "", hidden = args.count > 2 && !args[2].isTruthy
                call.reply()
                Task { @MainActor in
                    do {
                        _ = try await self?.store.create(name, chat: chat, hidden: hidden)
                        created = true
                        call.send("createResult", [.string("created")])
                    } catch { call.send("createResult", [.string(Self.status(error))]) }
                }
            }
        }, done: { _ in if created { done() } })
    }

    /// Adding a chat of the user's to a community they manage, or a new one around it: the Mac's community.intro.loom.
    public func openIntro(_ chat: Int64, done: @escaping () -> Void = {}) {
        let limit = (account.store.options["community_chat_count_max"] as? NSNumber)?.intValue ?? 100
        var joined: [Int64] = []
        modals.open("community.intro", title: "", button: "", meta: ["closeButton": .bool(true)], libraries: ["community", "peers"], implement: { [weak self] libraries in
            guard let self else { return }
            self.source(libraries, "peers.get") { [weak self] args in
                .list((args.first?.asList ?? []).compactMap { value in
                    guard let self, let id = Self.id(value), let community = self.store.communities[id] else { return nil }
                    let title = community.string("name") ?? ""
                    return .record(["id": .string(String(id)), "title": .string(title), "avatar": .string(self.avatar(title, community.object("photo"), 36))])
                })
            }
            self.source(libraries, "community.linkSubject") { [weak self] _ in
                let known = self?.account.store.chats[chat], type = known?.raw.object("type")
                return .record(["isBroadcast": .bool(type?.bool("is_channel") ?? false), "isUser": .bool(known?.userId != nil), "avatar": .string(known.flatMap { self?.avatar($0.title, $0.photo, 80) } ?? ""), "stackScale": .double(1.5)])
            }
            self.source(libraries, "community.linkTargets") { [weak self] _ in
                guard let self else { return .null }
                return .record(["ids": .list(joined.map { .string(String($0)) }), "limit": .int(limit), "details": .record(LoomRecord(joined.reduce(into: [:]) { details, id in
                    guard self.store.communities[id] != nil else { return }
                    // Known chats only: without them the row says "0".
                    details[String(id)] = .record(["canManage": .bool(self.store.canEditChats(id)), "linkedCount": .int(self.store.chats(id).count)])
                }))])
            }
            libraries.implementAction("community.openCreate") { [weak self] _, call in
                call.reply()
                self?.openCreate(chat) { call.send("linkFinished", []); done() }
            }
            libraries.implementAction("community.openAdd") { [weak self] args, call in
                call.reply()
                if let id = Self.id(args.first) { self?.openAdd(chat, to: id) { call.send("linkFinished", []); done() } }
            }
        }, done: { _ in })
        attempt { [weak self] in
            guard let self else { return }
            joined = await self.store.loadJoined()
            self.refresh()
            for id in joined where self.store.canEditChats(id) && self.store.full[id] == nil { try? await self.store.load(id) }
        }
    }

    // MARK: Requests

    public func openRequests(_ id: Int64, done: @escaping (Value?) -> Void = { _ in }) {
        modals.open("community.requests", libraries: ["communityRequests", "navigate"], implement: { [weak self] libraries in
            guard let self else { return }
            self.source(libraries, "communityRequests.state") { [weak self] _ in self?.requestsState(id) ?? .null }
            libraries.implementAction("navigate.chat") { args, call in
                if let chat = Self.id(args.first) { DispatchQueue.main.async { self.openChat(chat) } }
                call.reply()
            }
            libraries.implementAction("communityRequests.update") { args, call in
                if let chat = Self.id(args.first), args.count > 1 { self.attempt { try await self.store.answer(id, chat: chat, approve: args[1].isTruthy) } }
                call.reply()
            }
            libraries.implementAction("communityRequests.updateAll") { args, call in
                self.attempt { try await self.store.answerAll(id, approve: args.first?.isTruthy == true) }
                call.reply()
            }
            libraries.implementAction("communityRequests.loadMore") { _, call in
                self.attempt { try await self.store.loadRequests(id, more: true) }
                call.reply()
            }
            // The Mac shows an invite-only chat's card with "Message" to the one who asked: here the message at once.
            libraries.implementAction("communityRequests.previewPrivate") { args, call in
                if let chat = Self.id(args.first), args.count > 1, let from = self.store.requests[id]?.first(where: { $0.chatId == chat })?.from, self.account.store.chats[from] != nil {
                    call.send(args[1].text, [.string(String(from))])
                }
                call.reply()
            }
        }, done: done)
        attempt { [store] in try await store.loadRequests(id) }
    }

    func requestsState(_ id: Int64) -> Value {
        let banned = !(store.communities[id]?.object("permissions")?.bool("can_edit_chat_list") ?? true)
        return .record(["hasLoadedOnce": .bool(store.requests[id] != nil), "banManageLinkedPeers": .bool(banned), "requests": .list((store.requests[id] ?? []).map { request in
            let user = account.store.users[request.from]
            return .record([
                "id": .string(String(request.chatId)), "visible": .bool(!request.isHidden), "members": members(request.chatId).map(Value.int) ?? .null,
                "peer": account.store.chats[request.chatId].map { .record(["title": .string($0.title)]) } ?? .null,
                "requester": user.map { .record(["user": .bool(true), "firstName": .string($0.firstName), "lastName": .string($0.raw.string("last_name") ?? "")]) } ?? .null,
            ])
        })])
    }
}
