import AlkuCore
import Foundation
import TDClient

/// The chats a picker can list: titles, search and who may be written to, shared by the forward picker (ChatShare),
/// the folder editor's picker (FolderPicker) and the peer picker (PeerPicker).
public struct PeerList {
    let store: Store
    let strings: Strings

    public init(store: Store, strings: Strings) {
        self.store = store
        self.strings = strings
    }

    /// A chat's title; "Saved Messages" for the user's own.
    public func title(_ chat: ChatSummary) -> String {
        chat.id == store.myId ? strings("Peer.SavedMessages", fallback: "Saved Messages") : chat.title
    }

    /// Whether a title answers a search ("" finds everything).
    public static func matches(_ title: String, _ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return needle.isEmpty || title.lowercased().contains(needle)
    }

    /// The known chats of `lists` in their order, each once, that match `query` and `allowed`; `first` ids lead.
    public func chats(in lists: [ChatListKind] = [.main, .archive], first: [Int64] = [], last: [Int64] = [], query: String = "",
                      where allowed: (ChatSummary) -> Bool = { _ in true }) -> [ChatSummary] {
        var seen = Set<Int64>()
        return (first + lists.flatMap { store.list($0) } + last).compactMap { id in
            guard seen.insert(id).inserted, let chat = store.chats[id], allowed(chat), Self.matches(title(chat), query) else { return nil }
            return chat
        }
    }

    /// Whether the user can post in a chat.
    public func canPost(_ chat: ChatSummary) -> Bool {
        let type = chat.raw.object("type")
        // As ChatPaneLibrary.canSend: what the chat lets its members do.
        let membersCanSend = chat.raw.object("permissions").map { $0.fields["can_send_basic_messages"] as? Bool != false } ?? true
        switch type?.type {
        case "chatTypePrivate", "chatTypeSecret":
            return true
        case "chatTypeBasicGroup":
            return membersCanSend
        case "chatTypeSupergroup":
            let status = store.supergroups[type?.int("supergroup_id") ?? 0]?.object("status")
            switch status?.type {
            case "chatMemberStatusLeft", "chatMemberStatusBanned": return false
            case "chatMemberStatusCreator": return true
            case "chatMemberStatusAdministrator":
                return type?.bool("is_channel") != true || status?.object("rights")?.bool("can_post_messages") == true
            default:
                return type?.bool("is_channel") != true && membersCanSend
            }
        default:
            return false
        }
    }
}
