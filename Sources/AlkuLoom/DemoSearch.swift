import AlkuCore
import Foundation
import TDClient

/// Demo mode's answers for search and links: the invented chats and messages, asked for as TDLib is.
public enum DemoSearch {
    /// An empty query finds everything, as TDLib does with a filter or a sender (`contains("")` is false on Linux).
    static func matches(_ message: TDObject, _ query: String) -> Bool { query.isEmpty || text(message).lowercased().contains(query) }
    static func text(_ message: TDObject) -> String { message.object("content")?.object("text")?.string("text") ?? "" }

    /// Every invented message, newest first; the last ones of the chats without a history.
    static func messages(_ account: Account) -> [TDObject] {
        // Not those of a channel that was never joined.
        let messages = Demo.messages().filter { $0.int("chat_id") != Demo.lookChat }, written = Set(messages.compactMap { $0.int("chat_id") })
        let last = account.store.chats.values.compactMap { chat in chat.lastMessage.flatMap { $0.int("chat_id") == nil || written.contains(chat.id) ? nil : $0 } }
        return (messages + last).filter { !text($0).isEmpty }.sorted { ($0.int("date") ?? 0, $0.int("id") ?? 0) > ($1.int("date") ?? 0, $1.int("id") ?? 0) }
    }

    static func chats(_ ids: [Int64]) -> TDObject { TDObject("chats", ["total_count": ids.count, "chat_ids": ids]) }

    public static func install(_ demo: DemoServer, account: Account) {
        let server = demo.server
        let notFound = TDObject("error", ["code": 404, "message": "Not Found"])
        server.on("getTopChats") { request in chats(request.object("category")?.type == "topChatCategoryUsers" ? [2001, 2002, 2003, 2005] : [2004]) }
        server.on("searchRecentlyFoundChats") { _ in chats([4001, 3001, 2006]) }
        server.on("getRecommendedChats") { _ in chats([4001]) }
        server.on("getGrossingWebAppBots") { _ in TDObject("foundUsers", ["user_ids": [2004], "next_offset": ""]) }
        server.on("searchChats") { request in
            let query = (request.string("query") ?? "").lowercased()
            return chats(account.store.chats.values.filter { $0.title.lowercased().contains(query) }.map(\.id).sorted())
        }
        server.on("searchChatsOnServer") { _ in chats([]) }
        server.on("searchPublicChats") { request in chats((request.string("query") ?? "").lowercased().hasPrefix("lin") ? [4001] : []) }
        server.on("getSupergroup", when: { ![1, 2].contains($0.int("supergroup_id")) && account.store.supergroups[$0.int("supergroup_id") ?? 0] == nil }) { request in
            TDObject("supergroup", ["id": request.int("supergroup_id") ?? 0, "member_count": 1250, "usernames": ["@type": "usernames", "active_usernames": ["alkugram"], "editable_username": "alkugram"]])
        }
        server.on("getPublicPostSearchLimits") { _ in
            TDObject("publicPostSearchLimits", ["daily_free_query_count": 10, "remaining_free_query_count": 9, "next_free_query_in": 0, "star_count": 10, "is_current_query_free": false])
        }
        // Three to a page, so that the next pages are asked for.
        server.on("searchMessages") { request in
            guard request.object("filter") == nil else { return TDObject("foundMessages", ["total_count": 0, "messages": [], "next_offset": ""]) }
            let query = (request.string("query") ?? "").lowercased(), start = Int(request.string("offset") ?? "") ?? 0
            let type = request.object("chat_type_filter")?.type
            let found = messages(account).filter { message in
                let chat = account.store.chats[message.int("chat_id") ?? 0]
                let isPrivate = chat?.type == "chatTypePrivate", isChannel = chat?.raw.object("type")?.bool("is_channel") == true
                switch type {
                case "searchMessagesChatTypeFilterPrivate"?: if !isPrivate { return false }
                case "searchMessagesChatTypeFilterChannel"?: if !isChannel { return false }
                case "searchMessagesChatTypeFilterGroup"?: if isPrivate || isChannel { return false }
                default: break
                }
                return matches(message, query)
            }
            let page = found.dropFirst(start).prefix(3)
            return TDObject("foundMessages", ["total_count": found.count, "messages": page.map(\.fields), "next_offset": start + 3 < found.count ? "\(start + 3)" : ""])
        }
        // Public posts with a hashtag, a few pages of them.
        server.on("searchPublicMessagesByTag") { request in
            let tag = request.string("tag") ?? "", start = Int(request.string("offset") ?? "") ?? 0, now = Int(Date().timeIntervalSince1970)
            let texts = ["A new build is out today", "Ten small tools we use every day", "The slides of last week's talk", "A short guide for beginners", "What changed since spring"]
            let posts = (0..<25).map { index -> [String: Any] in
                let text = "\(texts[index % texts.count]) \(tag)"
                return ["@type": "message", "id": 700_000 - index, "chat_id": 4001, "date": now - (index + 1) * 5_400, "is_channel_post": true, "sender_id": ["@type": "messageSenderChat", "chat_id": 4001] as [String: Any],
                        "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text, "entities": [] as [Any]] as [String: Any]] as [String: Any]]
            }
            let page = posts.dropFirst(start).prefix(min(10, Int(request.int("limit") ?? 10)))
            return TDObject("foundMessages", ["total_count": posts.count, "messages": Array(page), "next_offset": start + page.count < posts.count ? "\(start + page.count)" : ""])
        }
        server.on("searchChatMessages", when: { $0.object("filter")?.type == "searchMessagesFilterPinned" }) { demo.pinned($0) }
        // With a filter it is a profile's shared media (DemoProfiles).
        server.on("searchChatMessages", when: { ["", "searchMessagesFilterEmpty"].contains($0.object("filter")?.type ?? "") }) { request in
            let query = (request.string("query") ?? "").lowercased(), from = request.int("from_message_id") ?? 0
            let sender = request.object("sender_id")?.int("user_id")
            let all = messages(account).filter { message in
                message.int("chat_id") == request.int("chat_id") && (sender == nil || message.object("sender_id")?.int("user_id") == sender)
                    && matches(message, query)
            }.sorted { ($0.int("id") ?? 0) > ($1.int("id") ?? 0) }
            let page = all.filter { from == 0 || ($0.int("id") ?? 0) < from }.prefix(4)
            let last = page.last?.int("id") ?? 0
            return TDObject("foundChatMessages", ["total_count": all.count, "messages": page.map(\.fields), "next_from_message_id": last == all.last?.int("id") ? 0 : last])
        }
        server.on("searchChatMembers") { request in
            let query = (request.string("query") ?? "").lowercased()
            let users = [Int64(2001), 2002, 2003, 2006].filter { id in query.isEmpty || account.store.users[id]?.name.lowercased().contains(query) == true }
            return TDObject("chatMembers", ["total_count": users.count, "members": users.map {
                ["@type": "chatMember", "member_id": ["@type": "messageSenderUser", "user_id": $0] as [String: Any]] as [String: Any]
            }])
        }
        server.on("getChatMessageByDate") { request in
            messages(account).first { $0.int("chat_id") == request.int("chat_id") && ($0.int("date") ?? 0) <= (request.int("date") ?? 0) } ?? notFound
        }
        // The chat's photos, each repeated every third day back so that the calendar has more than one.
        server.on("getChatMessageCalendar") { request in
            let photos = Demo.messages().filter { $0.int("chat_id") == request.int("chat_id") && ["messagePhoto", "messageVideo"].contains($0.object("content")?.type ?? "") }
            guard !photos.isEmpty, request.int("from_message_id") == 0 else { return TDObject("messageCalendar", ["total_count": 0, "days": []]) }
            let days = (0..<12).map { index -> [String: Any] in
                var message = photos[index % photos.count].fields
                message["id"] = (photos[0].int("id") ?? 100) - Int64(index)
                message["date"] = (photos[0].int("date") ?? 0) - Int64(index * 3 * 86_400)
                return ["@type": "messageCalendarDay", "total_count": 1, "message": message]
            }
            return TDObject("messageCalendar", ["total_count": days.count, "days": days])
        }
        server.on("deleteChatMessagesByDate") { request in
            let from = request.int("min_date") ?? 0, to = request.int("max_date") ?? 0
            let ids = messages(account).filter { $0.int("chat_id") == request.int("chat_id") && (from...max(from, to)).contains($0.int("date") ?? 0) }.compactMap { $0.int("id") }
            server.push(TDObject("updateDeleteMessages", ["chat_id": request.int("chat_id") ?? 0, "message_ids": ids, "is_permanent": true, "from_cache": false]))
            return TDObject("ok")
        }
        // The messages around an id, for jumps: `offset` newer ones (negative) and older ones after it.
        server.on("getChatHistory") { request in
            let all = messages(account).filter { $0.int("chat_id") == request.int("chat_id") }, from = request.int("from_message_id") ?? 0
            let start = (all.firstIndex { ($0.int("id") ?? 0) <= from || from == 0 } ?? all.count) + Int(request.int("offset") ?? 0)
            return TDObject("messages", ["total_count": all.count, "messages": all.dropFirst(max(0, start)).prefix(Int(request.int("limit") ?? 40)).map(\.fields)])
        }
        DemoLinks.install(server, account: account)
    }
}
