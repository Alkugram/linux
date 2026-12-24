import AlkuCore
import Foundation
import TDClient

/// `--demo-bubbles` with `--open 3190`: a group whose messages show everything that stands around a text: statuses, titles and
/// tags, boosts, reactions of every kind, emoji, series, replies and link previews of every shape.
public enum DemoBubbles {
    public static let chat: Int64 = 3190

    public static func install(_ demo: DemoServer) {
        demo.server.on("getChatAdministrators") { request in
            guard request.int("chat_id") == chat || request.int("chat_id") == 3001 else { return TDObject("chatAdministrators", ["administrators": [Any]()]) }
            func admin(_ user: Int64, _ title: String, owner: Bool = false) -> [String: Any] {
                ["@type": "chatAdministrator", "user_id": user, "custom_title": title, "is_owner": owner, "can_be_edited": false]
            }
            return TDObject("chatAdministrators", ["administrators": [admin(2002, ""), admin(2003, "Founder", owner: true), admin(2005, "Release manager of the desktop clients")]])
        }
    }

    public static func updates(now t: Int) -> (chat: [TDObject], messages: [TDObject]) {
        var messages: [TDObject] = [], id: Int64 = 80_000
        func text(_ value: String, _ entities: [[String: Any]] = []) -> [String: Any] { ["@type": "formattedText", "text": value, "entities": entities] }
        func user(_ id: Int64) -> [String: Any] { ["@type": "messageSenderUser", "user_id": id] }
        func say(_ content: [String: Any], from: Int64?, ago: Int, _ more: [String: Any] = [:]) {
            id += 1 << 20
            var fields: [String: Any] = ["@type": "message", "id": id, "chat_id": chat, "date": t - ago, "edit_date": 0, "is_outgoing": from == nil, "content": content, "sender_id": user(from ?? 1000)]
            fields.merge(more) { $1 }
            messages.append(TDObject(fields))
        }
        func say(_ value: String, from: Int64?, ago: Int, _ more: [String: Any] = [:]) { say(["@type": "messageText", "text": text(value)], from: from, ago: ago, more) }
        func reactions(_ list: [(String, Int, Bool, [Int64])]) -> [String: Any] {
            ["interaction_info": ["@type": "messageInteractionInfo", "view_count": 0, "forward_count": 0, "reactions": ["@type": "messageReactions", "are_tags": false, "reactions": list.map { emoji, count, chosen, who -> [String: Any] in
                let type: [String: Any] = emoji == "star" ? ["@type": "reactionTypePaid"] : Int64(emoji).map { ["@type": "reactionTypeCustomEmoji", "custom_emoji_id": String($0)] } ?? ["@type": "reactionTypeEmoji", "emoji": emoji]
                return ["@type": "messageReaction", "type": type, "total_count": count, "is_chosen": chosen, "recent_sender_ids": who.map(user)]
            }] as [String: Any]] as [String: Any]]
        }
        func preview(_ body: String, site: String, title: String, _ description: String, type: [String: Any] = ["@type": "linkPreviewTypeArticle"], _ more: [String: Any] = [:]) -> [String: Any] {
            let link: [String: Any] = ["@type": "linkPreview", "url": "https://example.org/a", "display_url": "example.org/a", "site_name": site, "title": title, "description": text(description), "author": "",
                                       "show_large_media": false, "show_media_above_description": false, "show_above_text": false, "instant_view_version": 0, "type": type]
            return ["@type": "messageText", "text": text(body), "link_preview": link.merging(more) { $1 }]
        }
        func photo(_ file: Int64, _ w: Int, _ h: Int) -> [String: Any] {
            ["@type": "photo", "sizes": [["@type": "photoSize", "type": "x", "width": w, "height": h, "photo": ["@type": "file", "id": file, "size": 90_000,
                "local": ["@type": "localFile", "is_downloading_completed": true, "path": "demo"] as [String: Any]] as [String: Any]] as [String: Any]]]
        }
        let first = id + 1 << 20
        say("Has anyone tried the new build?", from: 2001, ago: 9_000, ["sender_tag": "designer"])
        say("The panel opens at once now.", from: 2001, ago: 8_950, ["sender_tag": "designer"])
        say("Colour: 🛡️ ⚔️ 👍 👍🏻 ❤️ 🛠 🗡 🖥, text: ⚔ ☎ ✔", from: 2001, ago: 8_900, reactions([("👍", 1, false, [2002]), ("🔥", 1, false, [2003])]))
        say("Yes, since the morning, and it has not failed once.", from: 2002, ago: 8_000, ["sender_boost_count": 3, "reply_to": ["@type": "messageReplyToMessage", "chat_id": chat, "message_id": first] as [String: Any]])
        say("Good.", from: 2003, ago: 7_600, reactions([("👍", 12, true, []), ("❤", 7, false, []), ("🔥", 3, false, []), ("🎉", 1, false, [2004])]))
        say("Long titles must give the name its room", from: 2005, ago: 7_200, ["sender_boost_count": 1])
        say("Everyone's here", from: 2004, ago: 6_900, reactions([("👍", 3, true, [1000, 2001, 2002])]))
        say("Thanks for the stars and for your own emoji", from: 2004, ago: 6_800, reactions([("👍", 2, false, []), ("star", 50, true, []), (String(DemoStickers.heart), 9, false, []), ("😁", 4, true, []), ("🤔", 1, false, [2002]), ("👎", 1, false, [2003]), ("🎉", 1, false, [])]))
        say("Short, with one", from: nil, ago: 6_600, reactions([("👍", 1, false, [2001])]).merging(["reply_to": ["@type": "messageReplyToMessage", "chat_id": chat, "message_id": first] as [String: Any]]) { $1 })
        say("Mine, with counts of every size under a text of two lines or so, which goes on for a while", from: nil, ago: 6_500, reactions([("👍", 1_200, true, []), ("🔥", 45, false, [])]).merging(["edit_date": t - 6_400, "is_pinned": true]) { $1 })
        let long = "The Linux host draws the same documents as the Mac does, with Cairo and Pango. " + String(repeating: "Every screen is compared with the original at each width and in each theme. ", count: 9)
        say(preview("https://example.org/a", site: "Example", title: "A preview with a very long description", long), from: 2001, ago: 5_500)
        say(preview("Short: https://example.org/b", site: "Example", title: "Short", ""), from: 2001, ago: 5_450)
        say(preview("Its picture is small: https://example.org/c", site: "Example", title: "A small picture at the right", "With a few words beside it, which go around the picture and then under it.",
                    type: ["@type": "linkPreviewTypeArticle", "photo": photo(83_001, 640, 640)], ["instant_view_version": 2]), from: nil, ago: 5_000)
        say(preview("The preview stands over this text", site: "Example", title: "Above", "It was put there by the sender.", ["show_above_text": true]), from: 2003, ago: 4_600)
        say(preview("https://example.org/v", site: "YouTube", title: "A video with its length", "", type: ["@type": "linkPreviewTypeEmbeddedVideoPlayer", "url": "https://example.org/v", "thumbnail": photo(83_002, 1280, 720), "duration": 754],
                    ["show_large_media": true]), from: 2005, ago: 4_200)
        say(["@type": "messagePhoto", "caption": text(""), "photo": photo(83_003, 1280, 800)], from: 2002, ago: 3_800, reactions([("🔥", 2, false, [2001, 2003])]).merging(["is_pinned": true]) { $1 })
        say(["@type": "messagePhoto", "caption": text("With a caption"), "photo": photo(83_004, 800, 1000)], from: 2001, ago: 3_300, ["sender_tag": "designer"])
        let quoted = "What is new in the build\n\nThe chat history follows the original at each width\nThe panel opens at once\nAnd the rest is in the notes\n"
        say(["@type": "messageText", "text": text(quoted + "See https://example.org/notes or ask @demo", [
            ["@type": "textEntity", "offset": 0, "length": quoted.utf16.count - 1, "type": ["@type": "textEntityTypeExpandableBlockQuote"]] as [String: Any],
            ["@type": "textEntity", "offset": quoted.utf16.count + 4, "length": 25, "type": ["@type": "textEntityTypeUrl"]] as [String: Any],
            ["@type": "textEntity", "offset": quoted.utf16.count + 37, "length": 5, "type": ["@type": "textEntityTypeMention"]] as [String: Any],
        ])], from: 2003, ago: 2_900, reactions([("🔥", 1, false, [])]).merging(["is_pinned": true, "edit_date": t - 2_800]) { $1 })
        say("Forwarded by a bot", from: 2003, ago: 2_600, ["forward_info": ["@type": "messageForwardInfo", "date": t - 90_000, "origin": ["@type": "messageOriginUser", "sender_user_id": 2005] as [String: Any]] as [String: Any]])
        say(["@type": "messageChatChangeTitle", "title": "Bubbles"], from: 2001, ago: 2_500)
        say(["@type": "messageChatChangeTitle", "title": "Bubbles, their tails, reactions, tags and every other thing that a message can have around it at any width"], from: 2002, ago: 2_400)
        say("שלום לכולם", from: 2004, ago: 2_000)
        say("ok", from: 2004, ago: 1_990)
        say("ok", from: nil, ago: 1_900)
        say(["@type": "messageVoiceNote", "caption": text(""), "is_listened": false, "voice_note": ["@type": "voiceNote", "duration": 12, "waveform": "", "mime_type": "audio/ogg", "voice": ["@type": "file", "id": 83_010, "size": 30_000] as [String: Any]] as [String: Any]],
            from: 2002, ago: 1_500, reactions([("👍", 1, false, [2001])]))
        say("🛡️", from: 2005, ago: 900, reactions([("🔥", 5, false, [])]))

        let group: [String: Any] = ["@type": "chat", "id": chat, "title": "Bubbles", "accent_color_id": 5, "unread_count": 0, "last_read_outbox_message_id": Int64(1) << 60, "last_read_inbox_message_id": Int64(1) << 60,
                                    "type": ["@type": "chatTypeSupergroup", "supergroup_id": 3190, "is_channel": false] as [String: Any],
                                    "notification_settings": ["@type": "chatNotificationSettings", "mute_for": 0] as [String: Any], "last_message": messages[messages.count - 1].fields,
                                    "positions": [["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": "1", "is_pinned": false] as [String: Any]]]
        return ([TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 3190, "member_count": 6] as [String: Any]]), TDObject("updateNewChat", ["chat": group])], messages)
    }
}
