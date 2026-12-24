@testable import AlkuCore
import Foundation
@testable import TDClient
import XCTest

/// Hidden chats are absent from everything TDLib's answers and updates fill (TDVeil, HiddenChats). Chat 7 (a person) and the
/// channel -1000000000009 are hidden; 5 and -1000000000008 are not.
final class HiddenChatsTests: XCTestCase {
    var server: FakeTDServer!, account: Account!, folder: URL!
    var raw: [TDObject] = []
    let person: Int64 = 7, channel: Int64 = -1_000_000_000_009, friend: Int64 = 5, news: Int64 = -1_000_000_000_008

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("hidden-\(UUID().uuidString)/account")
        account = make()
        fill()
        XCTAssertTrue(account.hidden.hide([person, channel]))
        server.reset()
        raw = []
    }

    override func tearDown() {
        for request in server.requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [], request.type) }
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
    }

    private func make() -> Account {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        let account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        account.countDelay = 0
        account.onRawUpdate = { [unowned self] in raw.append($0) }
        return account
    }

    private func push(_ type: String, _ fields: [String: Any]) { server.push(TDObject(type, fields)) }

    private func chat(_ id: Int64, unread: Int = 0, order: Int, folder: Bool = false, pinned: Bool = false, archived: Bool = false) -> [String: Any] {
        let type: [String: Any] = id > 0 ? ["@type": "chatTypePrivate", "user_id": id] : ["@type": "chatTypeSupergroup", "supergroup_id": -1_000_000_000_000 - id, "is_channel": true]
        var positions: [[String: Any]] = [["@type": "chatPosition", "list": ["@type": archived ? "chatListArchive" : "chatListMain"], "order": "\(order)", "is_pinned": pinned]]
        if folder { positions.append(["@type": "chatPosition", "list": ["@type": "chatListFolder", "chat_folder_id": 2], "order": "\(order)", "is_pinned": pinned]) }
        return ["@type": "chat", "id": id, "title": "Chat \(id)", "type": type, "unread_count": unread, "positions": positions]
    }

    private func fill() {
        push("updateOption", ["name": "my_id", "value": ["@type": "optionValueInteger", "value": "1"]])
        push("updateChatFolders", ["chat_folders": [["@type": "chatFolderInfo", "id": 2, "name": ["@type": "chatFolderName", "text": ["@type": "formattedText", "text": "Work", "entities": [Any]()]]]]])
        push("updateNewChat", ["chat": chat(person, unread: 3, order: 90, folder: true, pinned: true)])
        push("updateNewChat", ["chat": chat(friend, unread: 2, order: 80, folder: true)])
        push("updateNewChat", ["chat": chat(channel, unread: 4, order: 70, archived: true)])
        push("updateNewChat", ["chat": chat(news, order: 60)])
        for (list, chats, messages) in [("chatListMain", 2, 5), ("chatListArchive", 1, 4)] { count(["@type": list], chats, messages) }
        count(["@type": "chatListFolder", "chat_folder_id": 2], 2, 5)
    }

    private func count(_ list: [String: Any], _ chats: Int, _ messages: Int) {
        push("updateUnreadChatCount", ["chat_list": list, "unread_count": chats, "unread_unmuted_count": chats])
        push("updateUnreadMessageCount", ["chat_list": list, "unread_count": messages, "unread_unmuted_count": messages])
    }

    private func message(_ id: Int64, in chat: Int64) -> [String: Any] {
        ["@type": "message", "id": id << 20, "chat_id": chat, "date": 100, "is_outgoing": false, "sender_id": ["@type": "messageSenderUser", "user_id": 5],
         "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "m", "entities": [Any]()]]]
    }

    /// What a request is answered with, after the veil.
    private func ask(_ type: String, _ fields: [String: Any] = [:], _ answer: TDObject) -> TDObject {
        server.on(type, answer)
        var result = TDObject("nothing")
        account.client.send(TDObject(type, fields)) { result = $0 }
        return result
    }

    // MARK: Lists

    func testTheListsAndFolders() {
        XCTAssertEqual(account.store.list(.main), [friend, news])
        XCTAssertEqual(account.store.list(.folder(2)), [friend])
        XCTAssertEqual(account.store.list(.archive), [])
        XCTAssertNil(account.store.chats[person])
        XCTAssertNil(account.store.chats[channel])
    }

    func testTheCounters() {
        XCTAssertEqual(account.store.unreadChats[.main]?.count, 1)
        XCTAssertEqual(account.store.unreadChats[.archive]?.count, 0)
        XCTAssertEqual(account.store.unreadChats[.folder(2)]?.unmuted, 1)
        XCTAssertEqual(account.store.unreadMessages[.main]?.count, 2)
        // One more message there: TDLib's own counts change, ours stay.
        push("updateNewMessage", ["message": message(9, in: person)])
        push("updateChatReadInbox", ["chat_id": person, "last_read_inbox_message_id": 0, "unread_count": 4])
        count(["@type": "chatListMain"], 2, 6)
        XCTAssertEqual(account.store.unreadMessages[.main]?.count, 2)
        // Between TDLib's two updates the sum is off for a moment; Account.countDelay keeps that from showing.
        XCTAssertEqual(raw.last { $0.type == "updateUnreadMessageCount" && $0.object("chat_list")?.type == "chatListMain" }?.int("unread_count"), 2)
    }

    func testAChatThatComesLaterIsHiddenAtOnce() {
        push("updateNewChat", ["chat": chat(person, unread: 1, order: 99)])
        XCTAssertNil(account.store.chats[person])
        XCTAssertFalse(raw.contains { $0.type == "updateNewChat" })
    }

    // MARK: Updates: notifications, plugins, recent messages

    func testNobodyHearsOfItsUpdates() {
        for (type, fields) in [("updateNewMessage", ["message": message(1, in: person)]), ("updateChatTitle", ["chat_id": channel, "title": "x"]),
                               ("updateChatAction", ["chat_id": person]), ("updateDeleteMessages", ["chat_id": person, "message_ids": [1]]),
                               ("updateFileAddedToDownloads", ["file_download": ["@type": "fileDownload", "file_id": 1, "message": message(1, in: channel)]]),
                               ("updateNotificationGroup", ["chat_id": person])] as [(String, [String: Any])] { push(type, fields) }
        XCTAssertEqual(raw.filter { !$0.type.hasPrefix("updateUnread") }.map(\.type), [])
        XCTAssertEqual(account.history.messages(person), [])
        push("updateNewMessage", ["message": message(1, in: friend)])
        XCTAssertTrue(raw.contains { $0.type == "updateNewMessage" })
    }

    func testItsBirthdayIsNotTold() {
        push("updateContactCloseBirthdays", ["close_birthday_users": [["@type": "closeBirthdayUser", "user_id": person], ["@type": "closeBirthdayUser", "user_id": friend]]])
        XCTAssertEqual(raw.last { $0.type == "updateContactCloseBirthdays" }?.objects("close_birthday_users").map { $0.int("user_id") }, [friend])
    }

    // MARK: Answers

    func testSearchContactsFrequentAndRecentChats() {
        for type in ["searchChats", "searchChatsOnServer", "searchPublicChats", "searchRecentlyFoundChats", "getTopChats", "getRecommendedChats", "getGroupsInCommon", "getChatNotificationSettingsExceptions"] {
            var fields: [String: Any] = [:]
            if type.hasPrefix("search") { fields["query"] = "chat" }
            if type == "getTopChats" { fields = ["category": ["@type": "topChatCategoryUsers"], "limit": 9] }
            if type == "getGroupsInCommon" { fields = ["user_id": friend, "offset_chat_id": 0, "limit": 9] }
            let answer = ask(type, fields, TDObject("chats", ["total_count": 3, "chat_ids": [person, friend, channel]]))
            XCTAssertEqual(answer.ints("chat_ids"), [friend], type)
            XCTAssertEqual(answer.int("total_count"), 1, type)
        }
        for type in ["getContacts", "searchContacts"] {
            XCTAssertEqual(ask(type, type == "getContacts" ? [:] : ["query": "a", "limit": 5], TDObject("users", ["total_count": 2, "user_ids": [person, friend]])).ints("user_ids"), [friend])
        }
    }

    func testSearchedMessagesAndCalls() {
        let found = TDObject("foundMessages", ["total_count": 3, "messages": [message(1, in: person), message(2, in: friend), message(3, in: channel)], "next_offset": "more"])
        for type in ["searchMessages", "searchCallMessages"] {
            let answer = ask(type, type == "searchMessages" ? ["query": "m", "limit": 9] : ["offset": "", "limit": 9, "only_missed": false], found)
            XCTAssertEqual(answer.objects("messages").map { $0.int("chat_id") }, [friend], type)
            XCTAssertEqual(answer.int("total_count"), 1)
            XCTAssertEqual(answer.string("next_offset"), "more")
        }
    }

    func testDownloads() {
        let entry = { [self] (id: Int64) -> [String: Any] in ["@type": "fileDownload", "file_id": 1, "message": message(1, in: id)] }
        let answer = ask("searchFileDownloads", ["query": "", "only_active": false, "only_completed": false, "offset": "", "limit": 9], TDObject("foundFileDownloads", ["files": [entry(person), entry(friend)], "next_offset": ""]))
        XCTAssertEqual(answer.objects("files").map { $0.object("message")?.int("chat_id") }, [friend])
    }

    func testTheStoragePageNamesNoHiddenChat() {
        func entry(_ id: Int64, _ size: Int) -> [String: Any] {
            ["@type": "storageStatisticsByChat", "chat_id": id, "size": size, "count": 1, "by_file_type": [["@type": "storageStatisticsByFileType", "file_type": ["@type": "fileTypePhoto"], "size": size, "count": 1]]]
        }
        let answer = ask("getStorageStatistics", ["chat_limit": 9], TDObject("storageStatistics", ["size": 111, "count": 3, "by_chat": [entry(person, 100), entry(friend, 10), entry(0, 1)]]))
        XCTAssertEqual(answer.objects("by_chat").map { $0.int("chat_id") }, [friend, 0])
        XCTAssertEqual(answer.objects("by_chat").last?.int("size"), 101)
        XCTAssertEqual(answer.objects("by_chat").last?.objects("by_file_type").first?.int("size"), 101)
        XCTAssertEqual(answer.int("size"), 111, "the sum stays right")
    }

    func testStories() {
        for id in [person, friend] {
            push("updateChatActiveStories", ["active_stories": ["@type": "chatActiveStories", "chat_id": id, "list": ["@type": "storyListMain"], "order": 5, "max_read_story_id": 0,
                                                                "stories": [["@type": "storyInfo", "story_id": 1, "date": 1]]]])
        }
        XCTAssertEqual(account.stories.list(.main).map(\.chatId), [friend])
        XCTAssertNil(account.storyRing(person))
        account.hidden.enter([person])
        XCTAssertEqual(account.stories.list(.main).map(\.chatId), [person])
    }

    func testWhatWasSavedFromItInSavedMessages() {
        for (id, from) in [(11, person), (12, friend)] {
            push("updateSavedMessagesTopic", ["topic": ["@type": "savedMessagesTopic", "id": id, "type": ["@type": "savedMessagesTopicTypeSavedFromChat", "chat_id": from], "order": "\(id)", "is_pinned": false]])
        }
        XCTAssertEqual(account.topics.topics(1).map(\.peer), [.chat(friend)])
        account.hidden.unhide([person])
        XCTAssertEqual(account.topics.topics(1).count, 2)
        for peer in [friend, person] { XCTAssertTrue(account.topics.topics(1).contains { $0.peer == .chat(peer) }) }
    }

    func testBlockedPeople() {
        let answer = ask("getBlockedMessageSenders", ["block_list": ["@type": "blockListMain"], "offset": 0, "limit": 9], TDObject("messageSenders", ["total_count": 2, "senders": [["@type": "messageSenderUser", "user_id": person], ["@type": "messageSenderUser", "user_id": friend]]]))
        XCTAssertEqual(answer.objects("senders").map { $0.int("user_id") }, [friend])
    }

    // MARK: Requests and links

    func testLinksToItFindNothing() {
        let hidden = TDObject(chat(channel, order: 1))
        XCTAssertEqual(ask("searchPublicChat", ["username": "plans"], hidden).string("message"), "USERNAME_NOT_OCCUPIED")
        let link = ask("getMessageLinkInfo", ["url": "https://t.me/c/9/1"], TDObject("messageLinkInfo", ["is_public": false, "chat_id": channel, "message": message(1, in: channel)]))
        XCTAssertEqual(link.int("chat_id"), 0)
        XCTAssertNil(link.object("message"))
        XCTAssertEqual(ask("checkChatInviteLink", ["invite_link": "https://t.me/+x"], TDObject("chatInviteLinkInfo", ["chat_id": channel, "title": "Plans"])).type, "error")
        XCTAssertEqual(ask("searchUserByPhoneNumber", ["phone_number": "1", "only_local": true], TDObject("user", ["id": person])).type, "error")
        XCTAssertEqual(ask("getChatBoostLinkInfo", ["url": "x"], TDObject("chatBoostLinkInfo", ["is_public": true, "chat_id": channel])).int("chat_id"), 0)
    }

    func testRequestsThatNameItAreRefused() {
        for request in [TDObject("getChat", ["chat_id": person]), TDObject("createPrivateChat", ["user_id": person, "force": false]), TDObject("getSupergroupFullInfo", ["supergroup_id": 9]),
                        TDObject("getChatHistory", ["chat_id": channel, "from_message_id": 0, "offset": 0, "limit": 9, "only_local": true]),
                        TDObject("forwardMessages", ["chat_id": friend, "from_chat_id": channel, "message_ids": [1]])] {
            var answer: TDObject?
            account.client.send(request) { answer = $0 }
            XCTAssertEqual(answer?.string("message"), "Chat not found", request.type)
        }
        XCTAssertEqual(server.requests.count, 0, "nothing reached TDLib")
    }

    /// A folder, a privacy rule or the close friends are saved whole: what was not shown must not get lost.
    func testSavedListsKeepTheHiddenChats() throws {
        var rules = ask("getChatFolder", ["chat_folder_id": 2], TDObject("chatFolder", ["pinned_chat_ids": [Int64](), "included_chat_ids": [person, friend], "excluded_chat_ids": [channel]]))
        XCTAssertEqual(rules.ints("included_chat_ids"), [friend])
        XCTAssertEqual(rules.ints("excluded_chat_ids"), [])
        rules["included_chat_ids"] = [friend, news]
        account.client.send(TDObject("editChatFolder", ["chat_folder_id": 2, "folder": rules.fields]))
        let saved = try XCTUnwrap(server.requests("editChatFolder").last?.object("folder"))
        XCTAssertEqual(saved.ints("included_chat_ids"), [friend, news, person])
        XCTAssertEqual(saved.ints("excluded_chat_ids"), [channel])

        let setting: [String: Any] = ["@type": "userPrivacySettingShowStatus"]
        let privacy = ask("getUserPrivacySettingRules", ["setting": setting], TDObject("userPrivacySettingRules", ["rules": [["@type": "userPrivacySettingRuleRestrictUsers", "user_ids": [person]], ["@type": "userPrivacySettingRuleAllowAll"]]]))
        XCTAssertEqual(privacy.objects("rules").first?.ints("user_ids"), [])
        account.client.send(TDObject("setUserPrivacySettingRules", ["setting": setting, "rules": ["@type": "userPrivacySettingRules", "rules": [["@type": "userPrivacySettingRuleAllowContacts"]]]]))
        let sent = try XCTUnwrap(server.requests("setUserPrivacySettingRules").last?.object("rules")?.objects("rules"))
        XCTAssertEqual(sent.map(\.type), ["userPrivacySettingRuleRestrictUsers", "userPrivacySettingRuleAllowContacts"])
        XCTAssertEqual(sent.first?.ints("user_ids"), [person])

        XCTAssertEqual(ask("getCloseFriends", TDObject("users", ["total_count": 2, "user_ids": [person, friend]])).ints("user_ids"), [friend])
        account.client.send(TDObject("setCloseFriends", ["user_ids": [Int64]()]))
        XCTAssertEqual(server.requests("setCloseFriends").last?.ints("user_ids"), [person])
    }

    // MARK: Calls

    func testItsCallIsDeclinedAndNotShown() {
        let call: [String: Any] = ["@type": "call", "id": 3, "user_id": person, "is_outgoing": false, "is_video": false, "state": ["@type": "callStatePending", "is_created": true, "is_received": true]]
        push("updateCall", ["call": call])
        XCTAssertFalse(raw.contains { $0.type == "updateCall" })
        XCTAssertEqual(server.requests("discardCall").last?.int("call_id"), 3)
        // With the space open it rings, and goes on when the space closes.
        account.hidden.enter([person])
        var next = call
        next["id"] = 4
        push("updateCall", ["call": next])
        account.hidden.leave()
        next["state"] = ["@type": "callStateDiscarded"]
        push("updateCall", ["call": next])
        XCTAssertEqual(raw.filter { $0.type == "updateCall" }.count, 2)
        XCTAssertEqual(server.requests("discardCall").count, 1)
    }

    // MARK: The space

    func testAnOpenSpaceIsTheOnlyList() {
        push("updateNewChat", ["chat": chat(12, order: 50)])
        account.hidden.hide([12])
        account.hidden.enter([person, channel])
        XCTAssertEqual(account.store.list(.main), [person, channel], "the archived one too")
        XCTAssertEqual(account.store.list(.archive), [])
        XCTAssertEqual(account.store.folders, [])
        XCTAssertNil(account.store.chats[12], "of another phrase")
        XCTAssertEqual(account.store.unreadChats[.main]?.count, 1, "the counters say nothing of it")
        XCTAssertTrue(account.client.veil.isHidden(person), "for AI tools and plugins it stays hidden")
        XCTAssertNotEqual(ask("getChat", ["chat_id": person], TDObject(chat(person, order: 1))).type, "error")
        push("updateNewMessage", ["message": message(5, in: person)])
        XCTAssertTrue(raw.contains { $0.type == "updateNewMessage" })
        account.hidden.leave()
        XCTAssertEqual(account.store.list(.main), [friend, news])
        XCTAssertEqual(account.store.folders.count, 1)
        account.hidden.enter([person, channel])
        account.hidden.unhide([person])
        account.hidden.leave()
        XCTAssertEqual(account.store.list(.main), [person, friend, news])
    }

    func testHidingTakesThePinsAway() {
        account.hidden.unhide([person])
        server.on("getChatFolder", TDObject("chatFolder", ["pinned_chat_ids": [person, news], "included_chat_ids": [friend]]))
        account.hidden.hide([person])
        XCTAssertEqual(server.requests("toggleChatIsPinned").map { $0.int("chat_id") }, [person])
        let rules = server.requests("editChatFolder").last?.object("folder")
        XCTAssertEqual(rules?.ints("pinned_chat_ids"), [news])
        XCTAssertEqual(rules?.ints("included_chat_ids"), [friend, person])
    }

    func testWhatBelongsToAHiddenChatIsHiddenToo() {
        let secret: Int64 = -2_000_000_000_000 + 77
        push("updateNewChat", ["chat": ["@type": "chat", "id": secret, "title": "Secret", "type": ["@type": "chatTypeSecret", "secret_chat_id": 77, "user_id": person]]])
        XCTAssertNil(account.store.chats[secret])
        push("updateSupergroupFullInfo", ["supergroup_id": 9, "supergroup_full_info": ["@type": "supergroupFullInfo", "linked_chat_id": news]])
        XCTAssertNil(account.store.chats[news], "the channel's discussion")
        account.hidden.unhide([person, channel])
        XCTAssertNotNil(account.store.chats[secret])
        XCTAssertNotNil(account.store.chats[news])
    }

    // MARK: The list's file

    private var files: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("alkugram").path)) ?? []).filter { $0.hasPrefix("hidden") }.sorted() }

    func testTheListIsKeptAndSealed() throws {
        XCTAssertEqual(files, ["hidden-chats.json"])
        let key = KeySeal.random()
        account.hidden.opened(with: key)
        XCTAssertEqual(files, ["hidden-chats.json.sealed"])
        let sealed = try Data(contentsOf: folder.appendingPathComponent("alkugram/hidden-chats.json.sealed"))
        XCTAssertNil(sealed.range(of: Data("\(channel)".utf8)))
        account = make()
        account.hidden.read(with: KeySeal.random())
        XCTAssertTrue(account.hidden.isDamaged)
        account.hidden.read(with: key)
        XCTAssertFalse(account.hidden.isDamaged)
        XCTAssertEqual(account.hidden.ids, [person, channel])
        fill()
        XCTAssertEqual(account.store.list(.main), [friend, news], "hidden before the first chat comes")
    }

    func testADamagedListIsNotWrittenOverAndComesBackWithTheSpace() throws {
        let url = folder.appendingPathComponent("alkugram/hidden-chats.json")
        try Data("{".utf8).write(to: url)
        account = make()
        fill()
        XCTAssertTrue(account.hidden.isDamaged)
        XCTAssertFalse(account.hidden.hide([friend]))
        XCTAssertEqual(try Data(contentsOf: url), Data("{".utf8))
        account.hidden.enter([person])
        account.hidden.leave()
        XCTAssertEqual(account.hidden.ids, [person])
        XCTAssertNil(account.store.chats[person])
    }

    func testTheyStayHiddenAfterSigningOutAndIn() throws {
        push("updateAuthorizationState", ["authorization_state": ["@type": "authorizationStateLoggingOut"]])
        try FileManager.default.removeItem(at: folder)
        account = make()
        XCTAssertEqual(account.hidden.ids, [])
        fill()
        XCTAssertEqual(account.store.list(.main), [friend, news])
        XCTAssertEqual(files, ["hidden-chats.json"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().appendingPathComponent("hidden-space/left-1.json").path))
    }

    func testNothingChangesWithoutHiddenChats() {
        account.hidden.unhide([person, channel])
        let answer = ask("searchChats", ["query": "x", "limit": 5], TDObject("chats", ["total_count": -1, "chat_ids": [person, friend]]))
        XCTAssertEqual(answer.ints("chat_ids"), [person, friend])
        XCTAssertEqual(answer.int("total_count"), -1)
        XCTAssertEqual(account.store.unreadChats[.main]?.count, 2)
    }

    private func ask(_ type: String, _ answer: TDObject) -> TDObject { ask(type, [:], answer) }

    /// Telegram's News: the channel's posts are in neither feed, not in the search and not in the file For You keeps.
    func testNewsHasNoPostsOfAHiddenChannel() throws {
        push("updateOption", ["name": "is_newsfeed_available", "value": ["@type": "optionValueBoolean", "value": true]])
        func post(_ id: Int, _ chat: Int64) -> [String: Any] {
            ["@type": "message", "id": id, "chat_id": chat, "date": 1000 + id, "is_channel_post": true,
             "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "post \(id)", "entities": [Any]()] as [String: Any]] as [String: Any]]
        }
        let posts = [post(1, channel), post(2, news)]
        server.on("getNewsfeed") { _ in TDObject("messages", ["total_count": 2, "messages": posts]) }
        for type in ["getRecommendedNewsfeed", "searchRecommendedNewsfeed"] { server.on(type) { [unowned self] _ in
            TDObject("newsfeedRecommendations", ["recommendation_id": "5", "items": [
                ["@type": "newsfeedItemMessage", "message": post(1, self.channel), "recommendation_rank": 0] as [String: Any],
                ["@type": "newsfeedItemMessageAlbum", "messages": [post(3, self.channel), post(4, self.channel)], "first_recommendation_rank": 1] as [String: Any],
                ["@type": "newsfeedItemMessage", "message": post(2, self.news), "recommendation_rank": 3] as [String: Any],
            ]])
        } }
        let feed = account.news, file = folder.appendingPathComponent("alkugram/news-foryou.json")
        feed.loadAdded(); feed.loadForYou()
        XCTAssertEqual(feed.added.posts.map(\.chatId), [news])
        XCTAssertEqual(feed.forYou.posts.map(\.chatId), [news])
        var found: [NewsPost]?
        feed.search("post") { found = $0 }
        XCTAssertEqual(found?.map(\.chatId), [news])
        // Hidden later: what is loaded and what is written goes too.
        XCTAssertTrue(account.hidden.hide([news]))
        XCTAssertTrue(feed.added.posts.isEmpty)
        XCTAssertTrue(feed.forYou.posts.isEmpty)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("\(news)"))
    }
}
