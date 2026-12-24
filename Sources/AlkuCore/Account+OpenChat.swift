import Foundation
import TDClient

extension Account {
    /// A chat that has not come with the lists: TDLib's copy (getChat), else one made from its group, channel or user when
    /// TDLib knows those. Reads only: nobody is told, nothing is joined.
    @MainActor public func loadChat(_ id: Int64) async -> ChatSummary? {
        if let known = store.chats[id] { return known }
        for request in [TDObject("getChat", ["chat_id": id]), Self.chatRequest(id)] {
            guard let chat = try? await client.request(request), chat.type == "chat" else { continue }
            if store.chats[id] == nil { store.apply(TDObject("updateNewChat", ["chat": chat.fields])) }
            return store.chats[id]
        }
        return nil
    }

    /// Chat ids by kind: a user's own, a basic group's with a minus, a supergroup's or channel's after -100.
    static func chatRequest(_ id: Int64) -> TDObject {
        if id > 0 { return TDObject("createPrivateChat", ["user_id": id, "force": false]) }
        if id > -1_000_000_000_000 { return TDObject("createBasicGroupChat", ["basic_group_id": -id, "force": false]) }
        return TDObject("createSupergroupChat", ["supergroup_id": -id - 1_000_000_000_000, "force": false])
    }
}
