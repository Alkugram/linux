import AlkuCore
import Foundation
import LoomCore

/// The folder editor's chat picker (alkugram.folder.picker.loom), as Telegram for macOS's folder SelectPeers modal
/// works: CHAT TYPES first (for included chats: Contacts, Non-Contacts, Groups, Channels, Bots; for excluded ones:
/// Muted, Read, Archived), then CHATS (the main list, then the archive), a search over titles, and checkboxes
/// that are kept here until Done.
public final class FolderPicker {
    public let include: Bool
    public private(set) var chats: [Int64]
    public private(set) var categories: Int
    public private(set) var muted: Bool
    public private(set) var read: Bool
    public private(set) var archived: Bool
    /// How many chats may be chosen (the account's folder limit).
    public let limit: Int
    public var query = ""

    public init(include: Bool, rules: ChatFolderRules, limit: Int) {
        self.include = include
        chats = include ? rules.pinned + rules.included : rules.excluded
        categories = rules.categories
        muted = rules.excludeMuted
        read = rules.excludeRead
        archived = rules.excludeArchived
        self.limit = limit
    }

    /// The category rows' ids (`cat.<name>`), in the Mac's order.
    public var categoryNames: [String] {
        include ? FolderEditorLibrary.includeCategories.map(\.name) : FolderEditorLibrary.excludeCategories
    }

    public func isPicked(category name: String) -> Bool {
        switch name {
        case "excludeMuted": return muted
        case "excludeRead": return read
        case "excludeArchived": return archived
        default: return FolderEditorLibrary.includeCategories.first { $0.name == name }.map { categories & $0.bit != 0 } ?? false
        }
    }

    /// Ticks or unticks a row; false when the chat limit stops it.
    @discardableResult
    public func toggle(_ id: String) -> Bool {
        if id.hasPrefix("cat.") {
            let name = String(id.dropFirst(4))
            switch name {
            case "excludeMuted": muted.toggle()
            case "excludeRead": read.toggle()
            case "excludeArchived": archived.toggle()
            default: if let bit = FolderEditorLibrary.includeCategories.first(where: { $0.name == name })?.bit { categories ^= bit }
            }
            return true
        }
        guard let chat = Int64(id) else { return false }
        if let index = chats.firstIndex(of: chat) {
            chats.remove(at: index)
            return true
        }
        guard chats.count < limit else { return false }
        chats.append(chat)
        return true
    }

    /// The picker's rows for `store`: headers and rows (id, title, avatar, picked). `avatar` names a row's image by
    /// the row's id (a chat id, or `cat.<name>`).
    public func rows(store: Store, strings: Strings, avatar: (String) -> String, categoryTitle: (String) -> String) -> [Value] {
        var rows: [Value] = []
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        if needle.isEmpty {
            rows.append(.record(["kind": .string("header"), "id": .string("types"), "title": .string(strings("ChatList.Filter.Categories.Header", fallback: "CHAT TYPES")),
                                 "avatar": .string(""), "picked": .bool(false)]))
            for name in categoryNames {
                rows.append(.record(["kind": .string("row"), "id": .string("cat." + name), "title": .string(categoryTitle(name)),
                                     "avatar": .string(avatar("cat." + name)), "picked": .bool(isPicked(category: name))]))
            }
        }
        rows.append(.record(["kind": .string("header"), "id": .string("chats"), "title": .string(strings("SelectPeers.Chats", fallback: "CHATS")),
                             "avatar": .string(""), "picked": .bool(false)]))
        let peers = PeerList(store: store, strings: strings)
        for chat in peers.chats(last: chats, query: needle) {
            let id = chat.id, title = peers.title(chat)
            rows.append(.record(["kind": .string("row"), "id": .string(String(id)), "title": .string(title), "avatar": .string(avatar(String(id))),
                                 "picked": .bool(chats.contains(id))]))
        }
        return rows
    }
}
