import AlkuCore
import Foundation
import TDClient

/// Demo mode's answers for the administration pages: Linux Porting (3001, owned) and the demo channel (4001), with
/// members, removed and restricted people, invite links and join requests that change as the real ones would, and the
/// updates TDLib sends about it. `setRights` makes the account something less than the owner.
public final class DemoAdmin {
    let account: Account
    let server: FakeTDServer
    public private(set) var groups: [Int64: [String: Any]] = [:]
    public private(set) var full: [Int64: [String: Any]] = [:]
    public private(set) var members: [Int64: [[String: Any]]] = [:]
    public private(set) var links: [Int64: [[String: Any]]] = [:]
    public private(set) var requests: [Int64: [Int64]] = [:]
    /// The only password that gives a chat away here.
    public static let password = "demo-two-step"
    static let chats: [Int64: Int64] = [1: 3001, 2: 4001]
    private var made = 0
    /// The boost level of both chats.
    public let boostLevel: Int

    public init(account: Account, server: FakeTDServer, boostLevel: Int = 2) {
        self.account = account
        self.server = server
        self.boostLevel = boostLevel
        let me = account.store.myId ?? 1000, now = Int(Date().timeIntervalSince1970)
        for (group, chat) in Self.chats {
            let info = Demo.info(chat), isChannel = group == 2
            var fields = info.1?.fields ?? ["@type": "supergroup", "id": group]
            let name = isChannel ? "alkugram_demo" : "linux_porting_demo"
            fields["usernames"] = ["@type": "usernames", "active_usernames": [name], "disabled_usernames": [String](), "editable_username": name] as [String: Any]
            fields["status"] = ["@type": "chatMemberStatusCreator", "is_anonymous": false, "is_member": true] as [String: Any]
            fields["is_channel"] = isChannel
            fields["sign_messages"] = false
            fields["boost_level"] = boostLevel
            groups[group] = fields
            var extra = info.0?.fields ?? ["@type": "supergroupFullInfo"]
            for (key, value) in ["administrator_count": 3, "restricted_count": 2, "banned_count": 2, "can_get_members": true, "can_hide_members": true, "can_toggle_aggressive_anti_spam": !isChannel, "can_set_sticker_set": !isChannel,
                                 "can_get_statistics": true, "is_all_history_available": true, "slow_mode_delay": isChannel ? 0 : 30, "member_count": fields["member_count"] ?? 246] as [String: Any] { extra[key] = value }
            extra["invite_link"] = link(me, "https://t.me/+DemoPrimary\(group)", joined: 18, primary: true)
            if group == 2 { for key in ["has_paid_media_allowed", "can_get_revenue_statistics", "can_get_star_revenue_statistics", "can_have_sponsored_messages"] { extra[key] = true } }
            full[group] = extra
            links[group] = [link(me, "https://t.me/+DemoPrimary\(group)", joined: 18, primary: true),
                            link(me, "https://t.me/+DemoConference", name: "Conference", expires: now + 3 * 86_400 + 4000, limit: 50, joined: 12),
                            link(me, "https://t.me/+DemoApproval", name: "By request", joined: 3, request: true, pending: 4),
                            link(me, "https://t.me/+DemoOld", name: "Old forum", joined: 7, revoked: true)]
            requests[group] = [7101, 7102, 7103, 7104]
            var list: [[String: Any]] = [member(me, ["@type": "chatMemberStatusCreator", "is_member": true]),
                                         member(2002, admin(["changeInfo", "deleteMessages", "banUsers", "inviteUsers", "pinMessages", "manageCalls"]), tag: isChannel ? "" : "TDLib", by: me),
                                         member(2003, admin(["deleteMessages", "inviteUsers"], editable: false), by: 2002)]
            list += ([2001, 2005, 2006] as [Int64]).map { member($0, ["@type": "chatMemberStatusMember"]) }
            list += (7001...7040).map { member($0, ["@type": "chatMemberStatusMember"]) }
            list += [member(7051, restricted(["text", "photos", "reactions"], until: now + 6 * 86_400), by: me), member(7052, restricted([], until: 0), by: 2002),
                     member(7061, ["@type": "chatMemberStatusBanned"], by: me), member(7062, ["@type": "chatMemberStatusBanned"], by: 2002)]
            members[group] = list
        }
        for group in Self.chats.keys.sorted() { push(group) }
        install()
        installMore()
    }

    // MARK: Fields

    private func member(_ id: Int64, _ status: [String: Any], tag: String = "", by: Int64 = 0) -> [String: Any] {
        ["@type": "chatMember", "member_id": Account.sender(id), "tag": tag, "inviter_user_id": by, "joined_chat_date": Int(Date().timeIntervalSince1970) - 90_000, "status": status]
    }
    public func admin(_ rights: Set<String>, editable: Bool = true) -> [String: Any] { ["@type": "chatMemberStatusAdministrator", "can_be_edited": editable, "rights": ChatRights.td(rights: rights)] }
    private func restricted(_ allowed: Set<String>, until: Int) -> [String: Any] {
        ["@type": "chatMemberStatusRestricted", "is_member": true, "restricted_until_date": until, "permissions": ChatRights.td(permissions: allowed)]
    }
    private func link(_ creator: Int64, _ url: String, name: String = "", expires: Int = 0, limit: Int = 0, joined: Int = 0, request: Bool = false, pending: Int = 0, primary: Bool = false, revoked: Bool = false) -> [String: Any] {
        ["@type": "chatInviteLink", "invite_link": url, "name": name, "creator_user_id": creator, "date": Int(Date().timeIntervalSince1970) - 9 * 86_400, "edit_date": 0, "expiration_date": expires, "member_limit": limit,
         "member_count": joined, "pending_join_request_count": pending, "creates_join_request": request, "is_primary": primary, "is_revoked": revoked]
    }

    // MARK: Updates

    private func push(_ group: Int64) {
        guard let fields = groups[group], let info = full[group] else { return }
        account.store.apply(TDObject("updateSupergroup", ["supergroup": fields]))
        server.push(TDObject("updateSupergroup", ["supergroup": fields]))
        server.push(TDObject("updateSupergroupFullInfo", ["supergroup_id": group, "supergroup_full_info": info]))
    }
    private func pushChat(_ chat: Int64, _ type: String, _ fields: [String: Any]) { server.push(TDObject(type, fields.merging(["chat_id": chat]) { $1 })) }
    /// What the account is in a chat from now on.
    public func setStatus(_ chat: Int64, _ status: [String: Any]) {
        guard let group = Self.chats.first(where: { $0.value == chat })?.key else { return }
        groups[group]?["status"] = status
        push(group)
    }
    public func setRights(_ chat: Int64, _ rights: Set<String>) { setStatus(chat, admin(rights)) }
    public func set(_ chat: Int64, group fields: [String: Any] = [:], full info: [String: Any] = [:]) {
        guard let group = Self.chats.first(where: { $0.value == chat })?.key else { return }
        groups[group]?.merge(fields) { $1 }
        full[group]?.merge(info) { $1 }
        push(group)
    }

    // MARK: Answers

    private func group(_ request: TDObject) -> Int64 {
        if let id = request.int("supergroup_id") { return id }
        return account.store.chats[request.int("chat_id") ?? 0]?.raw.object("type")?.int("supergroup_id") ?? 0
    }
    private static func id(_ member: [String: Any]) -> Int64 { Admin.peer(TDObject(member)) }
    private static func status(_ member: [String: Any]) -> String { (member["status"] as? [String: Any])?["@type"] as? String ?? "" }
    private func name(_ id: Int64) -> String {
        if let user = account.store.users[id] { return user.name }
        let raw = DemoProfiles.member(id)
        return "\(raw["first_name"] ?? "") \(raw["last_name"] ?? "")"
    }
    private func recount(_ group: Int64) {
        let list = members[group] ?? []
        full[group]?["administrator_count"] = list.filter { ["chatMemberStatusCreator", "chatMemberStatusAdministrator"].contains(Self.status($0)) }.count
        full[group]?["banned_count"] = list.filter { Self.status($0) == "chatMemberStatusBanned" }.count
        full[group]?["restricted_count"] = list.filter { Self.status($0) == "chatMemberStatusRestricted" }.count
        push(group)
    }
    private func setStatus(_ group: Int64, _ peer: Int64, _ status: [String: Any]) {
        let type = status["@type"] as? String ?? ""
        let old = members[group]?.first { Self.id($0) == peer }
        members[group]?.removeAll { Self.id($0) == peer }
        if type != "chatMemberStatusLeft" { members[group]?.append(member(peer, status, tag: old?["tag"] as? String ?? "", by: ["chatMemberStatusMember"].contains(type) ? 0 : account.store.myId ?? 0)) }
        recount(group)
    }
    private func fails(_ message: String) -> TDObject { TDObject("error", ["code": 400, "message": message]) }

    private func install() {
        let ours: (TDObject) -> Bool = { [unowned self] in groups[group($0)] != nil }
        func on(_ type: String, _ answer: @escaping (TDObject, Int64) -> TDObject?) {
            server.on(type, when: ours) { [unowned self] in answer($0, group($0)) ?? TDObject("ok") }
        }
        on("getSupergroup") { [unowned self] _, g in TDObject(groups[g] ?? [:]) }
        on("getSupergroupFullInfo") { [unowned self] _, g in TDObject(full[g] ?? [:]) }
        on("getSupergroupMembers") { [unowned self] request, g in
            let filter = request.object("filter")?.type.replacingOccurrences(of: "supergroupMembersFilter", with: "") ?? "Recent", query = request.object("filter")?.string("query") ?? ""
            let list = (members[g] ?? []).filter { member in
                let status = Self.status(member), id = Self.id(member)
                guard query.isEmpty || name(id).localizedCaseInsensitiveContains(query) else { return false }
                switch filter {
                case "Banned": return status == "chatMemberStatusBanned"
                case "Restricted": return status == "chatMemberStatusRestricted"
                case "Administrators": return ["chatMemberStatusCreator", "chatMemberStatusAdministrator"].contains(status)
                case "Contacts": return status != "chatMemberStatusBanned" && account.store.users[id]?.raw.bool("is_contact") == true
                default: return status != "chatMemberStatusBanned"
                }
            }
            return TDObject("chatMembers", ["total_count": list.count, "members": Array(list.dropFirst(Int(request.int("offset") ?? 0)).prefix(Int(request.int("limit") ?? 100)))])
        }
        on("getChatMember") { [unowned self] request, g in
            let id = Admin.peer(request)
            return TDObject(members[g]?.first { Self.id($0) == id } ?? member(id, ["@type": "chatMemberStatusLeft"]))
        }
        on("setChatMemberStatus") { [unowned self] request, g in setStatus(g, Admin.peer(request), request.object("status")?.fields ?? [:]); return nil }
        on("banChatMember") { [unowned self] request, g in setStatus(g, Admin.peer(request), ["@type": "chatMemberStatusBanned", "banned_until_date": request.int("banned_until_date") ?? 0]); return nil }
        on("addChatMembers") { [unowned self] request, g in
            for id in request.ids("user_ids") { setStatus(g, id, ["@type": "chatMemberStatusMember"]) }
            return TDObject("failedToAddMembers", ["failed_to_add_members": [Any]()])
        }
        on("setChatMemberTag") { [unowned self] request, g in
            if let i = members[g]?.firstIndex(where: { Self.id($0) == request.int("user_id") }) { members[g]?[i]["tag"] = request.string("tag") ?? "" }
            return nil
        }
        server.on("canTransferOwnership") { _ in TDObject("canTransferOwnershipResultOk") }
        on("transferChatOwnership") { [unowned self] request, g in
            guard request.string("password") == Self.password else { return fails("PASSWORD_HASH_INVALID") }
            setStatus(g, account.store.myId ?? 0, admin(Set(AdminRightsPage.groupMask)))
            groups[g]?["status"] = admin(Set(AdminRightsPage.groupMask))
            setStatus(g, request.int("user_id") ?? 0, ["@type": "chatMemberStatusCreator", "is_member": true])
            return nil
        }

        // The chat itself.
        on("setChatTitle") { [unowned self] request, _ in pushChat(request.int("chat_id") ?? 0, "updateChatTitle", ["title": request.string("title") ?? ""]); return nil }
        on("setChatDescription") { [unowned self] request, g in full[g]?["description"] = request.string("description") ?? ""; push(g); return nil }
        on("setChatPhoto") { [unowned self] request, _ in
            var fields: [String: Any] = [:]
            if let path = request.object("photo")?.object("photo")?.string("path") {
                let file: [String: Any] = ["@type": "file", "id": 99_100, "local": ["@type": "localFile", "path": path, "is_downloading_completed": true] as [String: Any]]
                fields["photo"] = ["@type": "chatPhotoInfo", "small": file, "big": file]
            }
            pushChat(request.int("chat_id") ?? 0, "updateChatPhoto", fields)
            return nil
        }
        on("setChatPermissions") { [unowned self] request, _ in pushChat(request.int("chat_id") ?? 0, "updateChatPermissions", ["permissions": request.object("permissions")?.fields ?? [:]]); return nil }
        on("toggleChatHasProtectedContent") { [unowned self] request, _ in pushChat(request.int("chat_id") ?? 0, "updateChatHasProtectedContent", ["has_protected_content": request.bool("has_protected_content")]); return nil }
        on("setChatSlowModeDelay") { [unowned self] request, g in full[g]?["slow_mode_delay"] = request.int("slow_mode_delay") ?? 0; push(g); return nil }
        let copies: [(String, Bool, [String])] = [
            ("setSupergroupUnrestrictBoostCount", true, ["unrestrict_boost_count"]), ("toggleSupergroupHasHiddenMembers", true, ["has_hidden_members"]), ("toggleSupergroupHasAggressiveAntiSpamEnabled", true, ["has_aggressive_anti_spam_enabled"]),
            ("toggleSupergroupIsAllHistoryAvailable", true, ["is_all_history_available"]), ("toggleSupergroupSignMessages", false, ["sign_messages", "show_message_sender"]), ("toggleSupergroupJoinToSendMessages", false, ["join_to_send_messages"]),
            ("toggleSupergroupHasAutomaticTranslation", false, ["has_automatic_translation"]), ("setSupergroupMainProfileTab", true, ["main_profile_tab"]),
            ("toggleSupergroupJoinByRequest", false, ["join_by_request"]), ("toggleSupergroupIsForum", false, ["is_forum", "has_forum_tabs"]), ("setSupergroupStickerSet", true, ["sticker_set_id"]), ("setSupergroupCustomEmojiStickerSet", true, ["custom_emoji_sticker_set_id"]),
        ]
        for (type, isFull, fields) in copies {
            on(type) { [unowned self] request, g in
                for field in fields { if isFull { full[g]?[field] = request.fields[field] } else { groups[g]?[field] = request.fields[field] } }
                push(g)
                return nil
            }
        }
        on("setSupergroupUsername") { [unowned self] request, g in
            let name = request.string("username") ?? ""
            groups[g]?["usernames"] = name.isEmpty ? nil : ["@type": "usernames", "active_usernames": [name], "disabled_usernames": [String](), "editable_username": name] as [String: Any]
            push(g)
            return nil
        }
        server.on("checkCreatedPublicChatsLimit") { _ in TDObject("ok") }
        server.on("getPremiumLimit") { _ in TDObject("premiumLimit", ["default_value": 10, "premium_value": 20]) }
        server.on("getCreatedPublicChats") { _ in TDObject("chats", ["total_count": 2, "chat_ids": [3001, 4001] as [Int64]]) }

        // Links and requests.
        func url(_ request: TDObject) -> String { request.string("invite_link") ?? "" }
        on("getChatInviteLinks") { [unowned self] request, g in
            let all = (links[g] ?? []).filter { ($0["is_revoked"] as? Bool ?? false) == request.bool("is_revoked") && ($0["creator_user_id"] as? Int64) == request.int("creator_user_id") }
            let after = url(request), start = after.isEmpty ? 0 : (all.firstIndex { $0["invite_link"] as? String == after } ?? all.count - 1) + 1
            return TDObject("chatInviteLinks", ["total_count": all.count, "invite_links": Array(all.dropFirst(start).prefix(Int(request.int("limit") ?? 50)))])
        }
        on("getChatInviteLinkCounts") { [unowned self] _, g in
            TDObject("chatInviteLinkCounts", ["invite_link_counts": [["@type": "chatInviteLinkCount", "user_id": account.store.myId ?? 0, "invite_link_count": links[g]?.count ?? 0] as [String: Any],
                                                                     ["@type": "chatInviteLinkCount", "user_id": 2002, "invite_link_count": 1] as [String: Any]]])
        }
        on("getChatInviteLink") { [unowned self] request, g in TDObject(links[g]?.first { $0["invite_link"] as? String == url(request) } ?? [:]) }
        func save(_ request: TDObject, _ g: Int64) -> TDObject {
            made += 1
            let old = links[g]?.first { $0["invite_link"] as? String == url(request) }
            var new = link(account.store.myId ?? 0, old?["invite_link"] as? String ?? "https://t.me/+DemoNew\(made)", name: request.string("name") ?? "", expires: Int(request.int("expiration_date") ?? 0), limit: Int(request.int("member_limit") ?? 0),
                           joined: old?["member_count"] as? Int ?? 0, request: request.bool("creates_join_request"))
            if let price = request.object("subscription_pricing") { new["subscription_pricing"] = price.fields }
            if let i = links[g]?.firstIndex(where: { $0["invite_link"] as? String == url(request) }) { links[g]?[i] = new } else { links[g]?.insert(new, at: 1) }
            return TDObject(new)
        }
        for type in ["createChatInviteLink", "editChatInviteLink", "createChatSubscriptionInviteLink", "editChatSubscriptionInviteLink"] { on(type) { save($0, $1) } }
        on("revokeChatInviteLink") { [unowned self] request, g in
            if let i = links[g]?.firstIndex(where: { $0["invite_link"] as? String == url(request) }) { links[g]?[i]["is_revoked"] = true }
            return TDObject("chatInviteLinks", ["total_count": 0, "invite_links": [Any]()])
        }
        on("replacePrimaryChatInviteLink") { [unowned self] _, g in
            made += 1
            let new = link(account.store.myId ?? 0, "https://t.me/+DemoPrimaryNew\(made)", primary: true)
            links[g]?[0] = new
            full[g]?["invite_link"] = new
            push(g)
            return TDObject(new)
        }
        on("deleteRevokedChatInviteLink") { [unowned self] request, g in links[g]?.removeAll { $0["invite_link"] as? String == url(request) }; return nil }
        on("deleteAllRevokedChatInviteLinks") { [unowned self] _, g in links[g]?.removeAll { $0["is_revoked"] as? Bool == true }; return nil }
        on("getChatInviteLinkMembers") { request, _ in
            let all: [Int64] = Array(7001...7012), after = request.object("offset_member")?.int("user_id"), start = after.flatMap { all.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            return TDObject("chatInviteLinkMembers", ["total_count": all.count, "members": all.dropFirst(start).prefix(Int(request.int("limit") ?? 50)).map { ["@type": "chatInviteLinkMember", "user_id": $0, "joined_chat_date": Int(Date().timeIntervalSince1970) - Int($0 - 7000) * 40_000] as [String: Any] }])
        }
        on("getChatJoinRequests") { [unowned self] request, g in
            let query = request.string("query") ?? "", all = (requests[g] ?? []).filter { query.isEmpty || name($0).localizedCaseInsensitiveContains(query) }
            let after = request.object("offset_request")?.int("user_id"), start = after.flatMap { all.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            return TDObject("chatJoinRequests", ["total_count": all.count, "requests": all.dropFirst(start).prefix(Int(request.int("limit") ?? 50)).map {
                ["@type": "chatJoinRequest", "user_id": $0, "date": Int(Date().timeIntervalSince1970) - Int($0 - 7100) * 5000, "bio": $0 % 2 == 0 ? "Packages things for Debian." : ""] as [String: Any]
            }])
        }
        func answered(_ chat: Int64, _ g: Int64) {
            let left = requests[g] ?? []
            pushChat(chat, "updateChatPendingJoinRequests", left.isEmpty ? [:] : ["pending_join_requests": ["@type": "chatJoinRequestsInfo", "total_count": left.count, "user_ids": Array(left.prefix(3))] as [String: Any]])
        }
        on("processChatJoinRequest") { [unowned self] request, g in
            requests[g]?.removeAll { $0 == request.int("user_id") }
            if request.bool("approve") { setStatus(g, request.int("user_id") ?? 0, ["@type": "chatMemberStatusMember"]) }
            answered(request.int("chat_id") ?? 0, g)
            return nil
        }
        on("processChatJoinRequests") { [unowned self] request, g in requests[g] = []; answered(request.int("chat_id") ?? 0, g); return nil }
    }
}
