import AlkuCore
import Foundation
import LoomCore
import TDClient

/// Shared folders (Telegram for macOS's FolderSharingUI): a folder's invite links, the window of one link with its chats
/// (folder.sharelink.loom), the windows to share, join and leave a folder (folder.sharing.loom).
public final class FolderSharing {
    public struct Link: Equatable {
        public var url: String
        public var name: String
        public var chats: [Int64]

        init?(_ object: TDObject?) {
            guard let object, let url = object.string("invite_link"), !url.isEmpty else { return nil }
            self.url = url
            name = object.string("name") ?? ""
            chats = ChatSearch.ids(object["chat_ids"])
        }
        /// What the window of a folder's links calls it.
        var slug: String { url.components(separatedBy: "/").last ?? url }
    }

    let account: Account
    let strings: Strings
    let modals: ModalHost
    let service: ChatFolderService
    /// The links of each folder, once read.
    public private(set) var links: [Int64: [Link]] = [:]
    private var observers: [UUID: (Int64) -> Void] = [:]

    /// Shares a link to chats, puts a text on the clipboard, shows a folder's chats.
    public var onShare: ((String) -> Void)?
    public var onCopy: ((String) -> Void)?
    public var onShowFolder: ((Int64) -> Void)?

    public init(account: Account, strings: Strings, modals: ModalHost, service: ChatFolderService) {
        self.account = account
        self.strings = strings
        self.modals = modals
        self.service = service
    }

    // MARK: Requests

    func request(_ type: String, _ fields: [String: Any]) async throws -> TDObject { try await account.client.request(TDObject(type, fields)) }

    var onDismissUpdates: (() -> Void)?

    @discardableResult
    func observe(_ body: @escaping (Int64) -> Void) -> UUID {
        let id = UUID()
        observers[id] = body
        return id
    }
    func stop(_ id: UUID) { observers[id] = nil }

    private func set(_ folder: Int64, _ list: [Link]) {
        links[folder] = list
        for tell in observers.values { tell(folder) }
    }

    @MainActor func load(_ folder: Int64) async {
        do { set(folder, try await request("getChatFolderInviteLinks", ["chat_folder_id": folder]).objects("invite_links").compactMap { Link($0) }) } catch {
            FileHandle.standardError.write(Data("alkugram: getChatFolderInviteLinks: \(error)\n".utf8))
            if links[folder] == nil { set(folder, []) }
        }
    }

    /// The Mac's names of what went wrong.
    static func problem(_ error: Error) -> String {
        switch (error as? TDError)?.message ?? "" {
        case let text where text.contains("FILTERS_TOO_MUCH"): return "folders"
        case let text where text.contains("CHATLISTS_TOO_MUCH"): return "sharedFolders"
        case let text where text.contains("INVITES_TOO_MUCH"): return "sharedInvites"
        case let text where text.contains("USER_CHANNELS_TOO_MUCH"): return "someUserTooManyChannels"
        case let text where text.contains("CHANNELS_TOO_MUCH"): return "channels"
        default: return "generic"
        }
    }

    private var isPremium: Bool { account.store.myId.flatMap { account.store.users[$0]?.isPremium } ?? false }

    /// The limits' texts; the Premium page behind the Mac's is not built.
    func showLimit(_ reason: String) {
        let names: [String: (key: String, option: String, free: Int, premium: Int)] = [
            "folders": ("Folders", "chat_folder_count_max", 10, 30), "sharedFolders": ("SharedFolders", "added_shareable_chat_folder_count_max", 2, 20),
            "sharedInvites": ("SharedFoldersInvites", "chat_folder_invite_link_count_max", 3, 100),
        ]
        guard let limit = names[reason] else {
            modals.info(text: strings("Join.Channels.Over", fallback: strings("UnknownError")))
            return
        }
        let now = account.option(limit.option, isPremium ? limit.premium : limit.free)
        let text = isPremium ? strings("Premium.Limit.Locked.\(limit.key).Info") : strings("Premium.Limit.\(limit.key).Info")
        modals.info(text: text.replacingOccurrences(of: "%1$@", with: "\(now)").replacingOccurrences(of: "%2$@", with: "\(limit.premium)"))
    }

    /// Makes a link with every chat that can be shared. nil: the folder has none (the window says so).
    @MainActor func create(_ folder: Int64) async -> (link: Link?, error: String) {
        do {
            let chats = ChatSearch.ids(try await request("getChatsForChatFolderInviteLink", ["chat_folder_id": folder])["chat_ids"])
            guard !chats.isEmpty else { return (nil, "") }
            guard let link = Link(try await request("createChatFolderInviteLink", ["chat_folder_id": folder, "name": "", "chat_ids": chats])) else { return (nil, "generic") }
            set(folder, (links[folder] ?? []).filter { $0.url != link.url } + [link])
            return (link, "")
        } catch { return (nil, Self.problem(error)) }
    }

    @MainActor func delete(_ link: Link, of folder: Int64) async -> Bool {
        let before = links[folder] ?? []
        set(folder, before.filter { $0.url != link.url })
        do { _ = try await request("deleteChatFolderInviteLink", ["chat_folder_id": folder, "invite_link": link.url]); return true } catch {
            set(folder, before)
            return false
        }
    }

    // MARK: One link

    /// The window of a link; without one it tells why the folder has nothing to share.
    @MainActor func open(_ link: Link?, of folder: Int64) async {
        guard let rules = await service.folder(folder) else { return }
        var peers: [Value]?
        var emit: ((Value) -> Void)?
        func state() -> Value { .record(["ready": .bool(peers != nil), "peers": .list(peers ?? [])]) }
        let included = rules.pinned + rules.included
        let now = link
        _ = modals.open("folder.sharelink", state: [
            "folderName": .string(rules.title), "includedIds": .record(LoomRecord(Dictionary(included.map { (String($0), Value.bool(true)) }, uniquingKeysWith: { a, _ in a }))),
            "link": link.map { .record(["url": .string($0.url), "title": .string($0.name), "peers": .list($0.chats.map { .string(String($0)) })]) } ?? .null,
            "draftTitle": .string(link?.name ?? ""), "modalTitle": .string(link.flatMap { $0.name.isEmpty ? nil : $0.name } ?? "ShareFolder.Title"),
        ], libraries: ["shareCloudFolder"], implement: { [weak self] libraries in
            libraries.implementSource("shareCloudFolder.peers") { _, _, tell in
                emit = tell
                tell(state())
                return { emit = nil }
            }
            libraries.implementAction("shareCloudFolder.copy") { _, call in if let now { self?.onCopy?(now.url) }; call.reply() }
            libraries.implementAction("shareCloudFolder.share") { _, call in if let now { self?.onShare?(now.url) }; call.reply() }
            libraries.implementAction("shareCloudFolder.rename") { args, call in
                Task { @MainActor in
                    guard let self, let event = args.first?.text else { return }
                    if let name = await self.modals.input(title: self.strings("ShareFolder.NameLink.Title"), placeholder: self.strings("ShareFolder.NameLink.Placeholder"), value: args.last?.text ?? "", limit: 32, allowsEmpty: true) { call.send(event, [.string(name)]) }
                    call.reply()
                }
            }
            libraries.implementAction("shareCloudFolder.save") { args, call in
                Task { @MainActor in
                    guard let self, let now, args.count == 3, let event = args[0].asString else { return }
                    // Chats of the link that the window could not show stay on it.
                    let chats = (args[2].asList ?? []).compactMap { Int64($0.text) } + now.chats.filter { self.account.store.chats[$0] == nil }
                    do {
                        let saved = try await self.request("editChatFolderInviteLink", ["chat_folder_id": folder, "invite_link": now.url, "name": args[1].text, "chat_ids": chats])
                        self.set(folder, (self.links[folder] ?? []).map { $0.url == now.url ? Link(saved) ?? $0 : $0 })
                        call.send(event, [.string("saved")])
                    } catch { call.send(event, [.string("failed")]) }
                    call.reply()
                }
            }
            libraries.implementAction("shareCloudFolder.delete") { args, call in
                Task { @MainActor in
                    guard let self, let now, let event = args.first?.text else { return }
                    call.send(event, [.string(await self.delete(now, of: folder) ? "deleted" : "failed")])
                    call.reply()
                }
            }
        }) { _ in }
        // Which of the chats may be shared: TDLib knows.
        let eligible = Set(ChatSearch.ids((try? await request("getChatsForChatFolderInviteLink", ["chat_folder_id": folder]))?["chat_ids"]))
        let first = link?.chats ?? []
        peers = (first + included.filter { !first.contains($0) }).compactMap { id in
            guard let chat = account.store.chats[id] else { return nil }
            let user = chat.userId.flatMap { account.store.users[$0] }
            return .record(["id": .string(String(id)), "title": .string(chat.title), "eligible": .bool(eligible.contains(id)), "bot": .bool(user?.type == "userTypeBot"),
                            "user": .bool(chat.userId != nil), "channel": .bool(chat.raw.object("type")?.bool("is_channel") == true)])
        }
        emit?(state())
    }

    // MARK: The folder's window

    private func peers(_ ids: [Int64], joined: Set<Int64> = []) -> [Value] {
        ids.compactMap { id in
            guard let chat = account.store.chats[id] else { return nil }
            let type = chat.raw.object("type")
            let forum = type?.int("supergroup_id").flatMap { account.store.supergroups[$0] }?.bool("is_forum") ?? false
            return .record(["id": .string(String(id)), "title": .string(chat.title), "joined": .bool(joined.contains(id)), "isChannel": .bool(type?.bool("is_channel") == true), "isForum": .bool(forum)])
        }
    }

    private func counts(_ ids: [Int64]) -> Value {
        var counts: [String: Value] = [:]
        for id in ids {
            let type = account.store.chats[id]?.raw.object("type")
            let group = type?.int("supergroup_id").flatMap { account.store.supergroups[$0] } ?? type?.int("basic_group_id").flatMap { account.store.basicGroups[$0] }
            if let count = group?.int("member_count"), count > 0 { counts[String(id)] = .int(Int(count)) }
        }
        return .record(LoomRecord(counts))
    }

    /// `join` answers the event's (error, folder, name, joined count).
    @discardableResult
    private func openWindow(_ mode: String, folder: Int64?, title: String, peers ids: [Int64], joined: Set<Int64> = [], chosen: [Int64]? = nil, hasLinks: Bool = false,
                            join: (([Int64]) async -> [Value])? = nil) -> Modal? {
        modals.open("folder.sharing", state: ["folder": .record([
            "mode": .string(mode), "name": .string(title), "nameSpans": .list([.record(["text": .string(title)])]), "localFilterId": folder.map { .int(Int($0)) } ?? .null,
            "hasSharedLinks": .bool(hasLinks), "defaultSelection": chosen.map { .list($0.map { .string(String($0)) }) } ?? .null, "peers": .list(peers(ids, joined: joined)),
        ])], libraries: ["folderSharing"], implement: { [weak self] libraries in
            libraries.implementSource("folderSharing.memberCounts") { _, _, emit in emit(self?.counts(ids) ?? .null); return {} }
            libraries.implementSource("folderSharing.links") { _, _, emit in
                guard let self, let folder else { emit(.list([])); return {} }
                func tell() {
                    emit(.list((self.links[folder] ?? []).map { .record(["id": .string($0.slug), "title": .string($0.name), "url": .string($0.url), "peerIds": .list($0.chats.map { .string(String($0)) }), "revoked": .bool(false)]) }))
                }
                tell()
                let id = self.observe { if $0 == folder { tell() } }
                return { [weak self] in self?.stop(id) }
            }
            func action(_ name: String, _ body: @escaping (FolderSharing, [Value], LoomCall) async -> Void) {
                libraries.implementAction("folderSharing." + name) { args, call in
                    Task { @MainActor in
                        if let self { await body(self, args, call) }
                        call.reply()
                    }
                }
            }
            func link(_ sharing: FolderSharing, _ slug: Value?) -> Link? { folder.flatMap { sharing.links[$0] }?.first { $0.slug == slug?.text } }
            action("join") { _, args, call in
                if let join, args.count == 2 { call.send(args[0].text, await join((args[1].asList ?? []).compactMap { Int64($0.text) })) }
            }
            action("remove") { sharing, args, _ in
                if let folder { sharing.service.delete(folder, leaving: (args.first?.asList ?? []).compactMap { Int64($0.text) }) }
            }
            action("createLink") { sharing, args, call in
                guard let folder, let event = args.first?.text else { return }
                let made = await sharing.create(folder)
                call.send(event, [.string(made.error), made.link.map { .string($0.slug) } ?? .null])
            }
            action("openLink") { sharing, args, _ in if let folder { await sharing.open(link(sharing, args.first), of: folder) } }
            action("deleteLink") { sharing, args, call in
                guard let folder, args.count == 2, let link = link(sharing, args[0]) else { return }
                call.send(args[1].text, [.bool(await sharing.delete(link, of: folder))])
            }
            action("copyLink") { sharing, args, _ in if let link = link(sharing, args.first) { sharing.onCopy?(link.url) } }
            action("showLimit") { sharing, args, _ in sharing.showLimit(args.first?.text ?? "") }
            action("notify") { sharing, args, _ in if args.count == 2 { sharing.modals.toast(args[1].text, title: args[0].text) } }
            action("showFolder") { sharing, args, _ in if let id = args.first?.asInt { sharing.onShowFolder?(Int64(id)) } }
            action("dismissUpdates") { sharing, _, _ in
                if let folder { _ = try? await sharing.request("processChatFolderNewChats", ["chat_folder_id": folder, "added_chat_ids": [Int64]()]) }
                sharing.onDismissUpdates?()
            }
        }) { _ in }
    }

    /// The folder's menu ▸ Share: its links.
    @MainActor public func share(_ folder: Int64) async {
        await load(folder)
        openWindow("links", folder: folder, title: title(folder), peers: [])
    }

    private func title(_ folder: Int64) -> String { account.store.folders.first { $0.id == folder }?.title ?? "" }
    func info(_ folder: Int64) -> TDObject? { account.store.latest["updateChatFolders"]?.objects("chat_folders").first { $0.int("id") == folder } }

    /// Deletes a shared folder: asks which of its chats to leave too.
    @MainActor public func remove(_ folder: Int64) async {
        let leave = ChatSearch.ids((try? await request("getChatFolderChatsToLeave", ["chat_folder_id": folder]))?["chat_ids"])
        let hasLinks = info(folder)?.bool("has_my_invite_links") ?? false
        let rules = await service.folder(folder)
        let chats = ((rules?.pinned ?? []) + (rules?.included ?? [])).filter { account.store.chats[$0]?.userId == nil }
        guard !leave.isEmpty else {
            let sure = hasLinks ? await modals.confirm(title: strings("SharedFolder.Confirm.Delete"), text: strings("SharedFolder.Confirm.Delete.Text"), destructive: true)
                : await modals.confirm(title: strings("ChatList.Filter.Confirm.Remove.Header"), text: strings("ChatList.Filter.Confirm.Remove.Text"), ok: strings("ChatList.Filter.Confirm.Remove.OK"), destructive: true)
            if sure { service.delete(folder) }
            return
        }
        openWindow("remove", folder: folder, title: title(folder), peers: chats, chosen: leave, hasLinks: hasLinks)
    }

    /// New chats of a joined folder (the chat list's banner): join some of them or none; `done` once TDLib has taken the answer.
    @MainActor func offer(_ folder: Int64, _ chats: [Int64], done: @escaping () -> Void) {
        openWindow("updates", folder: folder, title: title(folder), peers: chats) { [weak self] chosen in
            guard let self else { return [.string("cancelled")] }
            do {
                _ = try await self.request("processChatFolderNewChats", ["chat_folder_id": folder, "added_chat_ids": chosen])
                done()
                return [.string(""), .int(Int(folder)), .string(self.title(folder)), .int(chosen.count)]
            } catch { return [.string(Self.problem(error)), .null, .string(self.title(folder)), .int(0)] }
        }
        onDismissUpdates = done
    }

    /// t.me/addlist/…: the folder's chats to join. false: the link does not work.
    @MainActor public func join(_ url: String) async -> Bool {
        guard let info = try? await request("checkChatFolderInviteLink", ["invite_link": url]) else { return false }
        let missing = ChatSearch.ids(info["missing_chat_ids"]), added = ChatSearch.ids(info["added_chat_ids"])
        let folder = info.object("chat_folder_info"), id = folder?.int("id").flatMap { $0 == 0 ? nil : $0 }
        let name = folder?.object("name")?.object("text")?.string("text") ?? ""
        openWindow("join", folder: id, title: name, peers: missing + added, joined: Set(id == nil ? [] : added)) { [weak self] chosen in
            guard let self else { return [.string("cancelled")] }
            let joining = chosen.filter { !added.contains($0) }
            do {
                _ = try await self.request("addChatFolderByInviteLink", ["invite_link": url, "chat_ids": id == nil ? chosen : joining])
                // The new folder's number comes with updateChatFolders.
                var made = id
                for _ in 0..<40 where made == nil {
                    made = self.account.store.folders.last { $0.title == name }?.id
                    if made == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
                }
                return [.string(""), made.map { .int(Int($0)) } ?? .null, .string(name), .int(joining.count)]
            } catch { return [.string(Self.problem(error)), .null, .string(name), .int(0)] }
        }
        return true
    }
}
