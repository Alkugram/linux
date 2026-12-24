import AlkuCore
import Foundation
import TDClient

/// `--demo-list`: chats with everything a row of the chat list can have: long numbers, a video chat, small pictures of an album, hidden
/// words, a paid channel, a bot's Mini App, votes, a draft with an emoji, names too long for the row, ones with emoji.
/// `--demo-many-folders`: more folders than the column holds, with emoji in their names.
public enum DemoChatList {
    /// Three tiny pictures.
    static let pictures = ["iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAIAAADZF8uwAAABNUlEQVR42hXBoRmGERAAYIMZwAAGMIABvgFE4YJw4YIgXBAEQbwoiqIoGuF//vdVL+oH+iX9UD/SL+tX9GP9qn5Nv67f0OpGc8HcZC6aS+Zmc4u5bG41t5nbzR1GnWgP2JPsQXvInmxPsYftqfY0e7o9w6od3Qa3k9voNrmd3S5us9vV7eZ2d3s4taJf4FfyC/0iv7JfxS/2q/rV/Op+Da9m/CZ8M30Tv0nfzN8s3+Rv1m+2b/Zvjk9JDAJBUhAMQkFykBKEg9QgLUgPMoIaEQbASDAQBsHIMAoMhlFhNBgdxgDVIjWglqghNaKWqRVqTK1Sa9Q6tUGKIzMwJ2ZkJubMXPivMjfmzjxY5dgz9Jx6xp6p59xz6Zl7rj23nnvPoyuMgiCYBFGQBLNgEWTBKtgEu+CQHx20EFCW7BBeAAAAAElFTkSuQmCC", "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAIAAADZF8uwAAABL0lEQVR42g3KkZKAIRAA4Huc4ziO4zheXl44WgqaqAmipaCJmiCK4x7m/o+/n184CraGaWBYaA7EQwXICIkgMHCEv59fPAq3xmlwWGwOxWMFzIiJMDByxC/RUbQ1TUPDUnMknipQRkpEgYkjfYmP4q15Gh6Wm2PxXIEzciIOzBz5S/GouHWcJg4bm4viY4WYMSaK4SsxfqkcVbYu05RhS3NFfKlQMpZEJXDhWL4kR8nWMo0MK82JeKkgGSWRBBaO8qV+VN+6T9OH7c118b1Cz9gT9cCdY//SOmptvaZZw67mlvhVYWVciVbgxXF96Rx1tj7TnGFPc0f8qXAynkQn8OF4vnSPulvfae6wt7kr/la4GW+iG/hyvF96R72t3zRv2NfcE/8qvIwv0Qv8OL6/fy3e8DGVPmZ6AAAAAElFTkSuQmCC",
                           "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAIAAADZF8uwAAABFElEQVR42g3KoW4EIRRA0X5nTc2aNdeMGTMGQ8UTkBBCAuIJJiETkkFg1qxZ088qR5+v78nP4NF5Nqhsyl44EiZgHSL4X75+Jo/Bs0Njq+zKUTAJGxCHF+JKj8lzQGdr7JVDMQWbkIB3RCGv9Jww2Dp746gYxRYk4QPRkQVdick22DtHw1SsIgWfiIHsUOFcaZvsg6NjGrYiii/ERA6o4xSulfbJMTAd25CKV2IhJzRwOi7hXumYmIHtSMNXopILmjgDl+MW5kpmYgfS8Y1YyYoWzsQVuB1TeK1kJzLwndjIFVXOwpW4A9PxEt4rycQPYic3tHIqV+FOzMDL8RY+K/lJHOSONs7KpdyFmXgF3o6P8PfLP6oY6FH9ikemAAAAAElFTkSuQmCC"]

    static func words(_ text: String, _ marks: [(String, String, [String: Any])] = []) -> [String: Any] {
        let entities = marks.map { part, type, more -> [String: Any] in
            let range = (text as NSString).range(of: part)
            return ["@type": "textEntity", "offset": range.location, "length": range.length, "type": more.merging(["@type": type]) { a, _ in a }]
        }
        return ["@type": "formattedText", "text": text, "entities": entities]
    }
    static func photo(_ index: Int, caption: String = "", spoiler: Bool = false) -> [String: Any] {
        ["@type": "messagePhoto", "has_spoiler": spoiler, "caption": words(caption), "photo": ["@type": "photo", "sizes": [Any](),
            "minithumbnail": ["@type": "minithumbnail", "width": 12, "height": 12, "data": pictures[index]] as [String: Any]] as [String: Any]]
    }

    public static func updates(now: Date = Date()) -> [TDObject] {
        let t = Int(now.timeIntervalSince1970)
        var all: [TDObject] = [], order: Int64 = 11_000_000
        func group(_ id: Int64, channel: Bool = false, forum: Bool = false, status: [String: Any] = ["@type": "chatMemberStatusMember"]) -> [String: Any] {
            all.append(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": id, "member_count": 5200, "is_channel": channel, "is_forum": forum, "status": status] as [String: Any]]))
            return ["@type": "chatTypeSupergroup", "supergroup_id": id, "is_channel": channel]
        }
        func chat(_ id: Int64, _ title: String, _ type: [String: Any], _ content: [String: Any], ago: Int, sender: Int64? = nil, outgoing: Bool = false, more: [String: Any] = [:], message: [String: Any] = [:],
                  folders: [Int64] = [], list: String = "chatListMain") {
            order -= 1
            var last: [String: Any] = ["@type": "message", "id": 100, "chat_id": id, "date": t - ago, "is_outgoing": outgoing, "content": content]
            if let sender { last["sender_id"] = ["@type": "messageSenderUser", "user_id": sender] as [String: Any] }
            last.merge(message) { $1 }
            var fields: [String: Any] = ["@type": "chat", "id": id, "title": title, "type": type, "accent_color_id": Int(id % 7), "last_message": last, "last_read_outbox_message_id": 0,
                "positions": [["@type": "chatPosition", "list": ["@type": list] as [String: Any], "order": String(order), "is_pinned": false] as [String: Any]]
                    + folders.map { ["@type": "chatPosition", "list": ["@type": "chatListFolder", "chat_folder_id": $0] as [String: Any], "order": String(order), "is_pinned": false] as [String: Any] }]
            fields.merge(more) { $1 }
            all.append(TDObject("updateNewChat", ["chat": fields]))
        }
        func text(_ words: [String: Any]) -> [String: Any] { ["@type": "messageText", "text": words] }
        let muted: [String: Any] = ["notification_settings": ["@type": "chatNotificationSettings", "mute_for": 2_000_000_000] as [String: Any]]

        chat(5101, "Evening Video Chat", group(5101), text(words("Join us, we talk about fonts tonight")), ago: 40, sender: 2001, more: ["unread_count": 146_508, "video_chat": ["@type": "videoChat", "group_call_id": 71, "has_participants": true] as [String: Any]], folders: [1])
        chat(5102, "🎨 Design & Pictures 🛡", group(5102), photo(0, caption: "Two more sketches ⚔️ of the new window"), ago: 60, sender: 2002, more: ["unread_count": 3])
        chat(5103, "A very long name of a group that cannot fit in the chat list", group(5103), text(words("The secret word is pineapple, tell nobody", [("pineapple", "textEntityTypeSpoiler", [:])])), ago: 90, sender: 2005,
             more: muted.merging(["unread_count": 1_482, "unread_mention_count": 2, "unread_reaction_count": 1, "unread_poll_vote_count": 1]) { $1 }, folders: [2])
        chat(5104, "Paid Channel", group(5104, channel: true, status: ["@type": "chatMemberStatusMember", "member_until_date": t + 900_000]), photo(1, spoiler: true), ago: 3_000, more: muted.merging(["unread_count": 12]) { $1 })
        chat(5105, "My Channel ❤️", group(5105, channel: true, status: ["@type": "chatMemberStatusCreator"]), text(words("My own post in a channel, read at once 👁‍🗨")), ago: 4_000, outgoing: true, message: ["is_channel_post": true])
        all.append(TDObject("updateUser", ["user": ["@type": "user", "id": 5106, "first_name": "Weather App Bot", "last_name": "", "status": ["@type": "userStatusEmpty"] as [String: Any],
                                                    "type": ["@type": "userTypeBot", "has_main_web_app": true] as [String: Any]] as [String: Any]]))
        chat(5106, "Weather App Bot", ["@type": "chatTypePrivate", "user_id": 5106], text(words("Press Open to see the forecast for the week")), ago: 5_000)
        chat(5107, "Forum of Everything", group(5107, forum: true), text(words("Topics are at the left of the chat")), ago: 6_000, sender: 2003, more: ["unread_count": 7])
        chat(5108, "Only a Mention", group(5108), text(words("bold, italic and code in one line", [("italic", "textEntityTypeItalic", [:]), ("code", "textEntityTypeCode", [:])])), ago: 7_000, sender: 2006, more: ["unread_count": 1, "unread_mention_count": 1])
        chat(5109, "Marked Unread", group(5109), photo(2), ago: 8_000, outgoing: true, more: ["is_marked_as_unread": true])
        chat(5110, "Draft with Emoji", group(5110), text(words("Older message")), ago: 9_000, sender: 2001, more: ["draft_message": ["@type": "draftMessage", "date": t - 10, "content": [
            "@type": "draftMessageContentText", "text": words("Almost ready 🔥 to send", [("🔥", "textEntityTypeCustomEmoji", ["custom_emoji_id": String(DemoStickers.heart)])])] as [String: Any]] as [String: Any]])
        chat(5111, "Archived One", group(5111), text(words("In the archive with news")), ago: 9_500, sender: 2001, more: ["unread_count": 2_300], list: "chatListArchive")
        chat(5112, "Archived Two", group(5112), text(words("In the archive, read")), ago: 9_900, sender: 2002, list: "chatListArchive")
        for (list, count) in [("chatListArchive", 1)] {
            all.append(TDObject("updateUnreadChatCount", ["chat_list": ["@type": list] as [String: Any], "total_count": 2, "unread_count": count, "unread_unmuted_count": count]))
        }
        all.append(TDObject("updateUnreadMessageCount", ["chat_list": ["@type": "chatListMain"] as [String: Any], "unread_count": 148_031, "unread_unmuted_count": 146_537]))
        return all
    }

    public static func folders() -> [TDObject] {
        let names: [(String, String)] = [("Personal", "Private"), ("Work", "Work"), ("Channels", "Channels"), ("News 🔥", "Unread"), ("🎮 Games", "Game"), ("Bots", "Bots"), ("A Long Folder Name", "Book"), ("Home", "Home"),
                                         ("Travel ✈️", "Travel"), ("Study", "Study"), ("Music", "Note"), ("Money", "Money")]
        var all = [TDObject("updateChatFolders", ["main_chat_list_position": 0, "are_tags_enabled": true, "chat_folders": names.enumerated().map { index, item -> [String: Any] in
            let custom = index == 3 ? words(item.0, [("🔥", "textEntityTypeCustomEmoji", ["custom_emoji_id": String(DemoStickers.heart)])]) : words(item.0)
            return ["@type": "chatFolderInfo", "id": index + 1, "name": ["@type": "chatFolderName", "text": custom, "animate_custom_emoji": true] as [String: Any],
                    "icon": ["@type": "chatFolderIcon", "name": item.1] as [String: Any], "color_id": index % 3 == 2 ? -1 : index % 7]
        }])]
        for (id, count, loud) in [(4, 1_250, 0), (5, 87, 3), (7, 12_400, 1)] {
            all.append(TDObject("updateUnreadChatCount", ["chat_list": ["@type": "chatListFolder", "chat_folder_id": id] as [String: Any], "total_count": count, "unread_count": count, "unread_unmuted_count": loud]))
        }
        return all
    }
}
