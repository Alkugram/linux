import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The `folderEditor` library behind Telegram for macOS's folder editor (settings.folders.folder.loom; the Mac's
/// ChatListFilterLoomLibrary): one folder's draft — its name, icon, included and excluded chats and chat types —
/// saved with createChatFolder / editChatFolder through `ChatFolderService` (nothing is sent in demo mode).
/// The invite links are FolderSharing's.
public final class FolderEditorLibrary {
    let account: Account
    let strings: Strings
    let service: ChatFolderService
    /// The links' windows, set by the host.
    public var sharing: FolderSharing? {
        didSet { _ = sharing?.observe { [weak self] in if $0 == self?.folderId { self?.publish() } } }
    }
    /// The tags' colours by number, as "#rrggbb".
    public var tagColors: () -> [String] = { [] }
    public var onTagsPremium: (() -> Void)?
    private var creatingLink = false, linkSaving: String?
    /// The folder being edited (nil: a new one).
    public private(set) var folderId: Int64?
    public private(set) var draft = ChatFolderRules(title: "")
    private var original = ChatFolderRules(title: "")
    private var ready = false
    private var titleRevision = 0
    private var emitters: [UUID: (Value) -> Void] = [:]

    /// The include or exclude picker should open with the draft's current choice.
    public var onPick: ((_ include: Bool) -> Void)?
    /// The icon picker should open (its anchor's id in the page).
    public var onPickIcon: ((String) -> Void)?
    /// A chat row was clicked (the Mac opens the chat's profile).
    public var onOpenPeer: ((Int64) -> Void)?
    public var log: (String) -> Void = { FileHandle.standardError.write(Data("alkugram: \($0)\n".utf8)) }

    public init(account: Account, strings: Strings, service: ChatFolderService) {
        self.account = account
        self.strings = strings
        self.service = service
    }

    /// The icons the picker offers, as TDLib names them (`chatFolderIcon.name`), in the Mac's picker order.
    public static let icons = ["Private", "Groups", "Channels", "Bots", "Unread", "Unmuted", "Custom", "Cat", "Book", "Money", "Game",
                               "Home", "Light", "Like", "Love", "Note", "Palette", "Travel", "Sport", "Favorite", "Study", "Airplane",
                               "Work", "Party", "Mask", "All"]

    /// The categories by the names the page uses, with their bit (included types) or rule (exclusions).
    static let includeCategories: [(name: String, bit: Int)] = [("contacts", 1), ("nonContacts", 2), ("groups", 4), ("channels", 8), ("bots", 16)]
    static let excludeCategories = ["excludeMuted", "excludeRead", "excludeArchived"]

    /// The image of a category row (`peer:cat.<name>`): the sidebar glyph for its kind.
    public static func categoryAsset(_ name: String) -> String {
        switch name {
        case "contacts": return "Personal"
        case "nonContacts": return "Lock"
        case "groups": return "Group"
        case "channels": return "Channel"
        case "bots": return "Bot"
        case "excludeMuted": return "Unmuted"
        case "excludeRead": return "Read"
        default: return "Folder"
        }
    }

    // MARK: - Opening

    /// Starts editing folder `id` (nil: a new folder). Reads the folder first on a real account.
    public func begin(_ id: Int64?) {
        folderId = id
        ready = false
        creatingLink = false
        linkSaving = nil
        nameEdited = false
        if let id, let sharing { Task { @MainActor in await sharing.load(id) } }
        titleRevision += 1
        if let id {
            publish()
            Task { @MainActor [weak self] in
                guard let self else { return }
                let rules = await self.service.folder(id) ?? ChatFolderRules(title: "")
                guard self.folderId == id else { return }
                self.draft = rules
                self.original = rules
                self.ready = true
                self.titleRevision += 1
                self.publish()
            }
        } else {
            draft = ChatFolderRules(title: "")
            original = draft
            ready = true
            publish()
        }
    }

    public var changed: Bool { draft != original }

    // MARK: - The draft

    public func setIncluded(chats: [Int64], categories: Int) {
        draft.included = chats.filter { !draft.pinned.contains($0) }
        draft.pinned = draft.pinned.filter { chats.contains($0) }
        draft.excluded.removeAll { chats.contains($0) }
        draft.categories = categories
        autoTitle()
        publish()
    }

    public func setExcluded(chats: [Int64], muted: Bool, read: Bool, archived: Bool) {
        draft.excluded = chats
        draft.included.removeAll { chats.contains($0) }
        draft.pinned.removeAll { chats.contains($0) }
        draft.excludeMuted = muted
        draft.excludeRead = read
        draft.excludeArchived = archived
        publish()
    }

    public func setTitle(_ title: String) {
        draft.title = title
        nameEdited = true
        publish()
    }

    public func setIcon(_ name: String) {
        draft.icon = name
        publish()
    }

    /// A new folder without a name takes the name of its only chat type (ChatListFilterController's auto title).
    private var nameEdited = false
    func autoTitle() {
        guard folderId == nil, !nameEdited, draft.included.isEmpty, draft.pinned.isEmpty else { return }
        let names: [Int: (String, String)] = [1: ("ChatList.Filter.Contacts", "Contacts"), 2: ("ChatList.Filter.NonContacts", "Non-Contacts"),
                                              4: ("ChatList.Filter.Groups", "Groups"), 8: ("ChatList.Filter.Channels", "Channels"), 16: ("ChatList.Filter.Bots", "Bots")]
        guard let name = names[draft.categories] else { return }
        draft.title = strings(name.0, fallback: name.1)
        titleRevision += 1
    }

    func removeInclude(_ id: String) {
        if let category = Self.includeCategories.first(where: { "cat." + $0.name == id }) {
            draft.categories &= ~category.bit
        } else if let chat = Int64(id) {
            draft.included.removeAll { $0 == chat }
            draft.pinned.removeAll { $0 == chat }
        }
        publish()
    }

    func removeExclude(_ id: String) {
        switch id {
        case "cat.excludeMuted": draft.excludeMuted = false
        case "cat.excludeRead": draft.excludeRead = false
        case "cat.excludeArchived": draft.excludeArchived = false
        default: if let chat = Int64(id) { draft.excluded.removeAll { $0 == chat } }
        }
        publish()
    }

    func setColor(_ number: Int) {
        draft.colorId = number
        publish()
    }

    /// Saves the draft (the page checked the name and the chats first).
    func save(reply: @escaping (String) -> Void) {
        guard changed || folderId == nil else { return reply("ok") }
        let rules = draft, id = folderId
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let saved = try await self.service.save(rules, id: id)
                self.folderId = saved
                self.original = rules
                reply("ok")
            } catch {
                self.log("folder editor save: \(error)")
                reply("error")
            }
        }
    }

    // MARK: - Links

    /// Links are of the saved folder: a changed or new one is saved first. nil: it could not be.
    @MainActor private func savedFolder() async -> Int64? {
        if changed || folderId == nil {
            let rules = draft
            guard let id = try? await service.save(rules, id: folderId) else { return nil }
            folderId = id
            original = rules
        }
        return folderId
    }

    @MainActor func createLink() async -> String {
        guard let sharing, !creatingLink else { return "" }
        creatingLink = true
        publish()
        defer { creatingLink = false; publish() }
        guard let id = await savedFolder() else { return "generic" }
        let made = await sharing.create(id)
        switch made.error {
        case "": break
        case "generic": return "generic"
        case "someUserTooManyChannels": return "someUserTooMany"
        default: sharing.showLimit(made.error); return ""
        }
        if made.link != nil {
            service.demoShared(id)
            // TDLib marks the folder as shared; exclusions and chat types are then not for it.
            if folderId == id { draft.isShareable = true; original.isShareable = true }
        }
        await sharing.open(made.link, of: id)
        return ""
    }

    @MainActor func openLink(_ url: String) async -> String {
        guard let sharing, let link = folderId.flatMap({ sharing.links[$0] })?.first(where: { $0.url == url }) else { return "generic" }
        linkSaving = url
        publish()
        let id = await savedFolder()
        linkSaving = nil
        publish()
        guard let id else { return "generic" }
        await sharing.open(link, of: id)
        return ""
    }

    // MARK: - The page's state

    func peerRecord(_ chatId: Int64) -> Value? {
        guard let chat = account.store.chats[chatId] else { return nil }
        let title = chatId == account.store.myId ? strings("Peer.SavedMessages", fallback: "Saved Messages") : chat.title
        return .record(["id": .string(String(chatId)), "title": .string(title), "categoryName": .null])
    }

    func category(_ name: String, _ on: Bool) -> Value {
        on ? .record(["id": .string("cat." + name), "title": .string(""), "categoryName": .string(name)]) : .null
    }

    func state() -> Value {
        let store = account.store
        let premium = store.myId.flatMap { store.users[$0]?.isPremium } ?? false
        var categories: [String: Value] = [:]
        for (name, bit) in Self.includeCategories { categories[name] = category(name, draft.categories & bit != 0) }
        categories["excludeMuted"] = category("excludeMuted", draft.excludeMuted)
        categories["excludeRead"] = category("excludeRead", draft.excludeRead)
        categories["excludeArchived"] = category("excludeArchived", draft.excludeArchived)
        let iconAsset = FolderSidebarLibrary.asset(draft.icon.isEmpty ? (folderId == nil ? "Custom" : account.store.folders.first { $0.id == folderId }?.icon ?? "Custom") : draft.icon)
        return .record([
            "ready": .bool(ready), "isNew": .bool(folderId == nil), "isAllChats": .bool(false), "changed": .bool(changed),
            "isPremium": .bool(premium), "isShared": .bool(draft.isShareable),
            "categoryMask": .int(draft.categories), "allCategoryMask": .int(31), "categoryPeers": .record(categories),
            "includePeerCount": .int(draft.included.count + draft.pinned.count),
            "excludePeerIds": .list(draft.excluded.map { .string(String($0)) }),
            "defaultLimit": .int(service.chatLimit), "premiumLimit": .int(max(service.chatLimit, 200)),
            "title": .string(draft.title), "titleEntities": .list([]), "titleSpans": .list([.record(["text": .string(draft.title)])]),
            "titleRevision": .int(titleRevision), "nameAnimation": .bool(draft.animateEmoji),
            "icon": .string("icon.sidebar." + iconAsset),
            "includePeers": .list((draft.pinned + draft.included).compactMap(peerRecord)),
            "excludePeers": .list(draft.excluded.compactMap(peerRecord)),
            "color": draft.colorId < 0 ? .null : .int(draft.colorId),
            "colors": .list(tagColors().enumerated().map { index, hex in
                .record(["index": .int(index), "hex": .string(hex), "fill": .string("settings:fill:\(hex.dropFirst())"), "ring": .string("settings:ring:\(hex.dropFirst())")])
            }),
            "inviteLinks": folderId == nil || sharing == nil ? .list([]) : folderId.flatMap { sharing?.links[$0] }.map { links in
                .list(links.map { .record(["url": .string($0.url), "title": .string($0.name), "chatCount": .int($0.chats.count), "revoked": .bool(false)]) })
            } ?? .null,
            "creatingLink": .bool(creatingLink), "linkSaving": linkSaving.map(Value.string) ?? .null,
        ])
    }

    func publish() {
        let value = state()
        for emit in emitters.values { emit(value) }
    }

    // MARK: - Library

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("folderEditor.state") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.emitters[id] = emit
            emit(self.state())
            return { [weak self] in self?.emitters.removeValue(forKey: id) }
        }
        func action(_ name: String, _ body: @escaping ([Value], LoomCall) -> Void) {
            libraries.implementAction("folderEditor." + name) { args, call in
                body(args, call)
                call.reply()
            }
        }
        action("setTitle") { [weak self] args, _ in self?.setTitle(args.first?.text ?? "") }
        action("toggleNameAnimation") { [weak self] _, _ in
            guard let self else { return }
            self.draft.animateEmoji.toggle()
            self.publish()
        }
        action("pickIcon") { [weak self] args, _ in self?.onPickIcon?(args.first?.text ?? "folderIcon") }
        action("addInclude") { [weak self] _, _ in self?.onPick?(true) }
        action("addExclude") { [weak self] _, _ in self?.onPick?(false) }
        action("removeInclude") { [weak self] args, _ in self?.removeInclude(args.first?.text ?? "") }
        action("removeExclude") { [weak self] args, _ in self?.removeExclude(args.first?.text ?? "") }
        action("openPeer") { [weak self] args, _ in if let id = args.first.flatMap({ Int64($0.text) }) { self?.onOpenPeer?(id) } }
        action("setColor") { [weak self] args, _ in
            self?.setColor(args.first?.asInt ?? -1)
        }
        action("showFolderTagsPremium") { [weak self] _, _ in self?.onTagsPremium?() }
        func link(_ name: String, _ body: @escaping (FolderEditorLibrary, [Value]) async -> Value?) {
            libraries.implementAction("folderEditor." + name) { [weak self] args, call in
                Task { @MainActor in
                    if let self, let event = args.first?.text, let answer = await body(self, args) { call.send(event, [answer]) }
                    call.reply()
                }
            }
        }
        link("createInviteLink") { editor, _ in .string(await editor.createLink()) }
        link("openInviteLink") { editor, args in .string(await editor.openLink(args.last?.text ?? "")) }
        link("deleteLink") { editor, args in
            guard let sharing = editor.sharing, let id = editor.folderId, let link = sharing.links[id]?.first(where: { $0.url == args.last?.text }) else { return .bool(false) }
            return .bool(await sharing.delete(link, of: id))
        }
        action("copyLink") { [weak self] args, _ in self?.sharing?.onCopy?(args.first?.text ?? "") }
        action("save") { [weak self] args, call in
            let event = args.first?.text ?? "saved"
            self?.save { status in call.send(event, [.string(status)]) }
        }
    }
}
