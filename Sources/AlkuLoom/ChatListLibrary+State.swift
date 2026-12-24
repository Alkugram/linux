import AlkuCore
import Foundation
import LoomCore
import TDClient

/// What stands in a list without chats: the Mac's hatching egg or empty folder with its words, or, until the list is known, the
/// circle or the folder's picture (ChatListController's `.empty` and `.loading`).
extension ChatListLibrary {
    /// Asks for the next chats of a list; an error (404) says there are no more.
    @MainActor func loadPage(_ kind: ChatListKind) async {
        do { _ = try await account.client.request(TDObject("loadChats", ["chat_list": kind.td, "limit": 50])) } catch {
            if ended.insert(kind).inserted, kind == list, account.store.list(kind).isEmpty { setNeedsUpdate() }
        }
    }

    static func isArchive(_ row: Value) -> Bool {
        if case .record(let fields) = row { return fields["id"]?.asString == archiveKey }
        return false
    }

    func stateRow(after head: [Value]) -> Value {
        let kind = list, isLoading = loadsFromServer && !ended.contains(kind)
        if isLoading, asking != kind {
            asking = kind
            Task { @MainActor [weak self] in
                await self?.loadPage(kind)
                if self?.asking == kind { self?.asking = nil }
            }
        }
        var isFolder = false
        if case .folder = kind { isFolder = true }
        let words = isFolder ? strings("ChatList.Filter.Empty", fallback: "**No chats currently match this folder.**\n\n[Edit Folder](filter)")
            : strings("ChatList.EmptyText", fallback: "**You have no chats yet**")
        let before = head.reduce(0.0) { sum, row in
            if case .record(let fields) = row { return sum + (fields["height"]?.asDouble ?? 0) }
            return sum
        }
        return .record([
            "id": .string(isLoading ? "loading" : "empty"), "kind": .string(isLoading ? "loading" : "empty"), "next": .string(""), "height": .double(400), "heightBefore": .double(before),
            "isFolder": .bool(isFolder), "isForum": .bool(false), "isCreator": .bool(false), "compact": .bool(isCompact), "compactLayout": .bool(isCompact), "hideContent": .bool(false),
            "spokenText": .string(isCompact ? "" : words.replacingOccurrences(of: "(filter)", with: "").replacingOccurrences(of: "**", with: "").filter { $0 != "[" && $0 != "]" }),
        ])
    }
}
