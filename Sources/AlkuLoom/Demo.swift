import AlkuCore
import Foundation
import TDClient

/// Made-up chats, given to the store as TDLib updates, so screens can be drawn and compared without signing in.
/// Names and texts are invented; dates are relative to `now`.
public enum Demo {
    public static func updates(now: Date = Date()) -> [TDObject] {
        let t = Int(now.timeIntervalSince1970)
        let me: Int64 = 1000
        var updates: [TDObject] = [TDObject("updateOption", ["name": "my_id", "value": ["@type": "optionValueInteger", "value": String(me)]])]
        for name in ["can_enable_paid_messages", "can_set_new_chat_privacy_settings", "can_ignore_sensitive_content_restrictions"] {
            updates.append(TDObject("updateOption", ["name": name, "value": ["@type": "optionValueBoolean", "value": true]]))
        }
        func user(_ id: Int64, _ first: String, _ last: String = "", verified: Bool = false, premium: Bool = false, online: Bool = false, bot: Bool = false,
                  contact: Bool = false, phone: String = "", username: String? = nil, bought: String? = nil) {
            let name = username ?? (bot ? first.lowercased().replacingOccurrences(of: " ", with: "_") : nil)
            updates.append(TDObject("updateUser", ["user": [
                "is_contact": contact, "phone_number": phone, "usernames": name.map { ["@type": "usernames", "active_usernames": [$0] + (bought.map { [$0] } ?? []), "collectible_usernames": bought.map { [$0] } ?? []] as [String: Any] } ?? NSNull() as Any,
                "@type": "user", "id": id, "first_name": first, "last_name": last,
                "is_premium": premium,
                "verification_status": verified ? ["@type": "verificationStatus", "is_verified": true] : NSNull(),
                "status": ["@type": online ? "userStatusOnline" : "userStatusRecently"],
                "type": ["@type": bot ? "userTypeBot" : "userTypeRegular"],
            ]]))
        }
        var order: Int64 = 9_000_000
        func chat(_ id: Int64, _ title: String, type: [String: Any], text: String, ago: Int, outgoing: Bool = false, sender: Int64? = nil,
                  unread: Int = 0, muted: Bool = false, pinned: Bool = false, read: Bool = true, draft: String? = nil, mentions: Int = 0, accent: Int = 0,
                  folders: [Int64] = []) {
            order -= 1
            let messageId: Int64 = 100
            var message: [String: Any] = [
                "@type": "message", "id": messageId, "chat_id": id, "date": t - ago, "is_outgoing": outgoing,
                "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text, "entities": []]],
            ]
            if let sender { message["sender_id"] = ["@type": "messageSenderUser", "user_id": sender] }
            var fields: [String: Any] = [
                "@type": "chat", "id": id, "title": title, "type": type, "accent_color_id": accent,
                "unread_count": unread, "unread_mention_count": mentions,
                "last_read_outbox_message_id": read ? 1_000_000 : 0, "last_read_inbox_message_id": messageId - Int64(unread),
                "last_message": message,
                "notification_settings": ["@type": "chatNotificationSettings", "mute_for": muted ? 2_000_000_000 : 0],
                "positions": [["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": String(pinned ? order + 1_000_000 : order), "is_pinned": pinned]]
                    + folders.map { ["@type": "chatPosition", "list": ["@type": "chatListFolder", "chat_folder_id": $0], "order": String(order), "is_pinned": false] },
            ]
            if let draft {
                fields["draft_message"] = ["@type": "draftMessage", "date": t - ago + 10, "content": ["@type": "draftMessageContentText", "text": ["@type": "formattedText", "text": draft]]]
            }
            if id == 3001 { fields["permissions"] = ChatRights.td(permissions: Set(ChatRights.permissionNames.map(\.name)).subtracting(["changeInfo", "pinMessages", "topics"])) }
            updates.append(TDObject("updateNewChat", ["chat": fields]))
        }
        func priv(_ id: Int64) -> [String: Any] { ["@type": "chatTypePrivate", "user_id": id] }
        let group: [String: Any] = ["@type": "chatTypeSupergroup", "supergroup_id": 1, "is_channel": false]
        let channel: [String: Any] = ["@type": "chatTypeSupergroup", "supergroup_id": 2, "is_channel": true]

        updates.append(TDObject("updateChatFolders", ["chat_folders": [
            ["@type": "chatFolderInfo", "id": 1, "name": ["@type": "chatFolderName", "text": ["@type": "formattedText", "text": "Personal", "entities": []]], "icon": ["@type": "chatFolderIcon", "name": "Private"]],
            ["@type": "chatFolderInfo", "id": 2, "name": ["@type": "chatFolderName", "text": ["@type": "formattedText", "text": "Work", "entities": []]], "icon": ["@type": "chatFolderIcon", "name": "Work"]],
            ["@type": "chatFolderInfo", "id": 3, "name": ["@type": "chatFolderName", "text": ["@type": "formattedText", "text": "Channels", "entities": []]], "icon": ["@type": "chatFolderIcon", "name": "Channels"]],
        ], "main_chat_list_position": 0]))
        updates.append(TDObject("updateUnreadChatCount", ["chat_list": ["@type": "chatListMain"], "total_count": 11, "unread_count": 5, "unread_unmuted_count": 4]))
        updates.append(TDObject("updateUnreadChatCount", ["chat_list": ["@type": "chatListFolder", "chat_folder_id": 2], "total_count": 4, "unread_count": 2, "unread_unmuted_count": 2]))
        updates.append(TDObject("updateUnreadChatCount", ["chat_list": ["@type": "chatListFolder", "chat_folder_id": 3], "total_count": 2, "unread_count": 1, "unread_unmuted_count": 0]))
        user(me, "Alku", "Linux")
        user(2001, "Marina", "Sokolova", premium: true, online: true, contact: true, phone: "15550105", username: "marina_demo", bought: "marina")
        user(2002, "Pavel", "Orlov", contact: true, phone: "15550106")
        user(2003, "Lena", online: true, contact: true)
        user(2004, "Weather Bot", bot: true)
        user(2005, "Igor", "Belov", verified: true, phone: "15550107", username: "igor_belov_demo")
        user(2006, "Anna", "K.")
        // Channels like AlkuGram News, in no chat list (DemoProfiles).
        for (id, title) in [(4101, "Desktop News Demo"), (4102, "Open Clients Demo"), (4103, "Nightly Builds Demo")] as [(Int64, String)] {
            updates.append(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": id, "title": title, "accent_color_id": id % 7, "positions": [Any](),
                                                                "type": ["@type": "chatTypeSupergroup", "supergroup_id": id, "is_channel": true] as [String: Any]] as [String: Any]]))
            updates.append(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": id, "member_count": (id - 4100) * 5210, "is_channel": true,
                                                                        "status": ["@type": "chatMemberStatusLeft"], "usernames": ["@type": "usernames", "active_usernames": ["demo_channel_\(id)"]] as [String: Any]] as [String: Any]]))
        }

        chat(me, "Alku Linux", type: priv(me), text: "Build notes: TDLib 1.8.72, Loom linux-renderer", ago: 3_600, outgoing: true, pinned: true, accent: 5)
        chat(2001, "Marina Sokolova", type: priv(2001), text: "Sure, let's meet at seven near the station 🙂", ago: 120, unread: 2, pinned: true, accent: 1, folders: [1])
        chat(3001, "Linux Porting", type: group, text: "GTK4 window works, menus are next", ago: 300, sender: 2002, unread: 14, mentions: 1, accent: 3, folders: [2])
        chat(2002, "Pavel Orlov", type: priv(2002), text: "Sent you the logs from yesterday", ago: 1_800, outgoing: true, read: true, accent: 2, folders: [1, 2])
        chat(4001, "AlkuGram News", type: channel, text: "Version 0.1 for Linux: first window with the chat list drawn by Loom.", ago: 5_400, unread: 3, muted: true, accent: 6, folders: [3])
        chat(2003, "Lena", type: priv(2003), text: "Thanks!", ago: 7_200, outgoing: true, read: false, accent: 4, folders: [1])
        chat(2004, "Weather Bot", type: priv(2004), text: "Tomorrow: +3°, light snow in the morning", ago: 86_400 + 600, accent: 0)
        chat(3002, "Family", type: group, text: "Who is bringing the cake?", ago: 2 * 86_400, sender: 2006, muted: true, draft: "I can bring it", accent: 1, folders: [1])
        chat(2005, "Igor Belov", type: priv(2005), text: "The contract is signed, I'll send a copy", ago: 3 * 86_400, unread: 1, accent: 5, folders: [2])
        chat(3003, "Swift on Linux", type: group, text: "Foundation on Linux has no NSUserDefaults sync issue anymore", ago: 9 * 86_400, outgoing: true, accent: 2, folders: [2])
        chat(2006, "Anna K.", type: priv(2006), text: "📷 Photo", ago: 20 * 86_400, accent: 6, folders: [1])
        return updates + DemoTopics.chats(now: t)
    }

    /// An edit for demo mode: Marina's chat's long outgoing message first said less (AlkuGram keeps that text).
    public static func edits(_ store: HistoryStore) -> [TDObject] {
        guard let message = store.messages(2001).first(where: { $0.editDate > 0 }) else { return [] }
        var reactions: [TDObject] = []
        func react(_ m: HistoryMessage?, _ items: [[String: Any]]) {
            guard let m else { return }
            reactions.append(TDObject("updateMessageInteractionInfo", ["chat_id": m.chatId, "message_id": m.id,
                                                                     "interaction_info": ["@type": "messageInteractionInfo", "reactions": ["@type": "messageReactions", "reactions": items]]]))
        }
        func item(_ emoji: String, _ count: Int, chosen: Bool = false, senders: [Int64] = []) -> [String: Any] {
            ["@type": "messageReaction", "type": ["@type": "reactionTypeEmoji", "emoji": emoji], "total_count": count, "is_chosen": chosen,
             "recent_sender_ids": senders.map { ["@type": "messageSenderUser", "user_id": $0] }]
        }
        let marina = store.messages(2001)
        var custom = item("", 3)
        custom["type"] = ["@type": "reactionTypeCustomEmoji", "custom_emoji_id": String(DemoStickers.mono)] as [String: Any]
        var second = item("", 2, chosen: true)
        second["type"] = ["@type": "reactionTypeCustomEmoji", "custom_emoji_id": String(DemoStickers.heart)] as [String: Any]
        react(marina.first(where: { $0.text.hasPrefix("Custom emoji") }), [item("🔥", 4), custom, second])
        react(marina.first(where: { $0.text.hasPrefix("Looks right") }), [item("🔥", 1, chosen: true, senders: [1000])])
        react(marina.first(where: { $0.text.hasPrefix("Sunset") }), [item("😍", 1, senders: [2001]), item("👍", 1, chosen: true, senders: [1000])])
        react(store.messages(2001).first(where: { $0.isOutgoing && $0.photo == nil && $0.text.hasPrefix("See") }), [item("❤️", 1, senders: [2001])])
        return reactions + [TDObject("updateMessageContent", ["chat_id": message.chatId, "message_id": message.id,
                                                  "new_content": ["@type": "messageText", "text": ["@type": "formattedText", "text": editedText]]])]
    }

    /// The text the edited demo message had before its edit.
    static let firstDraft = "That is this screen: the Mac's history document."
    static let editedText = "That is this screen: the Mac's chat.history.list.drawn.loom, with bubbles laid out by the Linux host so the text fits exactly. Long messages wrap at the same width the Mac uses, and the time goes beside the last line when it fits."

    /// Invented histories for the chats `updates` makes: Marina (private) and Linux Porting (a group).
    public static func messages(now: Date = Date()) -> [TDObject] {
        let t = Int(now.timeIntervalSince1970)
        var result: [TDObject] = []
        var next: Int64 = 10_000
        func message(_ chat: Int64, _ text: String, ago: Int, from sender: Int64? = nil, outgoing: Bool = false, edited: Bool = false,
                     pending: Bool = false, service: String? = nil, photo: (path: String, width: Int, height: Int)? = nil, replyTo: Int64? = nil,
                     replies: Int = 0) {
            next += 1
            var fields: [String: Any] = [
                "@type": "message", "id": next, "chat_id": chat, "date": t - ago, "is_outgoing": outgoing,
                "sender_id": ["@type": "messageSenderUser", "user_id": outgoing ? 1000 : (sender ?? chat)],
                "content": service.map { ["@type": $0] as [String: Any] } ?? ["@type": "messageText", "text": ["@type": "formattedText", "text": text]],
                "edit_date": edited ? t - ago + 60 : 0,
            ]
            if pending { fields["sending_state"] = ["@type": "messageSendingStatePending"] }
            if replies > 0 { fields["interaction_info"] = ["@type": "messageInteractionInfo", "view_count": 0, "reply_info": ["@type": "messageReplyInfo", "reply_count": replies] as [String: Any]] as [String: Any] }
            if let replyTo { fields["reply_to"] = ["@type": "messageReplyToMessage", "chat_id": chat, "message_id": replyTo] }
            if let photo {
                fields["content"] = ["@type": "messagePhoto", "caption": ["@type": "formattedText", "text": text], "photo": ["@type": "photo", "sizes": [[
                    "@type": "photoSize", "type": "x", "width": photo.width, "height": photo.height,
                    "photo": ["@type": "file", "id": 9000 + next, "local": ["@type": "localFile", "is_downloading_completed": true, "path": photo.path]],
                ]]]]
            }
            result.append(TDObject(fields))
        }
        let marina: Int64 = 2001
        message(marina, "Hi! Did you try the Linux build?", ago: 86_400 + 3_000)
        message(marina, "Yes, the chat list draws from the Mac documents now. Same rows, same icons, same palette.", ago: 86_400 + 2_900, outgoing: true)
        message(marina, "Nice 👍", ago: 86_400 + 2_800)
        message(marina, "", ago: 1_000, outgoing: true, photo: ("demo", 320, 240))
        message(marina, "Sunset from the office window", ago: 950, photo: ("demo", 320, 240))
        message(marina, "What about the history?", ago: 900)
        message(marina, firstDraft, ago: 600, outgoing: true, edited: true)
        let explained = next
        message(marina, "Looks right to me", ago: 300, replyTo: explained)
        message(marina, "Sure, let's meet at seven near the station 🙂", ago: 120)
        message(marina, "👋😄", ago: 100)
        message(marina, "See you", ago: 60, outgoing: true, pending: true)

        let porting: Int64 = 3001
        message(porting, "", ago: 4_000, from: 2002, service: "messageChatJoinByLink")
        message(porting, "Morning! TDLib builds in the container now", ago: 3_600, from: 2002)
        message(porting, "Took 20 minutes with three jobs", ago: 3_550, from: 2002)
        message(porting, "Great. Does the window open under Xvfb?", ago: 3_000, from: 2006, replies: 4)
        message(porting, "Yes, and screenshots come out at 2x", ago: 2_000, outgoing: true)
        message(porting, "GTK4 window works, menus are next", ago: 300, from: 2002)

        // AlkuGram News, a channel of yours: TDLib marks its posts outgoing, the Mac draws them incoming on the left,
        // with views and (the channel has a discussion group) the comments row.
        let news: Int64 = 4001
        func post(_ text: String, ago: Int, views: Int, comments: Int?, repliers: [Int64] = [], photo: Bool = false) {
            next += 1
            var info: [String: Any] = ["@type": "messageInteractionInfo", "view_count": views, "forward_count": 0]
            if let comments {
                info["reply_info"] = ["@type": "messageReplyInfo", "reply_count": comments,
                                      "recent_replier_ids": repliers.map { ["@type": "messageSenderUser", "user_id": $0] }]
            }
            var content: [String: Any] = ["@type": "messageText", "text": ["@type": "formattedText", "text": text]]
            if photo {
                content = ["@type": "messagePhoto", "caption": ["@type": "formattedText", "text": text], "photo": ["@type": "photo", "sizes": [[
                    "@type": "photoSize", "type": "x", "width": 320, "height": 240,
                    "photo": ["@type": "file", "id": 9000 + next, "local": ["@type": "localFile", "is_downloading_completed": true, "path": "demo"]],
                ]]]]
            }
            result.append(TDObject([
                "@type": "message", "id": next, "chat_id": news, "date": t - ago, "is_outgoing": true, "is_channel_post": true,
                "sender_id": ["@type": "messageSenderChat", "chat_id": news], "content": content, "interaction_info": info,
            ]))
        }
        post("Version 0.1 for Linux: first window with the chat list drawn by Loom.", ago: 9_000, views: 1_240, comments: 128, repliers: [2001, 2002])
        post("", ago: 7_000, views: 980, comments: 1, repliers: [2003], photo: true)
        post("The history is next: same bubbles, same metrics.", ago: 5_400, views: 23, comments: 0)
        return result + visualMessages(now: t) + filesMessages(now: t) + cardsMessages(now: t) + textMessages(now: t) + contentMessages(now: t) + lookMessages(now: t) + replyMessages(now: t, post: next)
    }
}

// Invented calls for the Calls tab (branch mac5-calls), newest first.
extension Demo {
    public static func calls(_ store: Store) -> [TDObject] {
        let people = store.chats.values.filter { $0.raw.object("type")?.type == "chatTypePrivate" && $0.id != store.myId && store.users[$0.userId ?? $0.id]?.type == "userTypeRegular" }.map(\.id).sorted()
        guard !people.isEmpty else { return [] }
        let now = Int(Date().timeIntervalSince1970)
        // Minutes ago, person, outgoing, how it ended, seconds.
        let list: [(Int, Int, Bool, String, Int)] = [
            (12, 0, false, "HungUp", 754), (95, 1, false, "Missed", 0), (97, 1, false, "Missed", 0), (320, 2, true, "HungUp", 41),
            (1500, 0, true, "Missed", 0), (3100, 3, false, "Declined", 0), (4600, 2, false, "HungUp", 3605),
        ]
        return list.enumerated().map { index, call in
            TDObject("message", [
                "id": 95_000 - index, "chat_id": people[call.1 % people.count], "date": now - call.0 * 60, "is_outgoing": call.2,
                "content": ["@type": "messageCall", "is_video": false, "duration": call.4, "discard_reason": ["@type": "callDiscardReason" + call.3]] as [String: Any],
            ])
        }
    }
}
