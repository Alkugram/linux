import AlkuCore
import Foundation
import TDClient

/// Demo mode's links: a few t.me addresses of each kind, read as TDLib's getInternalLinkType would.
enum DemoLinks {
    /// How long the demo's guard bot thinks.
    nonisolated(unsafe) static var guardDelay = 12.0

    static func install(_ server: FakeTDServer, account: Account) {
        let notFound = TDObject("error", ["code": 404, "message": "Not Found"])
        func type(_ name: String, _ fields: [String: Any] = [:]) -> TDObject { TDObject("internalLinkType" + name, fields) }
        server.on("getInternalLinkType") { request in
            let link = request.string("link") ?? ""
            let path = link.components(separatedBy: "t.me/").last ?? ""
            switch path {
            case "alkugram": return type("PublicChat", ["chat_username": "alkugram", "draft_text": "", "open_profile": false])
            case "marina_demo", "linux_porting_demo", "marina_demo?profile":
                return type("PublicChat", ["chat_username": path.components(separatedBy: "?")[0], "draft_text": "", "open_profile": path.hasSuffix("?profile")])
            case "linuxporting/10010": return type("Message", ["url": link])
            case "+demo", "+request", "+guard", "+expired", "+member": return type("ChatInvite", ["invite_link": link])
            case "addlist/demo": return type("ChatFolderInvite", ["invite_link": link])
            case "addstickers/demo": return type("StickerSet", ["sticker_set_name": "demo", "expect_custom_emoji": false])
            case "weatherbot?start=hello": return type("BotStart", ["bot_username": "weatherbot", "start_parameter": "hello", "autostart": false])
            case "+15550100": return type("UserPhoneNumber", ["phone_number": "15550100", "draft_text": "", "open_profile": false])
            case "share": return type("MessageDraft", ["text": ["@type": "formattedText", "text": "https://example.com\nLook at this"], "contains_link": true])
            case "proxy":
                return type("Proxy", ["proxy": ["@type": "proxy", "server": "proxy.example.com", "port": 443,
                                                "type": ["@type": "proxyTypeSocks5", "username": "demo", "password": ""] as [String: Any]] as [String: Any]])
            case let path where path.hasPrefix("nft/"): return type("UpgradedGift", ["name": String(path.dropFirst(4))])
            case "alkugram/s/42": return type("Story", ["story_poster_username": "alkugram", "story_id": 42])
            case "alkugram/a/3": return type("StoryAlbum", ["story_album_owner_username": "alkugram", "story_album_id": 3])
            case "premium": return type("PremiumFeaturesPage", ["referrer": ""])
            case let path where path.hasPrefix("addstickers/") || path.hasPrefix("addemoji/"): // DemoStickers has the sets
                return type("StickerSet", ["sticker_set_name": String(path.split(separator: "/").last ?? ""), "expect_custom_emoji": path.hasPrefix("addemoji/")])
            default: return notFound
            }
        }
        func chat(_ id: Int64) -> TDObject { account.store.chats[id]?.raw ?? notFound }
        server.on("searchPublicChat") { request in
            switch request.string("username") {
            case "alkugram": return chat(4001)
            case "weatherbot": return chat(2004)
            case "marina_demo": return chat(2001)
            case "linux_porting_demo": return chat(3001)
            case "gif": return TDObject("chat", ["id": 7_777, "title": "GIF", "type": ["@type": "chatTypePrivate", "user_id": 7_777]])
            case "foursquare": return DemoServer.placesBot
            default: return notFound
            }
        }
        server.on("getMessageLinkInfo") { _ in
            guard let message = DemoSearch.messages(account).last(where: { $0.int("chat_id") == 3001 }) else { return notFound }
            return TDObject("messageLinkInfo", ["is_public": true, "chat_id": 3001, "message": message.fields, "media_timestamp": 0, "for_album": false])
        }
        server.on("checkChatInviteLink") { request in
            let link = request.string("invite_link") ?? ""
            if link.hasSuffix("+expired") { return TDObject("error", ["code": 400, "message": "INVITE_HASH_EXPIRED"]) }
            return TDObject("chatInviteLinkInfo", [
                "chat_id": link.hasSuffix("+member") ? 3002 : 0, "accessible_for": 0, "type": ["@type": link.hasSuffix("+request") ? "inviteLinkChatTypeChannel" : "inviteLinkChatTypeSupergroup"],
                "title": link.hasSuffix("+request") ? "Release Notes" : "Desktop Builders", "accent_color_id": 3, "description": link.hasSuffix("+request") ? "What changed, week by week" : "",
                "member_count": 48, "member_user_ids": [2001, 2002, 2003], "creates_join_request": link.hasSuffix("+request"), "is_public": false,
            ])
        }
        server.on("joinChatByInviteLink") { request in
            if (request.string("invite_link") ?? "").hasSuffix("+guard") {
                // The weather bot guards this group, and lets everyone in after a while.
                DispatchQueue.main.asyncAfter(deadline: .now() + guardDelay) {
                    server.push(TDObject("updateChatJoinResult", ["query_id": "77", "chat_id": 3003, "result": ["@type": "chatJoinRequestResultApproved"] as [String: Any]]))
                }
                return TDObject("chatJoinResultGuardBotApprovalRequired", ["bot_user_id": DemoBots.bot, "query_id": "77"])
            }
            return (request.string("invite_link") ?? "").hasSuffix("+request") ? TDObject("chatJoinResultRequestSent") : TDObject("chatJoinResultSuccess", ["chat_id": 3003])
        }
        server.on("checkChatFolderInviteLink") { _ in
            TDObject("chatFolderInviteLinkInfo", [
                "chat_folder_info": ["@type": "chatFolderInfo", "id": 0, "name": ["@type": "chatFolderName", "text": ["@type": "formattedText", "text": "Linux"] as [String: Any]] as [String: Any]] as [String: Any],
                "missing_chat_ids": [3001, 3003, 4001], "added_chat_ids": [] as [Int64],
            ])
        }
        server.on("searchUserByPhoneNumber") { _ in account.store.users[2005]?.raw ?? notFound }
        server.on("pingProxy") { _ in TDObject("seconds", ["seconds": 0.042]) }
    }
}
