import AlkuCore
import Foundation
import LoomCore
import TDClient

/// Ctrl+K: the Mac's quick.switcher.loom. With no text, the chats used last and the people written to most; with text,
/// Saved Messages when its name fits, the chats this device knows, then TDLib's. A forum opens its topics. Reads only.
public final class QuickSwitcher {
    private let account: Account
    private let avatars: Avatars
    private let strings: Strings
    public var onOpen: ((Int64) -> Void)?
    public var onOpenTopic: ((_ chat: Int64, _ topic: Int64) -> Void)?
    /// See `ChatSearch.gate`: a phrase typed here opens nothing, and is not sent either.
    public var gate: ((String, @escaping (Bool) -> Void) -> Void)?
    /// The chats opened here, the last one first.
    public private(set) var used: [Int64] = []
    private var top: [Int64] = []

    public init(account: Account, avatars: Avatars, strings: Strings) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
    }

    /// Notes that a chat is shown now.
    public func note(_ chat: Int64) {
        guard used.first != chat else { return }
        used = Array(([chat] + used.filter { $0 != chat }).prefix(20))
    }

    /// The switcher's rows for a query and what the server found for it.
    func items(query: String, found: [Int64], top: [Int64], loading: Bool = false) -> [Value] {
        let store = account.store
        var seen = Set<Int64>()
        func rows(_ ids: [Int64]) -> [Value] {
            let ids = ids.filter { store.chats[$0] != nil && seen.insert($0).inserted }
            return ids.enumerated().map { peer($1, separator: $0 + 1 < ids.count) }
        }
        var items: [Value] = []
        func section(_ id: String, _ ids: [Int64]) {
            let peers = rows(ids)
            if !peers.isEmpty { items += [.record(["kind": .string("header"), "id": .string(id)])] + peers }
        }
        if query.isEmpty {
            section("recently", Array(used.dropFirst().filter { $0 != store.myId }.prefix(3)))
            // Before TDLib knows whom the user writes to, the list's first chats.
            section("popular", (store.myId.map { [$0] } ?? []) + (top.isEmpty ? Array(store.list(.main).prefix(15)) : top))
        } else {
            let saved = store.myId.flatMap { id in strings("Peer.SavedMessages").lowercased().hasPrefix(query.lowercased()) ? id : nil }
            items = rows((saved.map { [$0] } ?? []) + ChatSearch.matches(query, account: account, strings: strings) + found)
        }
        if items.isEmpty, !loading { items = [.record(["kind": .string("empty"), "id": .string("empty")])] }
        return items
    }

    private func peer(_ id: Int64, separator: Bool) -> Value {
        guard let chat = account.store.chats[id] else { return .null }
        let marks = PeerMarks(id, account.store)
        return .record([
            "kind": .string("peer"), "id": .string("\(id)"), "title": .string(chat.title), "saved": .bool(id == account.store.myId),
            "avatar": .string(avatars.name(for: chat, size: 30)), "secret": .bool(chat.type == "chatTypeSecret"), "forum": .bool(isForum(id)),
            "separator": .bool(separator), "mark": .string(marks.any), "markWidth": .int(marks.any.isEmpty ? 0 : marks.width), "leftMark": .string(marks.leftMark), "account": .string(""), "premium": .bool(marks.isPremium),
        ])
    }

    func isForum(_ id: Int64) -> Bool {
        account.store.chats[id]?.raw.object("type")?.int("supergroup_id").flatMap { account.store.supergroups[$0] }?.bool("is_forum") == true
    }

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("quickSwitcher.peers") { [weak self] args, _, update in
            guard let self else { return {} }
            let query = (args.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            func send(_ found: [Int64], loading: Bool) {
                update(.record(["ready": .bool(true), "accountsLimit": .int(0), "items": .list(self.items(query: query, found: found, top: self.top, loading: loading))]))
            }
            send([], loading: true)
            let task = Task { @MainActor in
                if query.isEmpty {
                    let result = try? await self.account.client.request(TDObject("getTopChats", ["category": ["@type": "topChatCategoryUsers"], "limit": 15]))
                    self.top = ChatSearch.ids(result?["chat_ids"])
                    if !Task.isCancelled { send([], loading: false) }
                    return
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
                if let gate = self.gate, !Task.isCancelled {
                    let passes = await withCheckedContinuation { done in gate(query) { done.resume(returning: $0) } }
                    guard passes, !Task.isCancelled else { return }
                }
                var found: [Int64] = []
                for method in ["searchChats", "searchChatsOnServer"] where !Task.isCancelled {
                    let result = try? await self.account.client.request(TDObject(method, ["query": query, "limit": 20]))
                    found += ChatSearch.ids(result?["chat_ids"])
                }
                if !Task.isCancelled { send(found, loading: false) }
            }
            return { task.cancel() }
        }
        libraries.implementSource("quickSwitcher.topics") { [weak self] args, _, update in
            guard let self, case let .record(fields)? = args.first, let peer = fields["peer"]?.text, let chat = Int64(peer) else { update(.null); return {} }
            let generation = fields["generation"] ?? .int(0)
            let task = Task { @MainActor in
                let topics = await self.account.forumTopics(chat)
                guard !Task.isCancelled else { return }
                update(.record(["peer": .string(peer), "generation": generation, "ready": .bool(true), "items": .list(topics.map { topic in
                    .record(["id": .string("\(topic.id)"), "title": .string(topic.name), "icon": .string(""),
                             "avatar": .string("avatar:letters:30:\(topic.id % 7):\(Avatars.initials(topic.name))")])
                })]))
            }
            return { task.cancel() }
        }
        libraries.implementAction("quickSwitcher.openChat") { [weak self] args, call in
            if let id = args.first.flatMap({ Int64($0.text) }) { self?.onOpen?(id) }
            call.reply()
        }
        libraries.implementAction("quickSwitcher.openTopic") { [weak self] args, call in
            if args.count == 2, let chat = Int64(args[0].text), let topic = Int64(args[1].text) { self?.onOpenTopic?(chat, topic) }
            call.reply()
        }
        // The accounts mode (Mac: ⌘⇧K) is not opened here: another account needs a restart of the app.
        for name in ["switchAccount", "addAccount", "accountsLimit"] { libraries.implementAction("quickSwitcher.\(name)") { _, call in call.reply() } }
    }
}

extension Account {
    /// A forum's topics (`getForumTopics`, a read), as the server orders them.
    @MainActor public func forumTopics(_ chat: Int64, query: String = "", limit: Int = 100) async -> [(id: Int64, name: String)] {
        let result = try? await client.request(TDObject("getForumTopics", [
            "chat_id": chat, "query": query, "exclude_open": false, "exclude_closed": false, "offset_date": 0, "offset_message_id": 0, "offset_forum_topic_id": 0, "limit": limit,
        ]))
        return (result?.objects("topics") ?? []).compactMap { topic in
            topic.object("info").flatMap { info in info.int("forum_topic_id").map { ($0, info.string("name") ?? "") } }
        }
    }
}
