import AlkuCore
@testable import AlkuLoom
@testable import AlkuMCP
import Foundation
import TDClient
import XCTest

/// The reading tools of Sources/AlkuMCP/Read. Every request is checked by the schema, and none may tell others (McpCase).
@MainActor
final class McpReadTests: McpCase {
    private var tools: [McpTool] { McpReadTools.groups.flatMap(\.tools) }
    private static let closed: [Int64] = [6, 777_000, secret, hidden]
    /// Words of the closed chats that must never be in an answer.
    private static let secrets = ["Boris", "boris_locked", "Hidden Plans", "Login code"]

    private func sent(_ type: String) -> [TDObject] { server.requests.filter { $0.type == type } }
    private func list(_ result: [String: Any], _ key: String) -> [[String: Any]] { result[key] as? [[String: Any]] ?? [] }
    private func person(_ id: Int64) -> [String: Any] { ["@type": "messageSenderUser", "user_id": id] }
    private func words(_ text: String) -> [String: Any] { ["@type": "formattedText", "text": text, "entities": [Any]()] }
    private func assertClean(_ value: Any, _ what: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let all = text(value)
        for word in Self.secrets { XCTAssertFalse(all.contains(word), "\(what) gave “\(word)”: \(all.prefix(400))", file: file, line: line) }
    }

    private func makeAdmin() {
        account.store.apply(TDObject("updateSupergroup", ["supergroup": [
            "@type": "supergroup", "id": 9, "member_count": 40, "status": ["@type": "chatMemberStatusAdministrator", "rights": ["@type": "chatAdministratorRights", "can_manage_chat": true, "can_invite_users": true] as [String: Any]] as [String: Any],
            "usernames": ["@type": "usernames", "active_usernames": ["porting"]] as [String: Any],
        ] as [String: Any]]))
    }

    private func put(_ chat: Int64, _ id: Int64, _ content: [String: Any], from: Int64 = 5, more: [String: Any] = [:]) {
        messages[chat]?.append(message(chat, id, "", from: from, more: ["content": content].merging(more) { $1 }))
    }

    private func file(_ id: Int, _ path: String? = nil) -> [String: Any] {
        ["@type": "file", "id": id, "size": 1000, "expected_size": 1000, "local": ["@type": "localFile", "path": path ?? "", "is_downloading_completed": path != nil, "is_downloading_active": path == nil, "downloaded_size": path == nil ? 250 : 1000] as [String: Any]]
    }

    private func document(_ id: Int, _ name: String, _ path: String? = nil) -> [String: Any] {
        ["@type": "messageDocument", "document": ["@type": "document", "file_name": name, "mime_type": "text/plain", "document": file(id, path)] as [String: Any], "caption": words("")]
    }

    // MARK: The whole set

    func testCatalogue() {
        XCTAssertEqual(Set(McpTool.all.map(\.name)).count, McpTool.all.count, "a name is there twice")
        XCTAssertEqual(tools.count, McpReadDefinitions.all.count, "a described tool is in no group")
        XCTAssertEqual(tools.filter { $0.kind != .reading }.map(\.name), ["batch"])
        for tool in tools { XCTAssertNotNil(McpToolGroup.of(tool.name)); XCTAssertTrue(JSONSerialization.isValidJSONObject(tool.definition), tool.name) }
    }

    /// Every tool that takes a chat or a person refuses the closed ones, and asks TDLib nothing about them.
    func testClosedChatsAreRefusedByEveryTool() async {
        func example(_ parameter: McpTool.Parameter) -> Any {
            switch parameter.value {
            case .text: return ["date": "2023-11-20", "to": "en"][parameter.name] ?? "text"
            case .number(let range): return range?.lowerBound ?? 5
            case .flag: return true
            case .numbers, .integers: return [5]
            case .texts(let all): return [all[0]]
            case .choice(let all): return all[0]
            case .id: return 5
            case .decimal(let range): return range?.lowerBound ?? 1
            case .strings: return ["text"]
            case .objects: return [[String: Any]]()
            case .numberChoice(let all): return all[0]
            // Only changing tools have the others.
            default: return "text"
            }
        }
        var tried = 0
        for tool in tools {
            for name in ["chat", "user", "channel", "bot"] where tool.parameters.contains(where: { $0.name == name }) {
                for id in Self.closed {
                    var arguments: [String: Any] = [:]
                    for item in tool.parameters where tool.required.contains(item.name) { arguments[item.name] = item.name == "chat" || item.name == "user" ? String(Self.group) : example(item) }
                    if tool.name == "search_stories" { arguments["hashtag"] = "sea" }
                    arguments[name] = String(id)
                    let before = server.requests.count, answer = await raw(tool.name, arguments)
                    XCTAssertEqual(answer["ok"] as? Bool, false, "\(tool.name) answered about \(id): \(answer)")
                    XCTAssertTrue((answer["error"] as? String ?? "").contains("closed to AI tools"), "\(tool.name) \(name) \(id): \(answer["error"] ?? "")")
                    for request in server.requests.dropFirst(before) { XCTAssertFalse(request.json().contains(String(id)), "\(tool.name) asked \(request.type) about \(id)") }
                    tried += 1
                }
            }
        }
        XCTAssertGreaterThan(tried, 150)
    }

    /// Hidden chats (HiddenChats): no tool names one, finds one or asks TDLib about one, by its id, its name or its link; while their
    /// space is open the tools are closed altogether.
    func testHiddenChatsDoNotExistForTools() async {
        XCTAssertTrue(account.hidden.hide([5, Self.group]))
        // The server knows the group by its name; the veil answers for it.
        server.on("searchPublicChat", TDObject("chat", ["id": Self.group, "title": "Linux Porting", "type": ["@type": "chatTypeSupergroup", "supergroup_id": 9, "is_channel": false]]))
        server.reset()
        let lists = await text([call("list_chats"), call("list_folders"), call("unread_chats"), call("unread_count")])
        for word in ["Anna", "anna_b", "Linux Porting", "porting", String(Self.group)] { XCTAssertFalse(lists.contains(word), "\(word) in \(lists.prefix(600))") }
        for chat in ["5", String(Self.group), "@anna_b", "Anna", "Linux Porting", "https://t.me/porting"] {
            let refused = await refusal("read_messages", ["chat": chat])
            XCTAssertFalse(refused.contains("closed to AI tools"), "\(chat): that it is hidden is not told: \(refused)")
        }
        XCTAssertTrue(server.requests("getChatHistory").isEmpty)
        account.hidden.enter([5])
        for tool in tools { let answer = await refusal(tool.name, [:]); XCTAssertTrue(answer.contains("locked with its passcode"), "\(tool.name): \(answer)") }
        account.hidden.leave()
        let after = await text(call("list_chats"))
        XCTAssertFalse(after.contains("Anna"))
    }

    func testSwitchAndLockCloseTheNewTools() async {
        service.settings.reads = false
        for tool in tools where tool.kind == .reading { let answer = await refusal(tool.name, [:]); XCTAssertTrue(answer.contains("Reading is off"), "\(tool.name): \(answer)") }
        service.settings.reads = true
        isLocked = true
        for tool in tools { let answer = await refusal(tool.name, [:]); XCTAssertTrue(answer.contains("locked with its passcode"), "\(tool.name): \(answer)") }
        XCTAssertTrue(server.requests.isEmpty)
    }

    // MARK: Members

    func testMembers() async {
        let members = [5, 6, 777_000].map { ["@type": "chatMember", "member_id": person($0), "status": ["@type": "chatMemberStatusMember"]] as [String: Any] }
        server.on("getSupergroupMembers", TDObject("chatMembers", ["total_count": 3, "members": members]))
        let answer = await call("chat_members", ["chat": "@porting"])
        XCTAssertEqual(list(answer, "members").compactMap { $0["id"] as? String }, ["5"])
        assertClean(answer)
        XCTAssertEqual(sent("getSupergroupMembers").first?.int("supergroup_id"), 9)
        XCTAssertEqual(sent("getSupergroupMembers").first?.object("filter")?.type, "supergroupMembersFilterRecent")
        _ = await call("chat_members", ["chat": "@porting", "query": "an"])
        XCTAssertEqual(sent("getSupergroupMembers").last?.object("filter")?.string("query"), "an")
    }

    func testAdminLogHidesClosedPeople() async {
        let refused = await refusal("admin_log", ["chat": "@porting"])
        XCTAssertTrue(refused.contains("admins"), refused)
        makeAdmin()
        let code = message(Self.group, 3, "Login code: 999", from: 5, more: ["forward_info": ["@type": "messageForwardInfo", "date": 1, "origin": ["@type": "messageOriginUser", "sender_user_id": 777_000]] as [String: Any]])
        server.on("getChatEventLog", TDObject("chatEvents", ["events": [
            ["@type": "chatEvent", "id": "1", "date": 1_700_000_000, "member_id": person(6), "action": ["@type": "chatEventMemberJoined"]],
            ["@type": "chatEvent", "id": "2", "date": 1_700_000_000, "member_id": person(5), "action": ["@type": "chatEventMemberInvited", "user_id": 6]],
            ["@type": "chatEvent", "id": "3", "date": 1_700_000_000, "member_id": person(5), "action": ["@type": "chatEventMessageDeleted", "message": code.fields]],
        ] as [[String: Any]]]))
        let answer = await call("admin_log", ["chat": "@porting", "limit": 3])
        XCTAssertEqual(list(answer, "events").compactMap { $0["by"] as? String }, ["someone (hidden)", "Anna", "Anna"])
        XCTAssertEqual(list(answer, "events")[2]["action"] as? String, "deleted a message: (hidden)")
        assertClean(answer)
    }

    func testCommonGroupsAndBlockedLeaveOutClosedOnes() async {
        server.on("getGroupsInCommon", TDObject("chats", ["total_count": 2, "chat_ids": [Self.group, Self.hidden]]))
        let common = await call("common_groups", ["user": "@anna_b"])
        XCTAssertTrue(text(common).contains("Linux Porting"))
        assertClean(common)
        server.on("getBlockedMessageSenders", TDObject("messageSenders", ["total_count": 2, "senders": [person(5), person(6)]]))
        let blocked = await call("list_blocked")
        XCTAssertTrue(text(blocked).contains("Anna"))
        assertClean(blocked)
        XCTAssertEqual(sent("getBlockedMessageSenders").first?.object("block_list")?.type, "blockListMain")
    }

    // MARK: Channels

    func testBoostsAndPublicSearch() async {
        server.on("getChatBoostStatus", TDObject("chatBoostStatus", ["level": 2, "boost_count": 12, "current_level_boost_count": 10, "next_level_boost_count": 20, "boost_url": "https://t.me/boost/porting"]))
        let boosts = await call("boost_status", ["chat": "@porting"])
        XCTAssertEqual((boosts["boosts_to_next_level"] as? NSNumber)?.intValue, 8)
        XCTAssertEqual(sent("getChatBoostStatus").first?.int("chat_id"), Self.group)
        server.on("searchPublicChats", TDObject("chats", ["total_count": 3, "chat_ids": [Self.group, 6, Self.hidden]]))
        let found = await call("search_public", ["query": "linux"])
        XCTAssertEqual(list(found, "results").count, 1)
        assertClean(found)
        server.on("getInactiveSupergroupChats", TDObject("chats", ["total_count": 2, "chat_ids": [Self.group, Self.hidden]]))
        assertClean(await call("inactive_chats"))
    }

    // MARK: Messages

    func testReactionsAndReceipts() async {
        messages[Self.group]?.append(message(Self.group, 30, "mine", from: 1, more: ["interaction_info": ["@type": "messageInteractionInfo", "reactions": ["@type": "messageReactions", "can_get_added_reactions": true, "reactions": [["@type": "messageReaction", "total_count": 2, "type": ["@type": "reactionTypeEmoji", "emoji": "👍"]] as [String: Any]]] as [String: Any]] as [String: Any]]))
        server.on("getMessageAddedReactions", TDObject("addedReactions", ["total_count": 2, "next_offset": "", "reactions": [5, 6].map { ["@type": "addedReaction", "type": ["@type": "reactionTypeEmoji", "emoji": "👍"], "sender_id": person($0), "date": 1_700_000_000] as [String: Any] }]))
        let reactions = await call("reaction_list", ["chat": "@porting", "message_id": 30])
        XCTAssertEqual(list(reactions, "people").compactMap { $0["name"] as? String }, ["Anna"])
        XCTAssertEqual((reactions["hidden"] as? NSNumber)?.intValue, 1)
        assertClean(reactions)
        server.on("getMessageProperties", TDObject("messageProperties", ["can_get_viewers": true]))
        server.on("getMessageViewers", TDObject("messageViewers", ["viewers": [5, 6].map { ["@type": "messageViewer", "user_id": $0, "view_date": 1_700_000_000] as [String: Any] }]))
        let read = await call("read_receipts", ["chat": "@porting", "message_id": 30])
        XCTAssertEqual(list(read, "read_by").count, 1)
        assertClean(read)
        XCTAssertEqual(sent("getMessageViewers").first?.int("message_id"), 30 << 20)
    }

    func testScheduledAndPolls() async {
        server.on("getChatScheduledMessages") { [unowned self] _ in TDObject("messages", ["messages": [message(5, 1, "later", from: 1, more: ["scheduling_state": ["@type": "messageSchedulingStateSendAtDate", "send_date": 1_900_000_000] as [String: Any]]).fields]]) }
        let scheduled = await call("scheduled_messages", ["chat": "@anna_b"])
        XCTAssertEqual(list(scheduled, "scheduled").first?["text"] as? String, "later")
        XCTAssertEqual(sent("getChatScheduledMessages").first?.int("chat_id"), 5)
        put(Self.group, 31, ["@type": "messagePoll", "poll": ["@type": "poll", "id": "1", "question": words("Which?"), "can_get_voters": true, "can_see_results": true, "total_voter_count": 2, "is_anonymous": false,
                                                               "options": [["@type": "pollOption", "text": words("A"), "voter_count": 2] as [String: Any]]] as [String: Any]])
        server.on("getPollVoters", TDObject("pollVoters", ["total_count": 2, "voters": [5, 6].map { ["@type": "pollVoter", "voter_id": person($0), "date": 1] as [String: Any] }]))
        let poll = await call("poll_voters", ["chat": "@porting", "message_id": 31])
        XCTAssertEqual(poll["question"] as? String, "Which?")
        XCTAssertTrue(text(poll).contains("Anna"))
        assertClean(poll)
    }

    func testLinksToClosedChatsStayClosed() async {
        server.on("getInternalLinkType", TDObject("internalLinkTypeMessage", ["url": "https://t.me/c/7/1"]))
        server.on("getMessageLinkInfo") { [unowned self] _ in TDObject("messageLinkInfo", ["chat_id": Self.hidden, "message": message(Self.hidden, 1, "plans", from: 5).fields]) }
        for tool in ["resolve_link", "open_in_app"] {
            let answer = await refusal(tool, ["link": "https://t.me/c/7/1"])
            XCTAssertTrue(answer.contains("closed to AI tools"), answer)
        }
        server.on("getInternalLinkType", TDObject("internalLinkTypeChatInvite", ["invite_link": "https://t.me/+abc"]))
        server.on("checkChatInviteLink", TDObject("chatInviteLinkInfo", ["chat_id": Self.hidden, "title": "Hidden Plans"]))
        for tool in ["resolve_link", "open_in_app"] {
            let answer = await refusal(tool, ["link": "https://t.me/+abc"])
            XCTAssertTrue(answer.contains("closed to AI tools"), answer)
        }
    }

    func testCodeInSavedMessagesStaysClosed() async {
        for tool in ["message_link", "read_receipts", "reaction_list", "summarize_message", "transcribe_voice", "download_media", "start_download", "open_media", "reveal_download", "translate"] {
            let answer = await refusal(tool, ["chat": "me", "message_id": 21].merging(tool == "translate" ? ["to": "en"] : [:]) { $1 })
            XCTAssertFalse(answer.contains("54321"), tool)
        }
        XCTAssertTrue(sent("translateMessageText").isEmpty && sent("summarizeMessage").isEmpty)
    }

    // MARK: Stories and stickers

    func testStories() async {
        server.on("getChatActiveStories", TDObject("chatActiveStories", ["chat_id": 5, "max_read_story_id": 0, "stories": [["@type": "storyInfo", "story_id": 4, "date": 1_700_000_000] as [String: Any]]]))
        server.on("getStory", TDObject("story", ["id": 4, "poster_chat_id": 5, "date": 1_700_000_000, "caption": words("Sea"), "content": ["@type": "storyContentPhoto"]]))
        let stories = await call("read_stories", ["chat": "@anna_b"])
        XCTAssertEqual(list(stories, "stories").first?["caption"] as? String, "Sea")
        XCTAssertTrue(sent("openStory").isEmpty, "the author would see it")
        server.on("getStoryInteractions", TDObject("storyInteractions", ["total_count": 2, "next_offset": "", "interactions": [5, 6].map { ["@type": "storyInteraction", "actor_id": person($0), "interaction_date": 1_700_000_000, "type": ["@type": "storyInteractionTypeView"]] as [String: Any] }]))
        let viewers = await call("story_viewers", ["id": 4])
        XCTAssertEqual(list(viewers, "viewers").count, 1)
        assertClean(viewers)
    }

    func testStickerSets() async {
        server.on("getInstalledStickerSets", TDObject("stickerSets", ["total_count": 1, "sets": [["@type": "stickerSetInfo", "id": "7", "title": "Cats", "name": "cats", "size": 12, "is_installed": true] as [String: Any]]]))
        server.on("searchStickerSets", TDObject("stickerSets", ["total_count": 0, "sets": [Any]()]))
        let sets = await call("sticker_sets")
        XCTAssertTrue(text(sets).contains("Cats"))
        XCTAssertEqual(sent("getInstalledStickerSets").first?.object("sticker_type")?.type, "stickerTypeRegular")
    }

    // MARK: The account

    func testStarsAndSessions() async {
        server.on("getStarTransactions", TDObject("starTransactions", ["star_amount": ["@type": "starAmount", "star_count": 150, "nanostar_count": 0] as [String: Any], "transactions": [Any](), "next_offset": ""]))
        let balance = await call("stars_balance")
        XCTAssertEqual((balance["stars"] as? NSNumber)?.intValue, 150)
        XCTAssertEqual(sent("getStarTransactions").first?.object("owner_id")?.int("user_id"), 1)
        server.on("getActiveSessions", TDObject("sessions", ["sessions": [["@type": "session", "id": "123456789012345", "is_current": true, "application_name": "AlkuGram", "api_id": 94_575, "device_model": "PC", "last_active_date": 1_700_000_000] as [String: Any]]]))
        let sessions = await call("active_sessions")
        XCTAssertTrue(text(sessions).contains("AlkuGram"))
        XCTAssertFalse(text(sessions).contains("94575") || text(sessions).contains("123456789012345"), "nothing a session can be named or made by")
    }

    func testCallsAndExceptionsLeaveOutClosedChats() async {
        let calls = [5, 6].map { message($0, 25, "", from: $0, more: ["content": ["@type": "messageCall", "is_video": false, "duration": 60] as [String: Any]]).fields }
        server.on("searchCallMessages", TDObject("foundMessages", ["total_count": 2, "messages": calls, "next_offset": ""]))
        let recent = await call("recent_calls")
        XCTAssertEqual(list(recent, "calls").count, 1)
        assertClean(recent)
        for id in [Self.group, Self.hidden] { account.store.apply(TDObject("updateChatNotificationSettings", ["chat_id": id, "notification_settings": ["@type": "chatNotificationSettings", "mute_for": 100_000_000, "use_default_mute_for": false] as [String: Any]])) }
        server.on("getChatNotificationSettingsExceptions", TDObject("chats", ["total_count": 2, "chat_ids": [Self.group, Self.hidden]]))
        assertClean(await call("notification_exceptions"))
        assertClean(await call("muted_chats"))
    }

    func testStorageNamesNoClosedChat() async {
        server.on("getStorageStatistics", TDObject("storageStatistics", ["size": 3000, "by_chat": [5, 6, Self.hidden].map { id in
            ["@type": "storageStatisticsByChat", "chat_id": id, "size": 1000, "count": 1, "by_file_type": [["@type": "storageStatisticsByFileType", "file_type": ["@type": "fileTypePhoto"], "size": 1000, "count": 1] as [String: Any]]] as [String: Any]
        }]))
        let usage = await call("storage_usage")
        XCTAssertEqual((usage["total_bytes"] as? NSNumber)?.intValue, 3000)
        XCTAssertEqual(list(usage, "chats").count, 1)
        assertClean(usage)
    }

    // MARK: Files

    func testDownloads() async {
        put(5, 40, document(9, "notes.txt", "/tmp/notes.txt"))
        server.on("getMessageProperties", TDObject("messageProperties", ["can_be_saved": true]))
        let loaded = await call("download_media", ["chat": "@anna_b", "message_id": 40])
        XCTAssertEqual(loaded["path"] as? String, "/tmp/notes.txt")
        XCTAssertTrue(sent("downloadFile").isEmpty)
        put(5, 41, document(10, "once.txt", "/tmp/once.txt"), more: ["self_destruct_type": ["@type": "messageSelfDestructTypeImmediately"]])
        let once = await refusal("download_media", ["chat": "@anna_b", "message_id": 41])
        XCTAssertTrue(once.contains("viewed once"), once)
        let entries = [5, 6].map { chat in ["@type": "fileDownload", "file_id": 9, "add_date": 1, "complete_date": 1_700_000_000, "message": message(chat, 40, "", from: chat, more: ["content": document(9, chat == 6 ? "Boris.txt" : "notes.txt")]).fields] as [String: Any] }
        server.on("searchFileDownloads") { request in TDObject("foundFileDownloads", ["files": request.bool("only_completed") ? entries : [], "next_offset": ""]) }
        let downloads = await call("downloads")
        XCTAssertEqual(list(downloads, "downloads").compactMap { $0["name"] as? String }, ["notes.txt"])
        assertClean(downloads)
        server.on("getMessageProperties", TDObject("messageProperties", ["can_be_saved": false]))
        let kept = await refusal("start_download", ["chat": "@anna_b", "message_id": 40])
        XCTAssertTrue(kept.contains("forbids"), kept)
    }

    // MARK: The window

    private func act(_ name: String, _ body: @escaping @MainActor ([String: Any]) -> [String: Any] = { _ in [:] }) -> () -> [[String: Any]] {
        final class Calls { var all: [[String: Any]] = [] }
        let calls = Calls()
        service.host.actions[name] = { calls.all.append($0); return body($0) }
        return { calls.all }
    }

    func testOpeningInTheWindow() async {
        let opened = act("openChat"), found = act("showSearch"), folder = act("showFolder")
        let answer = await call("open_chat", ["chat": "@anna_b", "message_id": 4])
        XCTAssertEqual((answer["message_id"] as? NSNumber)?.intValue, 4)
        XCTAssertEqual(opened().first?["chat"] as? Int64, 5)
        XCTAssertEqual(opened().first?["message"] as? Int64, 4 << 20)
        let missing = await refusal("open_chat", ["chat": "@anna_b", "message_id": 400])
        XCTAssertTrue(missing.contains("isn't in"), missing)
        _ = await call("show_search", ["query": "tea"])
        XCTAssertEqual(found().first?["query"] as? String, "tea")
        _ = await call("show_folder", ["folder": "Work"])
        XCTAssertEqual(folder().first?["folder"] as? Int64, 2)
        let locked = await refusal("show_folder", ["folder": "Private"])
        XCTAssertTrue(locked.contains("no folder"), locked)
        XCTAssertEqual(folder().count, 1)
    }

    func testLinksThatOnlyTheUserOpens() async {
        let opened = act("openLink")
        let kinds: [(String, [String: Any])] = [("internalLinkTypeAuthenticationCode", ["code": "12345"]), ("internalLinkTypeQrCodeAuthentication", [:]), ("internalLinkTypeProxy", [:]), ("internalLinkTypeOauth", ["url": "x"]), ("internalLinkTypeBotStart", ["bot_username": "b"]),
                                                ("internalLinkTypeStory", ["story_poster_username": "anna_b", "story_id": 1]), ("internalLinkTypeLanguagePack", ["language_pack_id": "x"]), ("internalLinkTypeMessageDraft", [:]), ("internalLinkTypeInvoice", ["invoice_name": "x"])]
        for (type, fields) in kinds {
            server.on("getInternalLinkType", TDObject(type, fields))
            let answer = await refusal("open_in_app", ["link": "tg://something"])
            XCTAssertTrue(answer.contains("can't open"), "\(type): \(answer)")
        }
        server.on("getInternalLinkType", TDObject("internalLinkTypeSettings", ["section": ["@type": "settingsSectionPrivacyAndSecurity", "subsection": "passcode"] as [String: Any]]))
        _ = await refusal("open_in_app", ["link": "tg://settings/privacy/passcode"])
        let outside = await refusal("open_in_app", ["link": "https://example.com/t.me"])
        XCTAssertTrue(outside.contains("only tg://"), outside)
        XCTAssertTrue(opened().isEmpty)
        server.on("getInternalLinkType", TDObject("internalLinkTypeSettings", ["section": ["@type": "settingsSectionAppearance", "subsection": ""] as [String: Any]]))
        _ = await call("open_in_app", ["link": "tg://settings/themes"])
        XCTAssertEqual(opened().count, 1)
    }

    func testCurrentScreen() async {
        _ = act("screen") { _ in ["screen": "chat", "chat": Self.group, "history": Self.group, "messages": [3 << 20, 4 << 20] as [Int64], "chats": [Self.group], "pane": true] }
        let answer = await call("current_screen")
        XCTAssertEqual(answer["screen"] as? String, "chat")
        XCTAssertEqual(ids(answer, "visible_messages"), [3, 4])
        for id in Self.closed {
            _ = act("screen") { _ in ["screen": "chat", "title": "Hidden Plans", "chat": id, "history": id, "messages": [3 << 20] as [Int64], "chats": [id], "pane": true] }
            let before = server.requests.count, closed = await call("current_screen")
            XCTAssertNil(closed["chat"])
            XCTAssertNil(closed["visible_messages"])
            assertClean(closed)
            XCTAssertEqual(server.requests.count, before)
        }
    }

    func testScreenshotOnlyOfOpenThings() async {
        var screen: [String: Any] = ["screen": "chat", "chat": 1 as Int64, "history": 1 as Int64, "messages": [3 << 20] as [Int64], "chats": [1] as [Int64], "pane": true, "state": "a"]
        _ = act("screen") { _ in screen }
        let taken = act("screenshot") { _ in ["path": "/run/x.png"] }
        let good = await call("screenshot")
        XCTAssertEqual(good["path"] as? String, "/run/x.png")
        XCTAssertEqual(taken().first?["state"] as? String, "a")
        // The code kept in Saved Messages is on the screen.
        screen["messages"] = [3 << 20, 21 << 20] as [Int64]
        _ = await refusal("screenshot")
        screen["messages"] = [3 << 20] as [Int64]
        screen["found"] = [21 << 20] as [Int64]
        _ = await refusal("screenshot")
        screen["found"] = nil
        screen["profile"] = 5 as Int64
        server.on("getUserFullInfo", TDObject("userFullInfo", ["personal_chat_id": Self.hidden]))
        _ = await refusal("screenshot")
        screen["profile"] = nil
        for id in Self.closed {
            screen["chats"] = [1, id]
            let answer = await refusal("screenshot")
            XCTAssertTrue(answer.contains("closed"), answer)
        }
        screen["chats"] = [1] as [Int64]
        screen["private"] = "a payment"
        _ = await refusal("screenshot")
        screen["private"] = nil
        // A pinned one is over the chat.
        server.on("searchChatMessages") { [unowned self] _ in TDObject("foundChatMessages", ["messages": messages[1]!.suffix(1).map(\.fields)]) }
        _ = await refusal("screenshot")
        screen["pane"] = false
        let answer = await refusal("screenshot")
        XCTAssertTrue(answer.contains("list_chats"), answer)
        XCTAssertEqual(taken().count, 1)
        // Something else came up while it was looked through.
        screen["pane"] = true
        server.on("searchChatMessages", TDObject("foundChatMessages", ["messages": [Any]()]))
        let changing = act("screenshot") { _ in ["changed": true] }
        _ = await refusal("screenshot")
        XCTAssertEqual(changing().count, 3)
    }

    func testPlayerAndCallsOfClosedChats() async {
        var chat: Int64 = 5
        _ = act("player") { _ in ["playing": true, "kind": "voice", "title": "Boris", "chat": chat, "message_id": 7 << 20 as Int64] }
        _ = act("call") { _ in ["in_call": true, "status": "active", "chat": chat] }
        _ = act("voiceChat") { _ in ["in_voice_chat": true, "title": "Hidden Plans", "chat": chat] }
        let open = await call("player_state")
        XCTAssertEqual((open["message_id"] as? NSNumber)?.intValue, 7)
        chat = 6
        for tool in ["player_state", "call_state", "voice_chat_state"] {
            let answer = await call(tool)
            XCTAssertEqual(answer["protected"] as? Bool, true, tool)
            assertClean(answer, tool)
        }
    }

    func testAppSettingsNameNothingPrivate() async {
        settings.set("alkugram.passcode", "1234")
        settings.set("alkugram.larpPhone", "+100")
        settings.set("general.bigEmoji", false)
        let all = text(await call("app_settings"))
        for word in ["passcode", "lockedFolders", "chatRules", "allowedClients", "claude-code", "larpPhone", "installId", "1234"] { XCTAssertFalse(all.contains(word), word) }
        let general = await call("app_settings", ["group": "general"])
        let item = ((general["settings"] as? [String: Any])?["general"] as? [[String: Any]])?.first { $0["key"] as? String == "general.bigEmoji" }
        XCTAssertEqual(item?["value"] as? Bool, false)
        _ = await refusal("app_settings", ["group": "alkugram.passcode"])
    }

    // MARK: Several calls

    func testBatch() async {
        reply = { _ in false }
        let calls: [[String: Any]] = [["name": "unread_count"], ["name": "chat_info", "arguments": ["chat": "6"]], ["name": "batch", "arguments": ["calls": [Any]()]], ["name": "send_message", "arguments": ["chat": "@anna_b", "text": "hi"]]]
        let answer = await call("batch", ["calls": calls])
        XCTAssertEqual(list(answer, "results").map { $0["ok"] as? Bool }, [true, false, false, false])
        XCTAssertEqual(questions.count, 1, "a change asks as ever")
        XCTAssertTrue(sent("sendMessage").isEmpty)
        assertClean(answer)
        let stopped = await call("batch", ["calls": calls, "stop_on_error": true])
        XCTAssertEqual((stopped["ran"] as? NSNumber)?.intValue, 2)
        service.settings.reads = false
        let closed = await call("batch", ["calls": [["name": "unread_count"]]])
        XCTAssertEqual(list(closed, "results").map { $0["error"] as? String }, [McpService.readingIsOff])
    }
}

/// The News tab's tools.
@MainActor
final class McpNewsTests: McpWriteCase {
    private var posts: [TDObject] = []
    private func option(_ name: String, _ value: Bool) {
        account.store.apply(TDObject("updateOption", ["name": name, "value": ["@type": "optionValueBoolean", "value": value] as [String: Any]]))
    }
    private func place(_ message: TDObject) -> (Int64, Int64, Int64) { (message.int("date")!, message.int("chat_id")!, message.int("id")!) }
    private func item(_ message: TDObject) -> [String: Any] { ["@type": "newsfeedItemMessage", "message": message.fields, "recommendation_rank": 1] }
    private func texts(_ result: [String: Any]) -> [String] { (result["posts"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String } }

    override func setUp() async throws {
        try await super.setUp()
        // Eight posts of a channel, one of a locked chat; the user has read up to the third.
        posts = (1...8).map { message(Self.channel, Int64($0), "post \($0)", from: 5) } + [message(6, 9, "Hidden words", from: 6)]
        messages[Self.channel] = Array(posts.dropLast())
        server.on("getNewsfeed") { [unowned self] request in
            var all = posts.sorted { place($0) > place($1) }
            if request.bool("from_read_position") { all = all.filter { place($0) <= place(posts[2]) } }
            else if let from = request.object("from_position") { all = all.filter { place($0) <= (from.int("date")!, from.int("chat_id")!, from.int("message_id")!) } }
            return TDObject("messages", ["messages": all.prefix(min(3, Int(request.int("limit")!))).map(\.fields)])
        }
        server.on("getRecommendedNewsfeed") { [unowned self] _ in TDObject("newsfeedRecommendations", ["recommendation_id": "5", "items": [item(posts[0]), item(posts[8]), item(posts[1])]]) }
        server.on("searchRecommendedNewsfeed") { [unowned self] _ in TDObject("newsfeedRecommendations", ["recommendation_id": "6", "items": [item(posts[4]), item(posts[8])]]) }
    }

    func testAdded() async {
        let all = await call("news_feed", ["limit": 5]), unread = await call("news_feed", ["unread_only": true])
        XCTAssertEqual(texts(all), ["post 8", "post 7", "post 6", "post 5", "post 4"])
        XCTAssertEqual(all["has_more"] as? Bool, true)
        XCTAssertEqual(texts(unread), ["post 8", "post 7", "post 6", "post 5", "post 4"])
        XCTAssertEqual(unread["has_more"] as? Bool, false)
        XCTAssertTrue(((all["posts"] as? [[String: Any]])?.first?["link"] as? String ?? "").hasSuffix("/8"))
    }

    /// What a program took from For You is still in the tab, and nothing counts as seen.
    func testForYouStaysInTheTab() async {
        let result = await call("news_feed", ["feed": "for_you"])
        XCTAssertEqual(texts(result), ["post 1", "post 2"])
        XCTAssertEqual(account.news.forYou.posts.count, 3)
        XCTAssertEqual(server.requests.filter { ["viewMessages", "readNewsfeed", "sendNewsfeedEvent"].contains($0.type) }.count, 0)
        let refused = await refusal("news_feed", ["feed": "for_you", "unread_only": true])
        XCTAssertTrue(refused.contains("read mark"), refused)
    }

    func testSearchAndWhoHasNews() async {
        let found = await call("search_news", ["query": "x"])
        XCTAssertEqual(texts(found), ["post 5"])
        option("need_premium_for_newsfeed", true)
        account.store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": 1, "first_name": "Me", "last_name": "", "is_premium": false, "type": ["@type": "userTypeRegular"]] as [String: Any]]))
        let premium = await refusal("search_news", ["query": "x"])
        XCTAssertTrue(premium.contains("Premium"), premium)
        option("is_newsfeed_available", false)
        let none = await refusal("news_feed")
        XCTAssertTrue(none.contains("doesn't offer"), none)
    }

    func testChangesAsk() async {
        _ = await call("news_interests")
        XCTAssertEqual(questions.count, 0)
        let result = await call("news_interests", ["set": ["science", "2"]])
        XCTAssertEqual(server.requests.last { $0.type == "setNewsfeedInterestCategories" }?.ints("category_ids"), [1, 2])
        XCTAssertEqual((result["topics"] as? [[String: Any]])?.compactMap { $0["chosen"] as? Bool }, [true, true])
        _ = await call("news_feedback", ["chat": String(Self.channel), "message_id": 5, "like": false])
        XCTAssertEqual(server.requests.last { $0.type == "setNewsfeedMessageInterest" }?.bool("is_interesting"), false)
        XCTAssertEqual(questions.count, 2)
        reply = { _ in false }
        _ = await refusal("news_interests", ["set": []])
        XCTAssertEqual(server.requests.filter { $0.type == "setNewsfeedInterestCategories" }.count, 1)
        let unknown = await refusal("news_interests", ["set": ["Cooking"]])
        XCTAssertTrue(unknown.contains("Cooking"), unknown)
    }
}
