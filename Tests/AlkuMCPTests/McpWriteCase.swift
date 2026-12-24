import AlkuCore
@testable import AlkuLoom
@testable import AlkuMCP
import Foundation
import TDClient
import XCTest

/// The pretend account with what the changing tools need: the user owns a group, a channel, a forum, a small group and a bot.
@MainActor
class McpWriteCase: McpCase {
    static let channel: Int64 = -1_000_000_000_021, forum: Int64 = -1_000_000_000_022, small: Int64 = -23, bot: Int64 = 11
    /// What the window was told to do, and what it answers.
    var performed: [(name: String, fields: [String: Any])] = []
    var files: URL!
    /// These tests are about changes, marking as read among them.
    override var mayTell: Bool { true }

    override func setUp() async throws {
        try await super.setUp()
        files = folder.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        account.store.apply(TDObject("updateOption", ["name": "is_newsfeed_available", "value": ["@type": "optionValueBoolean", "value": true] as [String: Any]]))
        server.on("getNewsfeedInterestCategories", TDObject("newsfeedInterestCategories", ["categories": [
            ["@type": "newsfeedInterestCategory", "id": 1, "title": "Science", "emoji": "🔬", "custom_emoji_id": "0"], ["@type": "newsfeedInterestCategory", "id": 2, "title": "Sport", "emoji": "⚽️", "custom_emoji_id": "0"],
        ] as [[String: Any]], "selected_category_ids": [2]]))
        service.exportFolder = files.resolvingSymlinksInPath().appendingPathComponent("exports").path
        service.inlineAnswers["claude-code|\(Self.bot)|q"] = Self.inline
        server.on("getStarTransactions", TDObject("starTransactions", ["star_amount": ["@type": "starAmount", "star_count": 150, "nanostar_count": 0] as [String: Any], "next_offset": "", "transactions": [
            ["@type": "starTransaction", "id": "=t1", "star_amount": ["@type": "starAmount", "star_count": 25, "nanostar_count": 500_000_000] as [String: Any], "is_refund": false, "date": 1_700_000_000,
             "type": ["@type": "starTransactionTypePaidMessageReceive", "sender_id": ["@type": "messageSenderUser", "user_id": 5] as [String: Any], "message_count": 1] as [String: Any]] as [String: Any],
            ["@type": "starTransaction", "id": "t2", "star_amount": ["@type": "starAmount", "star_count": -5, "nanostar_count": 0] as [String: Any], "is_refund": false, "date": 1_699_000_000,
             "type": ["@type": "starTransactionTypePaidMessageSend", "chat_id": 6, "message_count": 1] as [String: Any]] as [String: Any],
        ]]))
        people()
        contents()
        lists()
        for name in ["applySettings", "setAppearance", "setLanguage", "savedMessagesView", "setTranslation", "player_control", "exportChat", "doNotTranslate", "language", "appearance", "translation"] {
            service.host.actions[name] = { [unowned self] fields in
                performed.append((name, fields))
                switch name {
                case "appearance": return ["theme": "nightAccent"]
                case "language": return ["language": "en", "available": [["code": "en", "title": "English", "native": "English"], ["code": "de", "title": "German", "native": "Deutsch"]]]
                case "translation": return ["chat_language": "de", "translate_to": "en", "translating": false, "tone": "neutral", "bar_hidden": false]
                case "doNotTranslate": return ["languages": ["en"]]
                default: return [:]
                }
            }
        }
    }

    /// What changed something, or would tell somebody.
    var changes: [TDObject] { server.requests.filter { !McpChange.onlyReads($0) } }
    /// Files made for AI tools.
    var saved: [(name: String, text: String)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: service.exportFolder)) ?? []
        return names.sorted().map { ($0, (try? String(contentsOfFile: service.exportFolder + "/" + $0, encoding: .utf8)) ?? "") }
    }
    /// The window's actions that change something.
    var actions: [(name: String, fields: [String: Any])] { performed.filter { !["language", "appearance", "translation"].contains($0.name) && !($0.name == "doNotTranslate" && $0.fields.isEmpty) } }

    func write(_ name: String, _ bytes: Data) -> String {
        let path = files.appendingPathComponent(name).path
        try! bytes.write(to: URL(fileURLWithPath: path))
        // Its real path: the folder of temporary files may be a link.
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    /// A 512 × 512 picture.
    func picture(_ name: String = "picture.jpg") -> String {
        let made = OutgoingFile.jpeg(PhotoPicture(pixels: [UInt8](repeating: 200, count: 512 * 512 * 4), width: 512, height: 512)!, box: 512)!
        return write(name, try! Data(contentsOf: URL(fileURLWithPath: made)))
    }

    // MARK: Fixtures

    static let inline = TDObject("inlineQueryResults", ["inline_query_id": "70", "results": [["@type": "inlineQueryResultArticle", "id": "r1", "title": "First", "description": ""] as [String: Any]]])

    func update(_ type: String, _ fields: [String: Any]) { account.client.onUpdate?(TDObject(type, fields)) }

    private func user(_ id: Int64, _ name: String, _ username: String, _ more: [String: Any] = [:]) -> [String: Any] {
        ["@type": "user", "id": id, "first_name": name, "last_name": "", "is_contact": true, "phone_number": id == 5 ? "15550005" : "", "status": ["@type": "userStatusRecently"], "type": ["@type": "userTypeRegular"],
         "usernames": ["@type": "usernames", "active_usernames": [username], "disabled_usernames": [String]()] as [String: Any]].merging(more) { $1 }
    }

    private func people() {
        let me = user(1, "Me", "myself", ["is_premium": true, "accent_color_id": 3, "profile_accent_color_id": -1, "usernames": ["@type": "usernames", "active_usernames": ["myself", "second"], "disabled_usernames": ["third"], "editable_username": "myself"] as [String: Any]])
        let anna = user(5, "Anna", "anna_b"), helper = user(Self.bot, "Helper", "helper_bot", ["type": ["@type": "userTypeBot", "can_be_edited": true] as [String: Any], "is_contact": false])
        let clara = user(8, "Clara", "clara_c")
        for one in [me, anna, helper, clara] { update("updateUser", ["user": one]) }
        server.on("getMe", TDObject("user", me))
        server.on("getUser") { request in TDObject("user", [1: me, 5: anna, 8: clara, Self.bot: helper][request.int("user_id") ?? 0] ?? [:]) }
        func supergroup(_ id: Int64, _ name: String, _ more: [String: Any] = [:]) -> [String: Any] {
            ["@type": "supergroup", "id": id, "member_count": 40, "is_forum": false, "is_channel": false, "status": ["@type": "chatMemberStatusCreator", "is_member": true] as [String: Any],
             "usernames": ["@type": "usernames", "active_usernames": [name], "disabled_usernames": ["old_\(name)"], "editable_username": name] as [String: Any]].merging(more) { $1 }
        }
        let groups = [9: supergroup(9, "porting"), 21: supergroup(21, "my_news", ["is_channel": true]), 22: supergroup(22, "my_forum", ["is_forum": true])]
        for group in groups.values { update("updateSupergroup", ["supergroup": group]) }
        server.on("getSupergroup") { request in TDObject("supergroup", groups[Int(request.int("supergroup_id") ?? 0)] ?? [:]) }
        update("updateBasicGroup", ["basic_group": ["@type": "basicGroup", "id": 23, "member_count": 3, "is_active": true, "status": ["@type": "chatMemberStatusCreator", "is_member": true] as [String: Any]] as [String: Any]])
        chat(Self.channel, "My News", type: ["@type": "chatTypeSupergroup", "supergroup_id": 21, "is_channel": true], order: 25)
        chat(Self.forum, "My Forum", type: ["@type": "chatTypeSupergroup", "supergroup_id": 22, "is_channel": false], order: 24)
        chat(Self.small, "Small Group", type: ["@type": "chatTypeBasicGroup", "basic_group_id": 23], order: 23)
        chat(Self.bot, "Helper", private: Self.bot, order: 22)
        chat(8, "Clara", private: 8, order: 21)
        let allowed = ["send_basic_messages", "send_audios", "send_documents", "send_photos", "send_videos", "send_video_notes", "send_voice_notes", "send_polls", "send_other_messages", "add_link_previews", "react_to_messages", "edit_tag", "change_info", "invite_users", "pin_messages", "create_topics"]
        for id in [Self.group, Self.forum, Self.small] { update("updateChatPermissions", ["chat_id": id, "permissions": Dictionary(uniqueKeysWithValues: allowed.map { ("can_" + $0, true as Any) }).merging(["@type": "chatPermissions"]) { $1 }]) }
        messages[Self.channel] = (1...20).map { message(Self.channel, Int64($0), "text \($0)", from: 5) }
        let folders = [(2, "Work"), (3, "Private"), (5, "Fun")].map { id, title in ["@type": "chatFolderInfo", "id": id, "name": ["@type": "chatFolderName", "text": text(title)] as [String: Any], "icon": ["@type": "chatFolderIcon", "name": "Work"]] as [String: Any] }
        update("updateChatFolders", ["chat_folders": folders, "main_chat_list_position": 0])
        server.on("getChatFolder", TDObject("chatFolder", ["name": ["@type": "chatFolderName", "text": text("Work")] as [String: Any], "included_chat_ids": [5, 6, Self.group], "pinned_chat_ids": [5], "include_groups": true]))
        server.on("getChat") { [unowned self] request in
            guard let raw = account.store.chats[request.int("chat_id") ?? 0]?.raw else { return TDObject("error", ["code": 404, "message": "Not Found"]) }
            return TDObject("chat", ["notification_settings": ["@type": "chatNotificationSettings", "use_default_mute_for": true, "mute_for": 0, "use_default_sound": true, "sound_id": "1", "use_default_show_preview": true, "show_preview": true] as [String: Any],
                                     "accent_color_id": 3, "profile_accent_color_id": -1, "can_be_deleted_for_all_users": true, "can_be_deleted_only_for_self": true].merging(raw.fields) { $1 })
        }
        server.on("getSupergroupFullInfo", TDObject("supergroupFullInfo", ["description": "About", "member_count": 40, "can_set_sticker_set": true, "is_all_history_available": false]))
        server.on("getUserFullInfo", TDObject("userFullInfo", ["gift_settings": ["@type": "giftSettings", "show_gift_button": false, "accepted_gift_types": ["@type": "acceptedGiftTypes", "unlimited_gifts": true, "limited_gifts": true, "upgraded_gifts": true, "gifts_from_channels": true, "premium_subscription": true] as [String: Any]] as [String: Any]]))
        server.on("getOwnedBots", TDObject("users", ["total_count": 1, "user_ids": [Self.bot]]))
        server.on("getChatMember") { request in
            var status: [String: Any] = ["@type": "chatMemberStatusMember"]
            switch request.object("member_id")?.int("user_id") {
            case 8: status = ["@type": "chatMemberStatusBanned"]
            case Self.bot: status = ["@type": "chatMemberStatusAdministrator", "can_be_edited": true, "rights": ["@type": "chatAdministratorRights", "can_pin_messages": true] as [String: Any]]
            default: break
            }
            return TDObject("chatMember", ["member_id": request.object("member_id")!.fields, "status": status])
        }
    }

    private func add(_ chat: Int64, _ id: Int64, _ content: [String: Any], from: Int64 = 1, more: [String: Any] = [:]) {
        messages[chat, default: []].append(message(chat, id, "", from: from, more: ["content": content, "is_outgoing": from == 1].merging(more) { $1 }))
    }
    private func text(_ text: String) -> [String: Any] { ["@type": "formattedText", "text": text, "entities": [Any]()] }
    static func file(_ id: Int, _ size: Int = 1000) -> [String: Any] { ["@type": "file", "id": id, "size": size] }

    private func contents() {
        func option(_ id: String, _ words: String) -> [String: Any] { ["@type": "pollOption", "id": id, "text": text(words)] }
        let poll: [String: Any] = ["@type": "messagePoll", "can_add_option": true, "poll": ["@type": "poll", "id": "1", "question": text("Lunch?"), "options": [option("a", "Yes"), option("b", "No")], "is_closed": false, "allows_multiple_answers": false, "type": ["@type": "pollTypeRegular"]] as [String: Any]]
        func task(_ id: Int, _ words: String) -> [String: Any] { ["@type": "checklistTask", "id": id, "text": text(words)] }
        let list: [String: Any] = ["@type": "messageChecklist", "list": ["@type": "checklist", "title": text("Trip"), "tasks": [task(1, "Tickets"), task(2, "Hotel")], "others_can_add_tasks": true, "can_add_tasks": true, "others_can_mark_tasks_as_done": true, "can_mark_tasks_as_done": true] as [String: Any]]
        add(5, 31, poll)
        add(5, 32, list)
        add(5, 33, ["@type": "messageSticker", "sticker": Self.sticker(7, "👍")], from: 5)
        add(5, 34, ["@type": "messageAnimation", "animation": ["@type": "animation", "animation": Self.file(8), "width": 10, "height": 10, "duration": 2] as [String: Any], "caption": text("")], from: 5)
        add(5, 35, ["@type": "messageAudio", "audio": ["@type": "audio", "audio": Self.file(9), "duration": 4, "title": "Song", "performer": "Band"] as [String: Any], "caption": text("")], from: 5)
        add(5, 36, ["@type": "messageText", "text": text("Pick")], from: 5, more: ["reply_markup": ["@type": "replyMarkupInlineKeyboard", "rows": [[
            ["@type": "inlineKeyboardButton", "text": "Go", "type": ["@type": "inlineKeyboardButtonTypeCallback", "data": "Z28="]] as [String: Any],
            ["@type": "inlineKeyboardButton", "text": "Pay", "type": ["@type": "inlineKeyboardButtonTypeBuy"]] as [String: Any],
        ]]] as [String: Any]])
        add(5, 37, ["@type": "messageLiveLocation", "location": ["@type": "liveLocation", "location": ["@type": "location", "latitude": 1.5, "longitude": 2.5] as [String: Any], "live_period": 0x7FFF_FFFF] as [String: Any], "expires_in": 0x7FFF_FFFF], more: ["date": Int(Date().timeIntervalSince1970) - 60])
        server.on("searchChatMessages", when: { $0.string("query") == "" }) { [unowned self] request in TDObject("foundChatMessages", ["messages": (messages[request.int("chat_id") ?? 0] ?? []).suffix(1).map(\.fields)]) }
        server.on("getMessageProperties", TDObject("messageProperties", ["can_be_edited": true, "can_be_deleted_for_all_users": true, "can_be_deleted_only_for_self": true, "can_be_forwarded": true, "can_be_copied": true, "can_be_pinned": true, "can_set_fact_check": true]))
        server.on("getChatScheduledMessages") { [unowned self] request in
            TDObject("messages", ["messages": [message(request.int("chat_id") ?? 0, 3, "later", from: 1, more: ["id": 77, "scheduling_state": ["@type": "messageSchedulingStateSendAtDate", "send_date": 2_000_000_000] as [String: Any]]).fields]])
        }
        // Sent at once, with a number of the server's.
        server.on("forwardMessages") { [unowned self] request in
            TDObject("messages", ["messages": request.ints("message_ids").map { message(request.int("chat_id") ?? 0, 0, "", from: 1, more: ["id": 40 << 20 + $0 & 0xFFFFF00000]).fields }])
        }
        server.on("sendInlineQueryResultMessage") { [unowned self] request in message(request.int("chat_id") ?? 0, 41, "", from: 1) }
    }

    static func sticker(_ file: Int, _ emoji: String, custom: String? = nil) -> [String: Any] {
        ["@type": "sticker", "id": "\(file)", "set_id": "50", "width": 512, "height": 512, "emoji": emoji, "format": ["@type": "stickerFormatWebp"], "sticker": Self.file(file),
         "full_type": custom.map { ["@type": "stickerFullTypeCustomEmoji", "custom_emoji_id": $0, "needs_repainting": false] as [String: Any] } ?? ["@type": "stickerFullTypeRegular"]]
    }

    private func lists() {
        func set(_ id: String, _ name: String, _ title: String, installed: Bool, custom: Bool = false) -> [String: Any] {
            ["@type": "stickerSet", "id": id, "name": name, "title": title, "is_installed": installed, "is_archived": false, "is_owned": true, "size": 1, "sticker_type": ["@type": custom ? "stickerTypeCustomEmoji" : "stickerTypeRegular"],
             "stickers": [Self.sticker(custom ? 13 : 12, "🔥", custom: custom ? "900" : nil)]]
        }
        let cats = set("50", "Cats", "Cats", installed: true), dogs = set("51", "Dogs", "Dogs", installed: true), birds = set("52", "Birds", "Birds", installed: false), glyphs = set("53", "Glyphs", "Glyphs", installed: false, custom: true)
        server.on("searchStickerSet") { request in TDObject("stickerSet", ["Cats": cats, "Dogs": dogs, "Birds": birds, "Glyphs": glyphs][request.string("name") ?? ""] ?? ["@type": "error"]) }
        server.on("getStickerSet", TDObject("stickerSet", cats))
        server.on("getInstalledStickerSets", TDObject("stickerSets", ["total_count": 2, "sets": [cats, dogs]]))
        server.on("getOwnedStickerSets", TDObject("stickerSets", ["total_count": 1, "sets": [cats]]))
        server.on("createNewStickerSet", TDObject("stickerSet", birds))
        server.on("getSuggestedStickerSetName", TDObject("text", ["text": "Suggested"]))
        for type in ["getStickers", "searchStickers", "getFavoriteStickers", "getRecentStickers"] { server.on(type, TDObject("stickers", ["stickers": [Self.sticker(12, "🔥")]])) }
        server.on("getCustomEmojiStickers", TDObject("stickers", ["stickers": [Self.sticker(13, "🔥", custom: "900")]]))
        server.on("getSavedAnimations", TDObject("animations", ["animations": [["@type": "animation", "animation": Self.file(8), "width": 10, "height": 10, "duration": 2] as [String: Any]]]))
        server.on("getUserProfileAudios", TDObject("audios", ["total_count": 0, "audios": [Any]()]))
        server.on("searchFileDownloads", TDObject("foundFileDownloads", ["files": [["@type": "fileDownload", "file_id": 9, "message": messages[5]!.first { $0.int("id") == 35 << 20 }!.fields] as [String: Any]]]))

        server.on("getForumTopic") { [unowned self] request in
            let id = request.int("forum_topic_id") ?? 0
            guard id == 4 else { return TDObject("error", ["code": 404, "message": "Not Found"]) }
            return TDObject("forumTopic", ["unread_count": 2, "is_pinned": false, "last_message": message(Self.forum, 20, "last", from: 5).fields, "info": ["@type": "forumTopicInfo", "chat_id": Self.forum, "forum_topic_id": 4, "name": "Ideas", "is_general": false, "is_closed": false] as [String: Any]])
        }
        server.on("createForumTopic", TDObject("forumTopicInfo", ["forum_topic_id": 6, "name": "New"]))
        server.on("createChatFolder", TDObject("chatFolderInfo", ["id": 4]))
        server.on("getChatsForChatFolderInviteLink", TDObject("chats", ["total_count": 1, "chat_ids": [Self.group]]))
        server.on("createChatFolderInviteLink", TDObject("chatFolderInviteLink", ["invite_link": "https://t.me/addlist/new", "name": "", "chat_ids": [Self.group]]))
        server.on("getChatFolderInviteLinks", TDObject("chatFolderInviteLinks", ["invite_links": [["@type": "chatFolderInviteLink", "invite_link": "https://t.me/addlist/abc", "name": "", "chat_ids": [Self.group]] as [String: Any]]]))
        server.on("checkChatFolderInviteLink", TDObject("chatFolderInviteLinkInfo", ["chat_folder_info": ["@type": "chatFolderInfo", "id": 0, "name": ["@type": "chatFolderName", "text": text("Shared")] as [String: Any]] as [String: Any], "missing_chat_ids": [Self.channel], "added_chat_ids": [Int64]()]))
        func link(_ name: String, revoked: Bool = false) -> [String: Any] {
            ["@type": "chatInviteLink", "invite_link": "https://t.me/+\(name)", "name": name, "creator_user_id": 1, "date": 1_700_000_000, "expiration_date": 0, "member_limit": 5, "member_count": 1, "creates_join_request": false, "is_primary": false, "is_revoked": revoked]
        }
        server.on("getChatInviteLinks") { request in TDObject("chatInviteLinks", ["total_count": 1, "invite_links": [request.bool("is_revoked") ? link("gone", revoked: true) : link("press")]]) }
        for type in ["createChatInviteLink", "editChatInviteLink"] { server.on(type, TDObject("chatInviteLink", link("made"))) }
        server.on("revokeChatInviteLink", TDObject("chatInviteLinks", ["total_count": 1, "invite_links": [link("press", revoked: true)]]))
        server.on("getChatJoinRequests", TDObject("chatJoinRequests", ["total_count": 1, "requests": [["@type": "chatJoinRequest", "user_id": 8, "date": 1_700_000_000, "bio": ""] as [String: Any]]]))
        server.on("getAvailableChatBoostSlots", TDObject("chatBoostSlots", ["slots": [["@type": "chatBoostSlot", "slot_id": 1, "currently_boosted_chat_id": 0, "cooldown_until_date": 0] as [String: Any]]]))
        server.on("getChatAvailableMessageSenders", TDObject("chatMessageSenders", ["senders": [
            ["@type": "chatMessageSender", "sender": ["@type": "messageSenderUser", "user_id": 1] as [String: Any], "needs_premium": false] as [String: Any],
            ["@type": "chatMessageSender", "sender": ["@type": "messageSenderChat", "chat_id": Self.channel] as [String: Any], "needs_premium": false] as [String: Any],
        ]]))
        for type in ["createNewSupergroupChat", "createNewBasicGroupChat"] { server.on(type, type.contains("Basic") ? TDObject("createdBasicGroupChat", ["chat_id": Self.small]) : TDObject("chat", ["id": Self.channel, "title": "New", "type": ["@type": "chatTypeSupergroup", "supergroup_id": 21] as [String: Any]])) }
        server.on("addChatMember", TDObject("failedToAddMembers", ["failed_to_add_members": [Any]()]))
        server.on("addChatMembers", TDObject("failedToAddMembers", ["failed_to_add_members": [Any]()]))
        server.on("upgradeBasicGroupChatToSupergroupChat", TDObject("chat", ["id": Self.forum, "title": "Small Group", "type": ["@type": "chatTypeSupergroup", "supergroup_id": 22] as [String: Any]]))
        server.on("joinChat", TDObject("chatJoinResultSuccess", ["chat_id": Self.channel]))
        server.on("joinChatByInviteLink", TDObject("chatJoinResultSuccess", ["chat_id": Self.channel]))
        server.on("checkChatInviteLink", TDObject("chatInviteLinkInfo", ["chat_id": 0, "title": "Book Club", "member_count": 12, "creates_join_request": false, "is_public": false]))
        server.on("getInlineQueryResults", Self.inline)
        server.on("getCallbackQueryAnswer", TDObject("callbackQueryAnswer", ["text": "Done", "show_alert": false, "url": ""]))
        server.on("getSavedMessagesTags", TDObject("savedMessagesTags", ["tags": [["@type": "savedMessagesTag", "tag": ["@type": "reactionTypeEmoji", "emoji": "👍"], "label": "", "count": 1] as [String: Any]]]))
        server.on("getMessageImportConfirmationText", TDObject("text", ["text": "Import?"]))
        server.on("getMessageFileType", TDObject("messageFileTypePrivate", ["name": "Anna"]))
        server.on("searchCallMessages") { [unowned self] _ in
            TDObject("foundMessages", ["total_count": 1, "messages": [message(5, 12, "", from: 5, more: ["content": ["@type": "messageCall", "is_video": false, "duration": 3] as [String: Any]]).fields], "next_offset": ""])
        }
        server.on("getTopChats", TDObject("chats", ["total_count": 1, "chat_ids": [5]]))
        server.on("getArchiveChatListSettings", TDObject("archiveChatListSettings", ["archive_and_mute_new_chats_from_unknown_users": false, "keep_unmuted_chats_archived": false, "keep_chats_from_folders_archived": false]))
        server.on("getDefaultMessageAutoDeleteTime", TDObject("messageAutoDeleteTime", ["time": 0]))
        server.on("reportChat") { request in
            (request.string("option_id") ?? "").isEmpty ? TDObject("reportChatResultOptionRequired", ["title": "Why?", "options": [["@type": "reportOption", "id": "c3BhbQ==", "text": "Spam"]]]) : TDObject("reportChatResultOk")
        }
        update("updateEmojiChatThemes", ["chat_themes": [["@type": "emojiChatTheme", "name": "🏠"]]])
        update("updateActiveEmojiReactions", ["emojis": ["👍", "🔥"]])
        update("updateDefaultReactionType", ["reaction_type": ["@type": "reactionTypeEmoji", "emoji": "👍"]])
        update("updateReactionNotificationSettings", ["notification_settings": ["@type": "reactionNotificationSettings", "message_reaction_source": ["@type": "reactionNotificationSourceAll"], "story_reaction_source": ["@type": "reactionNotificationSourceAll"], "poll_vote_source": ["@type": "reactionNotificationSourceAll"], "sound_id": "0", "show_preview": true] as [String: Any]])
        server.on("getCloseFriends", TDObject("users", ["total_count": 1, "user_ids": [5]]))
        server.on("getUserPrivacySettingRules", TDObject("userPrivacySettingRules", ["rules": [["@type": "userPrivacySettingRuleAllowContacts"]]]))
        server.on("getNewChatPrivacySettings", TDObject("newChatPrivacySettings", ["allow_new_chats_from_unknown_users": true, "incoming_paid_message_star_count": 0]))
        server.on("checkChatUsername", TDObject("checkChatUsernameResultOk"))
        server.on("getSuitablePersonalChats", TDObject("chats", ["total_count": 1, "chat_ids": [Self.channel]]))
        func photo(_ id: String) -> [String: Any] { ["@type": "chatPhoto", "id": id, "added_date": 1_700_000_000, "sizes": [Any]()] }
        server.on("getUserProfilePhotos", TDObject("chatPhotos", ["total_count": 2, "photos": [photo("61"), photo("62")]]))
        server.on("searchBackground", TDObject("background", ["id": "33", "name": "slugslug", "is_default": false, "is_dark": false, "type": ["@type": "backgroundTypeWallpaper", "is_blurred": false, "is_moving": false] as [String: Any]]))
        // Quick replies come with updates.
        func shortcut(_ id: Int, _ name: String) { server.push(TDObject("updateQuickReplyShortcut", ["shortcut": ["@type": "quickReplyShortcut", "id": id, "name": name, "message_count": 1, "first_message": ["@type": "quickReplyMessage", "id": 1, "content": ["@type": "messageText", "text": text("Hi there")] as [String: Any]] as [String: Any]] as [String: Any]])) }
        server.on("loadQuickReplyShortcuts") { _ in shortcut(1, "thanks"); return TDObject("ok") }
        server.on("addQuickReplyShortcutMessage") { request in shortcut(2, request.string("shortcut_name") ?? ""); return TDObject("quickReplyMessage", ["id": 2]) }
        let business: [String: Any] = ["@type": "businessChatLink", "link": "https://t.me/m/abc", "title": "Shop", "text": text("Hello"), "view_count": 0]
        server.on("getBusinessChatLinks", TDObject("businessChatLinks", ["links": [business]]))
        for type in ["createBusinessChatLink", "editBusinessChatLink"] { server.on(type, TDObject("businessChatLink", business)) }
        server.on("getBusinessConnectedBot", TDObject("businessConnectedBot", ["bot_user_id": Self.bot]))
        server.on("getStory") { request in
            TDObject("story", ["id": request.int("story_id") ?? 0, "poster_chat_id": request.int("story_poster_chat_id") ?? 0, "date": 1_700_000_000, "caption": ["@type": "formattedText", "text": "Sea", "entities": [Any]()] as [String: Any], "can_be_replied": true, "can_be_edited": true, "can_be_deleted": true, "can_toggle_is_posted_to_chat_page": true, "can_be_forwarded": true,
                               "content": ["@type": "storyContentPhoto"]])
        }
        server.on("canPostStory", TDObject("canPostStoryResultOk", ["story_count": 3]))
        server.on("getChatStoryAlbums", TDObject("storyAlbums", ["albums": [["@type": "storyAlbum", "id": 2, "name": "Trips"] as [String: Any]]]))
        server.on("createStoryAlbum", TDObject("storyAlbum", ["id": 3, "name": "New"]))
        server.on("getStoryAlbumStories", TDObject("stories", ["total_count": 0, "stories": [Any]()]))
        update("updateStoryStealthMode", ["active_until_date": 0, "cooldown_until_date": 0])
        server.on("getScopeNotificationSettings", TDObject("scopeNotificationSettings", ["mute_for": 0, "sound_id": "1", "show_preview": true, "use_default_mute_stories": true, "mute_stories": false, "story_sound_id": "1", "show_story_poster": true, "disable_pinned_message_notifications": false, "disable_mention_notifications": false]))
        let sound: [String: Any] = ["@type": "notificationSound", "id": "80", "duration": 2, "date": 1, "title": "Ding", "data": "", "sound": Self.file(80)]
        server.on("getSavedNotificationSounds", TDObject("notificationSounds", ["notification_sounds": [sound]]))
        server.on("addSavedNotificationSound", TDObject("notificationSound", sound))
        func used(_ chat: Int64) -> [String: Any] { ["@type": "storageStatisticsByChat", "chat_id": chat, "size": 3000, "count": 2, "by_file_type": [["@type": "storageStatisticsByFileType", "file_type": ["@type": "fileTypePhoto"], "size": 2000, "count": 1] as [String: Any], ["@type": "storageStatisticsByFileType", "file_type": ["@type": "fileTypeSecret"], "size": 1000, "count": 1] as [String: Any]]] }
        server.on("getStorageStatistics", TDObject("storageStatistics", ["size": 6000, "count": 4, "by_chat": [used(5), used(6)]]))
        server.on("getNetworkStatistics", TDObject("networkStatistics", ["since_date": 1_700_000_000, "entries": [["@type": "networkStatisticsEntryFile", "file_type": ["@type": "fileTypePhoto"], "sent_bytes": 10, "received_bytes": 20] as [String: Any]]]))
        account.store.apply(TDObject("updateCommunity", ["community": ["@type": "community", "id": 30, "name": "Makers", "status": ["@type": "communityMemberStatusCreator"], "are_chats_collapsed": false] as [String: Any]]))
        server.on("getJoinedCommunities", TDObject("communities", ["total_count": 1, "community_ids": [30]]))
        server.on("getCommunityFullInfo", TDObject("communityFullInfo", ["chats": [["@type": "communityChat", "chat_id": Self.group, "is_hidden": false] as [String: Any]]]))
        server.on("getCommunityAddChatRequests", TDObject("communityAddChatRequests", ["requests": [["@type": "communityAddChatRequest", "chat_id": Self.group, "user_id": 5, "date": 1_700_000_000] as [String: Any]]]))
        server.on("createCommunity", TDObject("community", ["id": 31, "name": "New"]))
    }
}
