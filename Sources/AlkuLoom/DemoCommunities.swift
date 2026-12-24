import AlkuCore
import Foundation
import TDClient

/// Demo mode's community (Loom People): the forum it belongs to, a group and a channel, and one chat waiting to be added.
extension DemoTopics {
    func installCommunity() {
        let server = demo.server, id: Int64 = 1
        var name = "Loom People", collapsed = false, open = false, gone = false, admins: [Int64: [String: Any]] = [2003: ["can_manage_community": true, "can_change_info": true, "can_edit_chat_list": true]], banned: [Int64] = [7061], chats: [(id: Int64, hidden: Bool)] = [(3005, false), (3001, false), (4001, true)], asked: [Int64] = [3003]
        func tell() {
            server.push(TDObject("updateCommunity", ["community": ["@type": "community", "id": id, "have_access": true, "name": name, "date": now - 86_400,
                "status": ["@type": gone ? "communityMemberStatusLeft" : "communityMemberStatusCreator"], "permissions": ["@type": "communityPermissions", "can_edit_chat_list": open], "are_chats_collapsed": collapsed] as [String: Any]]))
        }
        func full() -> TDObject {
            TDObject("communityFullInfo", ["administrator_count": admins.count + 1, "banned_count": banned.count, "add_chat_request_count": asked.count,
                                           "chats": chats.map { ["@type": "communityChat", "chat_id": $0.id, "can_view_history": true, "is_hidden": $0.hidden] as [String: Any] }])
        }
        func add(_ chat: Int64, _ hidden: Bool) {
            chats.removeAll { $0.id == chat }
            chats.append((chat, hidden))
        }
        let ok = TDObject("ok")
        // On top of what the administration demo tells about the same chats.
        let before = server.answer("getSupergroupFullInfo")
        server.on("getSupergroupFullInfo") { request in
            let known = before?(request), isKnown = known?.type == "supergroupFullInfo"
            switch request.int("supergroup_id") {
            case 2:
                var info = isKnown ? known! : TDObject("supergroupFullInfo")
                info.fields["direct_messages_chat_id"] = Self.direct
                return info
            case 5: return TDObject("supergroupFullInfo", ["community_id": id])
            default: return isKnown ? known! : Self.notFound
            }
        }
        server.on("getJoinedCommunities") { _ in tell(); return TDObject("communities", ["community_ids": gone ? [] : [id]]) }
        server.on("getCommunityFullInfo") { _ in tell(); return full() }
        server.on("toggleCommunityAreChatsCollapsed") { collapsed = $0.bool("are_chats_collapsed"); tell(); return ok }
        server.on("setCommunityName") { name = $0.string("name") ?? name; tell(); return ok }
        server.on("addCommunityChat") { add($0.int("chat_id") ?? 0, $0.bool("is_hidden")); return ok }
        server.on("removeCommunityChat") { request in chats.removeAll { $0.id == request.int("chat_id") }; return ok }
        server.on("getCommunityAddChatRequests") { [now] _ in
            TDObject("communityAddChatRequests", ["total_count": asked.count, "next_offset": "",
                "requests": asked.map { ["@type": "communityAddChatRequest", "chat_id": $0, "is_hidden": false, "sender_user_id": 2003, "date": now - 600] as [String: Any] }])
        }
        server.on("processCommunityAddChatRequest") { request in
            if request.bool("approve") { add(request.int("chat_id") ?? 0, false) }
            asked.removeAll { $0 == request.int("chat_id") }
            return ok
        }
        server.on("processCommunityAddChatRequests") { request in
            if request.bool("approve") { asked.forEach { add($0, false) } }
            asked = []
            return ok
        }
        server.on("setCommunityPhoto") { _ in tell(); return ok }
        server.on("setCommunityPermissions") { open = $0.object("permissions")?.bool("can_edit_chat_list") == true; tell(); return ok }
        server.on("deleteCommunity") { _ in gone = true; chats = []; tell(); return ok }
        server.on("getCommunityAdministrators") { _ in
            TDObject("communityAdministrators", ["administrators": [["@type": "communityAdministrator", "user_id": 1000 as Int64, "status": ["@type": "communityMemberStatusCreator"]] as [String: Any]]
                + admins.keys.sorted().map { ["@type": "communityAdministrator", "user_id": $0, "status": ["@type": "communityMemberStatusAdministrator", "can_be_edited": true, "rights": admins[$0]!] as [String: Any]] }])
        }
        server.on("setCommunityMemberAdministratorRights") { request in
            let rights = request.object("rights"), user = request.int("user_id") ?? 0
            admins[user] = rights?.bool("can_manage_community") == true ? rights?.fields : nil
            tell()
            return ok
        }
        server.on("getCommunityBannedMembers") { _ in
            TDObject("communityBannedMembers", ["total_count": banned.count, "members": banned.map { ["@type": "communityBannedMember", "member_id": Account.sender($0), "banned_by_user_id": 2003 as Int64, "ban_date": 0] as [String: Any] }])
        }
        server.on("toggleCommunityMemberIsBanned") { request in
            let person = request.object("member_id")?.int("user_id") ?? 0
            banned.removeAll { $0 == person }
            if request.bool("is_banned") { banned.append(person) }
            return ok
        }
        server.on("createCommunity") { _ in TDObject("communityId", ["id": 2]) }
        DispatchQueue.main.async(execute: tell)
    }
}
