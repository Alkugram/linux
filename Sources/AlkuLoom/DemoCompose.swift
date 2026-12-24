import AlkuCore
import Foundation
import TDClient

/// Demo mode's answers about making groups and channels and about the contact list: the new chat appears in the list
/// through the updates TDLib would send.
final class DemoCompose {
    let account: Account
    let server: FakeTDServer
    private var contacts: [Int64] = [2001, 2002, 2003, 2004]
    private var next: Int64 = 5001
    /// Public links nobody can take in the demo.
    static let taken: Set<String> = ["durov", "telegram", "loomnews"]

    init(account: Account, server: FakeTDServer) {
        self.account = account
        self.server = server
        server.on("getDefaultMessageAutoDeleteTime") { _ in TDObject("messageAutoDeleteTime", ["time": 0]) }
        server.on("checkChatUsername") { request in
            TDObject(Self.taken.contains(request.string("username") ?? "") ? "checkChatUsernameResultUsernameOccupied" : "checkChatUsernameResultOk")
        }
        server.on("createNewBasicGroupChat") { [unowned self] request in
            let id = make(title: request.string("title") ?? "", type: ["@type": "chatTypeBasicGroup", "basic_group_id": next], content: ["@type": "messageBasicGroupChatCreate", "title": request.string("title") ?? ""],
                          group: TDObject("updateBasicGroup", ["basic_group": ["@type": "basicGroup", "id": next, "member_count": request.ids("user_ids").count + 1, "status": ["@type": "chatMemberStatusCreator", "is_member": true] as [String: Any]] as [String: Any]]))
            return TDObject("createdBasicGroupChat", ["chat_id": id, "failed_to_add_members": ["@type": "failedToAddMembers", "failed_to_add_members": [Any]()] as [String: Any]])
        }
        server.on("createNewSupergroupChat") { [unowned self] request in
            let channel = request.bool("is_channel"), title = request.string("title") ?? ""
            let id = make(title: title, type: ["@type": "chatTypeSupergroup", "supergroup_id": next, "is_channel": channel], content: ["@type": "messageSupergroupChatCreate", "title": title],
                          group: TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": next, "is_channel": channel, "member_count": 1,
                                                                             "status": ["@type": "chatMemberStatusCreator", "is_member": true] as [String: Any]] as [String: Any]]))
            return account.store.chats[id]?.raw ?? TDObject("chat", ["id": id])
        }
        server.on("addChatMembers") { _ in TDObject("failedToAddMembers", ["failed_to_add_members": [Any]()]) }
        server.on("setChatPhoto") { [unowned self] request in
            guard let path = request.object("photo")?.object("photo")?.string("path"), let id = request.int("chat_id") else { return TDObject("ok") }
            let file: [String: Any] = ["@type": "file", "id": 34_000 + id % 1000, "local": ["@type": "localFile", "is_downloading_completed": true, "path": path] as [String: Any]]
            server.push(TDObject("updateChatPhoto", ["chat_id": id, "photo": ["@type": "chatPhotoInfo", "small": file, "big": file] as [String: Any]]))
            return TDObject("ok")
        }
        // Contacts.
        server.on("getContacts") { [unowned self] _ in TDObject("users", ["total_count": contacts.count, "user_ids": contacts]) }
        server.on("searchContacts") { [unowned self] request in
            let query = request.string("query") ?? ""
            let found = contacts.filter { query.isEmpty || account.store.users[$0]?.name.localizedCaseInsensitiveContains(query) == true }
            return TDObject("users", ["total_count": found.count, "user_ids": found])
        }
        server.on("addContact") { [unowned self] request in
            guard let id = request.int("user_id") else { return TDObject("ok") }
            change(id, contact: true, request.object("contact"))
            return TDObject("ok")
        }
        server.on("importContacts") { [unowned self] request in
            let contact = request.objects("contacts").first
            // Numbers ending in 0 have no Telegram in the demo.
            guard contact?.string("phone_number")?.hasSuffix("0") == false else { return TDObject("importedContacts", ["user_ids": [0], "importer_count": [1]]) }
            next += 1
            let id = 2900 + next
            server.push(TDObject("updateUser", ["user": ["@type": "user", "id": id, "first_name": contact?.string("first_name") ?? "", "last_name": contact?.string("last_name") ?? "",
                                                         "phone_number": contact?.string("phone_number") ?? "", "is_contact": true,
                                                         "status": ["@type": "userStatusRecently"], "type": ["@type": "userTypeRegular"]] as [String: Any]]))
            contacts.append(id)
            return TDObject("importedContacts", ["user_ids": [id], "importer_count": [0]])
        }
        server.on("removeContacts") { [unowned self] request in
            for id in request.ids("user_ids") { change(id, contact: false, nil) }
            return TDObject("ok")
        }
        // A stranger's bar, joining, leaving.
        func bar(_ id: Int64, _ type: String?) {
            var fields: [String: Any] = ["chat_id": id]
            if let type { fields["action_bar"] = ["@type": type] }
            server.push(TDObject("updateChatActionBar", fields))
        }
        // Once the invented chats are in.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { bar(2005, "chatActionBarReportAddBlock"); bar(2003, "chatActionBarSharePhoneNumber")
            server.push(TDObject("updateChatActionBar", ["chat_id": 2002, "action_bar": ["@type": "chatActionBarJoinRequest", "title": "Night Builds", "is_channel": false, "request_date": Int(Date().timeIntervalSince1970) - 7200] as [String: Any]]))
        }
        server.on("getInactiveSupergroupChats") { _ in TDObject("chats", ["total_count": 3, "chat_ids": [4001, 3001, 4005]]) }
        server.on("removeChatActionBar") { request in bar(request.int("chat_id") ?? 0, nil); return TDObject("ok") }
        server.on("sharePhoneNumber") { request in bar(request.int("user_id") ?? 0, nil); return TDObject("ok") }
        server.on("reportChat") { _ in TDObject("reportChatResultOk") }
        for type in ["leaveChat", "deleteChatHistory"] {
            server.on(type) { request in
                server.push(TDObject("updateChatPosition", ["chat_id": request.int("chat_id") ?? 0, "position": ["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": "0", "is_pinned": false] as [String: Any]]))
                return TDObject("ok")
            }
        }
        server.on("joinChat") { [unowned self] request in
            // The third similar channel approves its members.
            let id = request.int("chat_id") ?? 0
            if id == 4103 { return TDObject("chatJoinResultRequestSent") }
            guard let type = account.store.chats[id]?.raw.object("type"), let group = type.int("supergroup_id") else { return TDObject("ok") }
            var fields = account.store.supergroups[group]?.fields ?? ["@type": "supergroup", "id": group, "is_channel": type.bool("is_channel")]
            fields["status"] = ["@type": "chatMemberStatusMember"]
            server.push(TDObject("updateSupergroup", ["supergroup": fields]))
            server.push(TDObject("updateChatPosition", ["chat_id": id, "position": ["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": String(Int64(Date().timeIntervalSince1970) << 32), "is_pinned": false] as [String: Any]]))
            return TDObject("chatJoinResultSuccess", ["chat_id": id])
        }
        server.on("createPrivateChat") { [unowned self] request in
            let id = request.int("user_id") ?? 0
            if let chat = account.store.chats[id] { return chat.raw }
            let chat: [String: Any] = ["@type": "chat", "id": id, "title": account.store.users[id]?.name ?? "", "type": ["@type": "chatTypePrivate", "user_id": id] as [String: Any]]
            server.push(TDObject("updateNewChat", ["chat": chat]))
            return TDObject(chat)
        }
    }

    private func change(_ id: Int64, contact: Bool, _ names: TDObject?) {
        guard var user = account.store.users[id]?.raw.fields else { return }
        user["is_contact"] = contact
        if let names {
            user["first_name"] = names.string("first_name") ?? ""
            user["last_name"] = names.string("last_name") ?? ""
        }
        contacts.removeAll { $0 == id }
        if contact { server.push(TDObject("updateChatActionBar", ["chat_id": id])) }
        if contact { contacts.append(id) }
        server.push(TDObject("updateUser", ["user": user]))
        guard account.store.chats[id] != nil, let names else { return }
        server.push(TDObject("updateChatTitle", ["chat_id": id, "title": [names.string("first_name") ?? "", names.string("last_name") ?? ""].filter { !$0.isEmpty }.joined(separator: " ")]))
    }

    private func make(title: String, type: [String: Any], content: [String: Any], group: TDObject) -> Int64 {
        let id = -next, now = Int(Date().timeIntervalSince1970)
        next += 1
        server.push(group)
        server.push(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": id, "title": title, "type": type,
                                                        "permissions": ["@type": "chatPermissions", "can_send_basic_messages": true] as [String: Any]] as [String: Any]]))
        let message: [String: Any] = ["@type": "message", "id": 910_000 + next, "chat_id": id, "date": now, "is_outgoing": true, "sender_id": Account.sender(account.store.myId ?? 0), "content": content]
        server.push(TDObject("updateNewMessage", ["message": message]))
        server.push(TDObject("updateChatLastMessage", ["chat_id": id, "last_message": message,
                                                      "positions": [["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": String(Int64(now) << 32), "is_pinned": false] as [String: Any]]]))
        return id
    }
}
