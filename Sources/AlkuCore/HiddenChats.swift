import Foundation
import TDClient

/// Which of an account's chats are hidden, and those of the space that is open (HiddenChatsVisibility and HiddenChatsContext
/// of the Mac). The list is needed without the phrase, to keep the chats out of sight, so it can be read by whoever can read
/// the account: it is sealed with the database's key when there is one, else a plain file of this user's. Which phrase opens
/// which chats is in the space itself (AlkuLoom/HiddenChats).
public final class HiddenChats {
    private struct Record: Codable {
        var hidden: [Int64] = []
        /// Chats that belong to a hidden one: a person's secret chats, a channel's discussion, the group a group became.
        var linked: [String: [Int64]] = [:]
    }

    private unowned let account: Account
    private let url: URL
    private var key: Data?
    private static let name = "AlkuGram hidden chats"

    /// Chats hidden by the user, without those that belong to them.
    public private(set) var ids: Set<Int64> = []
    private var linked: [Int64: Set<Int64>] = [:]
    /// The chats of the open space; nil when none is.
    public private(set) var space: Set<Int64>?
    /// The file is there but cannot be read: which chats are hidden is not known until their space is opened.
    public private(set) var isDamaged = false
    /// The hidden chats changed, or a space was opened or closed.
    public var onChange: (() -> Void)?

    init(_ account: Account) {
        self.account = account
        url = account.config.directory.appendingPathComponent("alkugram/hidden-chats.json")
    }

    public var isOpen: Bool { space != nil }
    public func with(_ ids: Set<Int64>) -> Set<Int64> { ids.reduce(into: ids) { $0.formUnion(linked[$1] ?? []) } }

    // MARK: The file

    private var sealedURL: URL { url.appendingPathExtension("sealed") }

    /// Once the account is made.
    func load() {
        // A sealed list waits for the key (`read`), which comes before TDLib tells of any chat.
        guard let data = try? Data(contentsOf: url) else { return }
        guard let record = try? JSONDecoder().decode(Record.self, from: data) else { isDamaged = true; return }
        take(record)
    }

    private func take(_ record: Record) {
        ids.formUnion(record.hidden)
        for (id, others) in record.linked { if let id = Int64(id) { linked[id, default: []].formUnion(others) } }
        publish()
    }

    /// The database is about to be opened with this key, which may still be a wrong one: only reads.
    func read(with databaseKey: Data) {
        guard let data = try? Data(contentsOf: sealedURL) else { return }
        guard let plain = KeySeal.open(data, with: KeySeal.derive(databaseKey, for: Self.name), name: Self.name),
              let record = try? JSONDecoder().decode(Record.self, from: plain) else { isDamaged = true; return }
        isDamaged = false
        take(record)
    }

    /// The database is open with this key: a plain list moves into the sealed file.
    func opened(with databaseKey: Data) {
        guard !databaseKey.isEmpty else { return }
        key = KeySeal.derive(databaseKey, for: Self.name)
        if FileManager.default.fileExists(atPath: url.path), save() { try? FileManager.default.removeItem(at: url) }
    }

    @discardableResult
    private func save() -> Bool {
        guard !isDamaged else { return false }
        let record = Record(hidden: ids.sorted(), linked: Dictionary(uniqueKeysWithValues: linked.filter { ids.contains($0.key) }.map { ("\($0.key)", $0.value.sorted()) }))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(record) else { return false }
        if let key {
            guard let sealed = KeySeal.seal(data, with: key, name: Self.name) else { return false }
            return (try? SafeFile.write(sealed, to: sealedURL)) != nil
        }
        return (try? SafeFile.write(data, to: url)) != nil
    }

    // MARK: Hiding

    /// False: the list could not be written, and nothing changed.
    @discardableResult
    public func hide(_ chats: Set<Int64>) -> Bool {
        let fresh = chats.subtracting(ids).filter { $0 != account.store.myId && $0 != 0 }
        guard change({ $0.formUnion(fresh) }) else { return false }
        space?.formUnion(fresh)
        for id in fresh { link(id) }
        publish()
        unpin(with(fresh))
        account.history.drop(with(fresh), kept: true)
        return true
    }

    @discardableResult
    public func unhide(_ chats: Set<Int64>) -> Bool {
        guard change({ $0.subtract(chats) }) else { return false }
        space?.subtract(chats)
        publish()
        return true
    }

    private func change(_ body: (inout Set<Int64>) -> Void) -> Bool {
        let before = ids
        body(&ids)
        guard ids != before else { return true }
        if save() { return true }
        ids = before
        return false
    }

    /// Shows a space's chats, and nothing else in the lists. The space knows them itself: a list that was lost is made again.
    public func enter(_ chats: Set<Int64>) {
        isDamaged = false
        _ = change { $0.formUnion(chats) }
        if let space { account.history.drop(with(space.subtracting(chats)), kept: false) }
        space = chats
        for id in chats where linked[id] == nil { link(id) }
        publish()
    }

    public func leave() {
        guard let space else { return }
        self.space = nil
        publish()
        account.history.drop(with(space), kept: false)
    }

    private func publish() {
        account.client.veil.set(hidden: with(ids), open: space.map(with))
        account.visibilityChanged(shown: account.store.veilChanged())
        account.news.drop(account.client.veil.conceals)
        onChange?()
    }

    // MARK: Chats that belong to a hidden one

    /// Hears every update before anybody else does.
    func learn(_ update: TDObject) {
        switch update.type {
        case "updateOption" where update.string("name") == "my_id": takeLeft(update.object("value")?.int("value"))
        case _ where ids.isEmpty: return
        case "updateNewChat":
            guard let type = update.object("chat")?.object("type"), type.type == "chatTypeSecret", let user = type.int("user_id"), let id = update.object("chat")?.int("id") else { return }
            add(id, to: user)
        case "updateSecretChat":
            guard let chat = update.object("secret_chat"), let user = chat.int("user_id"), let id = chat.int("id") else { return }
            add(-2_000_000_000_000 + id, to: user)
        case "updateBasicGroup":
            guard let group = update.object("basic_group"), let id = group.int("id"), let next = group.int("upgraded_to_supergroup_id"), next != 0 else { return }
            add(-1_000_000_000_000 - next, to: -id)
        case "updateSupergroupFullInfo":
            guard let id = update.int("supergroup_id"), let info = update.object("supergroup_full_info") else { return }
            learn(-1_000_000_000_000 - id, info)
        default: return
        }
    }

    private func learn(_ chat: Int64, _ info: TDObject) {
        for field in ["linked_chat_id", "direct_messages_chat_id"] { if let id = info.int(field), id != 0 { add(id, to: chat) } }
        if let id = info.int("upgraded_from_basic_group_id"), id != 0 { add(-id, to: chat) }
    }

    private func add(_ id: Int64, to chat: Int64) {
        guard ids.contains(chat), id != chat, linked[chat]?.contains(id) != true else { return }
        linked[chat, default: []].insert(id)
        save()
        publish()
    }

    /// What is known of a chat now, and what TDLib can tell about it.
    private func link(_ id: Int64) {
        let store = account.store
        for chat in Array(store.chats.values) + Array(store.veiled.values) where chat.type == "chatTypeSecret" && chat.userId == id { add(chat.id, to: id) }
        if id < 0, id > -1_000_000_000_000, let next = store.basicGroups[-id]?.int("upgraded_to_supergroup_id"), next != 0 { add(-1_000_000_000_000 - next, to: id) }
        guard id < -1_000_000_000_000, id > -1_999_999_999_999 else { return }
        account.client.sendUnveiled(TDObject("getSupergroupFullInfo", ["supergroup_id": -id - 1_000_000_000_000])) { [weak self] answer in
            if answer.type == "supergroupFullInfo" { self?.learn(id, answer) }
        }
    }

    /// Asks TDLib for the hidden chats once it is connected: their unread messages are in its counts. Only reads.
    func ready() {
        for id in with(ids) {
            account.client.sendUnveiled(TDObject("getChat", ["chat_id": id])) { [weak account] chat in
                guard let account, chat.type == "chat", account.store.veiled[id] == nil, account.store.chats[id] == nil else { return }
                account.store.apply(TDObject("updateNewChat", ["chat": chat.fields]))
                account.countsChanged()
            }
        }
        for id in ids where linked[id] == nil { link(id) }
    }

    /// Hidden chats are not pinned: the places would show that something is missing.
    private func unpin(_ chats: Set<Int64>) {
        let client = account.client
        for kind in [ChatListKind.main, .archive] {
            for id in chats where account.store.isPinnedByTDLib(id, in: kind) {
                client.sendUnveiled(TDObject("toggleChatIsPinned", ["chat_list": kind.td, "chat_id": id, "is_pinned": false]))
            }
        }
        for folder in account.store.allFolders where chats.contains(where: { account.store.isPinnedByTDLib($0, in: .folder(folder.id)) }) {
            client.sendUnveiled(TDObject("getChatFolder", ["chat_folder_id": folder.id])) { answer in
                guard answer.type == "chatFolder" else { return }
                var rules = answer
                let pinned = rules.ints("pinned_chat_ids")
                rules["pinned_chat_ids"] = pinned.filter { !chats.contains($0) }
                rules["included_chat_ids"] = rules.ints("included_chat_ids") + pinned.filter(chats.contains)
                client.sendUnveiled(TDObject("editChatFolder", ["chat_folder_id": folder.id, "folder": rules.fields]))
            }
        }
    }

    // MARK: Signing out

    /// Signing out deletes the account's folder, and the chats stay hidden all the same when the account comes back, as on the
    /// Mac. The key goes with the folder, so what waits for that is a plain file of ids.
    private func leftURL(_ user: Int64) -> URL { account.config.directory.deletingLastPathComponent().appendingPathComponent("hidden-space/left-\(user).json") }

    func signedOut() {
        guard let user = account.store.myId, !ids.isEmpty else { return }
        if let data = try? JSONEncoder().encode(Record(hidden: with(ids).sorted())) { try? SafeFile.write(data, to: leftURL(user)) }
    }

    private func takeLeft(_ user: Int64?) {
        guard let user, let data = try? Data(contentsOf: leftURL(user)), let record = try? JSONDecoder().decode(Record.self, from: data) else { return }
        take(record)
        if save() { try? FileManager.default.removeItem(at: leftURL(user)) }
    }
}
