@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// Where and how the composer may send: permissions, slow mode, state bars, send as, silent posts, scheduled messages,
/// comments (ChatPaneState.swift), against a fake TDLib.
final class ChatStateTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var pane: ChatPaneLibrary!
    /// The field's text.
    var draft: String {
        get { pane.field.text }
        set { pane.field.set(newValue) }
    }
    var notices: [String] = []
    let group: Int64 = 3001, channel: Int64 = 4001, person: Int64 = 2001

    override func setUpWithError() throws {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("state-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        for update in Demo.updates() { account.store.apply(update) }
        for message in Demo.messages() { account.history.insert([message]) }
        pane = ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), scale: 1), strings: Strings.shared)
        pane.onNotice = { [unowned self] in notices.append($0) }
        account.onRawUpdate = { [unowned self] update in pendingState.append(update) }
        account.onChange = { [unowned self] _ in
            let updates = pendingState
            pendingState = []
            updates.forEach(pane.handleState)
        }
    }
    var pendingState: [TDObject] = []

    func tearDownChecks() throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        for request in server.requests { XCTAssertEqual(schema.problems(request), []) }
    }

    func sent(_ type: String = "sendMessage") -> [TDObject] { server.requests(type) }
    func say(_ text: String = "hi", _ change: ((inout SendOptions) -> Void)? = nil) -> Bool { draft = text; return pane.submit(change) }

    func status(_ status: [String: Any], chat: Int64, _ more: [String: Any] = [:]) {
        let id = account.store.chats[chat]!.raw.object("type")!.int("supergroup_id")!
        var fields = account.store.supergroups[id]?.fields ?? ["@type": "supergroup", "id": id]
        fields["status"] = status
        fields.merge(more) { $1 }
        server.push(TDObject("updateSupergroup", ["supergroup": fields]))
    }

    func permissions(_ allowed: [SendPermissions.Kind]) -> [String: Any] {
        SendPermissions.Kind.allCases.reduce(into: ["@type": "chatPermissions"] as [String: Any]) { $0[$1.rawValue] = allowed.contains($1) }
    }

    /// TDLib told a channel's posts without their comments while it did not know the discussion group.
    func testCommentsComeWithTheDiscussionGroup() throws {
        let post = Int64(900) << 20, plain = Int64(901) << 20
        func message(_ id: Int64, _ replies: Int?) -> [String: Any] {
            var info: [String: Any] = ["@type": "messageInteractionInfo", "view_count": 5, "forward_count": 0]
            if let replies { info["reply_info"] = ["@type": "messageReplyInfo", "reply_count": replies, "recent_replier_ids": [Any]()] as [String: Any] }
            return ["@type": "message", "id": id, "chat_id": channel, "is_channel_post": true, "date": 1_700_000_000, "sender_id": ["@type": "messageSenderChat", "chat_id": channel] as [String: Any],
                    "interaction_info": info, "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "Post", "entities": [Any]()] as [String: Any]] as [String: Any]]
        }
        account.history.insert([TDObject(message(post, nil)), TDObject(message(plain, nil))])
        func replies(_ id: Int64) -> Int? { account.history.messages(channel).first { $0.id == id }?.channel?.replies }
        pane.show(channel)
        let own = try XCTUnwrap(account.store.chats[channel]?.raw.object("type")?.int("supergroup_id"))
        server.push(TDObject("updateSupergroupFullInfo", ["supergroup_id": own, "supergroup_full_info": ["@type": "supergroupFullInfo", "linked_chat_id": -1_000_000_000_777] as [String: Any]]))
        XCTAssertNil(replies(post))
        server.on("getMessages") { [unowned self] _ in
            _ = self
            return TDObject("messages", ["total_count": 2, "messages": [message(post, 162), message(plain, nil)]])
        }
        let asked = sent("getMessages").count
        server.push(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 778] as [String: Any]]))
        XCTAssertEqual(sent("getMessages").count, asked, "another group")
        server.push(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 777, "has_linked_chat": true] as [String: Any]]))
        XCTAssertEqual(replies(post), 162)
        XCTAssertNil(replies(plain))
        try tearDownChecks()
    }

    func testModes() throws {
        pane.show(channel)
        status(["@type": "chatMemberStatusMember"], chat: channel)
        XCTAssertEqual(pane.composerMode(), .news)
        XCTAssertEqual(pane.newsPlace, "chats")
        XCTAssertFalse(pane.canSend(account.store.chats[channel]!))
        status(["@type": "chatMemberStatusAdministrator", "rights": ["@type": "chatAdministratorRights", "can_post_messages": true]], chat: channel)
        XCTAssertEqual(pane.composerMode(), .send)
        XCTAssertTrue(pane.canSend(account.store.chats[channel]!), "administrators may post")
        pane.show(group)
        for (type, mode) in [("Left", ChatPaneLibrary.ComposerMode.join), ("Banned", .delete), ("Member", .send)] {
            status(["@type": "chatMemberStatus\(type)"], chat: group)
            XCTAssertEqual(pane.composerMode(), mode)
        }
        pane.composerAction()
        status(["@type": "chatMemberStatusLeft"], chat: group)
        pane.composerAction()
        XCTAssertEqual(sent("joinChat").count, 1)
        status(["@type": "chatMemberStatusMember"], chat: group, ["is_forum": true])
        XCTAssertEqual(pane.composerMode(), .send, "a forum whose topics are nowhere writes to General")
        server.push(TDObject("updateChatViewAsTopics", ["chat_id": group, "view_as_topics": true]))
        XCTAssertEqual(pane.composerMode(), .topics)
        pane.setPlace(.topic(.forum(2)))
        XCTAssertEqual(pane.composerMode(), .send)
        try tearDownChecks()
    }

    /// Every bar the Mac puts in the field's place (ChatPresentationInterfaceState.state).
    func testBarsInTheFieldsPlace() throws {
        var asked: [String] = []
        pane.onState = { asked.append($0) }
        // A forum with its topics in the chat, or in a pane, takes only answers in its whole view.
        pane.show(group)
        for layout in ["has_forum_tabs", "has_forum_sidebar"] {
            status(["@type": "chatMemberStatusMember"], chat: group, ["is_forum": true, "has_forum_tabs": false, "has_forum_sidebar": false].merging([layout: true]) { $1 })
            XCTAssertEqual(pane.composerMode(), .topics, layout)
        }
        status(["@type": "chatMemberStatusMember"], chat: group, ["is_forum": false, "has_forum_tabs": false, "has_forum_sidebar": false, "is_broadcast_group": true])
        XCTAssertTrue([.mute, .unmute].contains(pane.composerMode()), "a group for announcements")
        XCTAssertEqual(pane.stateSides(pane.composerMode()).right?.icon, "icon.stateInfo")
        status(["@type": "chatMemberStatusLeft"], chat: group)
        XCTAssertEqual(pane.composerMode(), .join)
        // Boosts lift the group's own bans only.
        status(["@type": "chatMemberStatusMember"], chat: group, ["is_broadcast_group": false])
        let id = try XCTUnwrap(account.store.chats[group]?.raw.object("type")?.int("supergroup_id"))
        server.push(TDObject("updateChatPermissions", ["chat_id": group, "permissions": permissions([])]))
        server.push(TDObject("updateSupergroupFullInfo", ["supergroup_id": id, "supergroup_full_info": ["@type": "supergroupFullInfo", "unrestrict_boost_count": 4, "my_boost_count": 1]]))
        XCTAssertEqual(pane.composerMode(), .boost)
        pane.composerAction()
        status(["@type": "chatMemberStatusRestricted", "is_member": true, "restricted_until_date": 0, "permissions": permissions([])], chat: group)
        XCTAssertEqual(pane.composerMode(), .restricted)
        // A channel: nowhere, in News, among the chats.
        pane.show(channel)
        status(["@type": "chatMemberStatusLeft"], chat: channel)
        XCTAssertEqual(pane.newsPlace, "add")
        status(["@type": "chatMemberStatusMember"], chat: channel, ["is_hidden_from_chat_lists": true])
        XCTAssertEqual(pane.newsPlace, "news")
        pane.composerAction()
        XCTAssertEqual(asked, ["boost", "news"])
        try tearDownChecks()
    }

    func testOnlyPremiumMayWrite() throws {
        server.on("canSendMessageToUser", TDObject("canSendMessageToUserResultUserRestrictsNewChats"))
        var fields = try XCTUnwrap(account.store.users[person]).raw.fields
        fields["restricts_new_chats"] = true
        server.push(TDObject("updateUser", ["user": fields]))
        pane.show(person)
        XCTAssertEqual(pane.composerMode(), .premium)
        let words = ChatPaneLibrary.premiumWords("Only Premium users can message **Name**.\n[Learn More...](premium)")
        XCTAssertEqual(words.count, 4)
        guard case let .record(last)? = words.last else { return XCTFail("no link") }
        XCTAssertEqual(last["text"]?.asString, "\nLearn More...")
        try tearDownChecks()
    }

    func testGiftBesideTheField() throws {
        pane.show(person)
        let chat = try XCTUnwrap(account.store.chats[person])
        XCTAssertFalse(pane.offersGift(chat))
        server.push(TDObject("updateUserFullInfo", ["user_id": person, "user_full_info": ["@type": "userFullInfo", "gift_settings": ["@type": "giftSettings", "show_gift_button": true] as [String: Any]] as [String: Any]]))
        XCTAssertTrue(pane.offersGift(chat))
        pane.show(group)
        XCTAssertFalse(pane.offersGift(try XCTUnwrap(account.store.chats[group])))
    }

    func testBlockedPersonAndBot() throws {
        pane.show(person)
        server.push(TDObject("updateChatBlockList", ["chat_id": person, "block_list": ["@type": "blockListMain"]]))
        XCTAssertEqual(pane.composerMode(), .unblock)
        pane.composerAction()
        XCTAssertEqual(sent("setMessageSenderBlockList").count, 1)
        server.push(TDObject("updateChatBlockList", ["chat_id": person, "block_list": NSNull()]))
        XCTAssertEqual(pane.composerMode(), .send)
        let bot = try XCTUnwrap(account.store.chats.values.first { chat in chat.userId.map { account.store.users[$0]?.type == "userTypeBot" } ?? false }).id
        pane.show(bot)
        server.push(TDObject("updateChatBlockList", ["chat_id": bot, "block_list": ["@type": "blockListMain"]]))
        XCTAssertEqual(pane.composerMode(), .restart)
        pane.composerAction()
        XCTAssertEqual(sent("sendBotStartMessage").count, 1, "after the unblocking")
        try tearDownChecks()
    }

    func testRestrictions() throws {
        pane.show(group)
        status(["@type": "chatMemberStatusMember"], chat: group)
        server.push(TDObject("updateChatPermissions", ["chat_id": group, "permissions": permissions([.photo])]))
        XCTAssertEqual(pane.composerMode(), .send)
        XCTAssertFalse(say())
        XCTAssertEqual(draft, "hi", "a refused text stays")
        XCTAssertEqual(notices, [Strings.shared("Channel.Persmission.Denied.SendMessages.DefaultRestrictedText")])
        XCTAssertNil(pane.refusal(SendOptions(), [[["@type": "inputMessagePhoto"]]]))
        XCTAssertNotNil(pane.refusal(SendOptions(), [[["@type": "inputMessagePoll"]]]))
        server.push(TDObject("updateChatPermissions", ["chat_id": group, "permissions": permissions([])]))
        XCTAssertEqual(pane.composerMode(), .restricted)
        // Administrators are free of the group's permissions; a restriction of one's own has a date.
        status(["@type": "chatMemberStatusCreator"], chat: group)
        XCTAssertTrue(say())
        let own = SendPermissions(chat: TDObject(permissions(SendPermissions.Kind.allCases)),
                                  status: TDObject("chatMemberStatusRestricted", ["restricted_until_date": 5000, "permissions": permissions([.text])]))
        XCTAssertEqual(own.denial(.photo), .until(Date(timeIntervalSince1970: 5000)))
        XCTAssertNil(own.denial(.text))
        let boosted = SendPermissions(chat: TDObject(permissions([])), status: TDObject("chatMemberStatusMember"),
                                      full: TDObject("supergroupFullInfo", ["my_boost_count": 2, "unrestrict_boost_count": 2]))
        XCTAssertTrue(boosted.canSendSomething)
        for kind in SendPermissions.Kind.allCases {
            for denial in [SendPermissions.Denial.everyone, .forever, .until(Date())] { XCTAssertNotEqual(Strings.shared(denial.key(kind)), denial.key(kind), "no such text") }
        }
    }

    func testSlowMode() throws {
        pane.show(group)
        status(["@type": "chatMemberStatusMember"], chat: group)
        var now = Date(timeIntervalSince1970: 1000)
        pane.extras.now = { now }
        func info(_ left: Double) {
            let id = account.store.chats[group]!.raw.object("type")!.int("supergroup_id")!
            server.push(TDObject("updateSupergroupFullInfo", ["supergroup_id": id, "supergroup_full_info": ["@type": "supergroupFullInfo", "slow_mode_delay": 60, "slow_mode_delay_expires_in": left]]))
        }
        info(0)
        XCTAssertNil(pane.slowModeLeft)
        XCTAssertNotNil(pane.refusal(SendOptions(), [[["@type": "inputMessagePhoto"]], [["@type": "inputMessagePhoto"]]]), "one message at a time")
        XCTAssertTrue(say())
        XCTAssertEqual(pane.slowModeLeft, 60, "counted from the send")
        now += 20
        XCTAssertFalse(say("again"))
        XCTAssertEqual(draft, "again")
        XCTAssertTrue(notices.last?.contains("0:40") == true, notices.last ?? "")
        XCTAssertTrue(say("later") { $0.schedule = .at(Date()) }, "a scheduled message does not wait")
        now += 40.5
        XCTAssertNil(pane.slowModeLeft)
        info(12.4)
        XCTAssertEqual(pane.slowModeLeft, 13)
        status(["@type": "chatMemberStatusAdministrator"], chat: group)
        XCTAssertNil(pane.slowModeLeft)
        XCTAssertEqual(ChatPaneLibrary.clock(3605), "60:05")
    }

    func testSendAsAndSilentPosts() throws {
        status(["@type": "chatMemberStatusCreator"], chat: channel)
        server.on("getChatAvailableMessageSenders") { _ in
            TDObject("chatMessageSenders", ["senders": [
                ["@type": "chatMessageSender", "sender": SendOptions.Sender.user(7).td, "needs_premium": false],
                ["@type": "chatMessageSender", "sender": SendOptions.Sender.chat(4001).td, "needs_premium": true],
            ]])
        }
        pane.show(channel)
        XCTAssertTrue(pane.senders.isEmpty, "a channel's posts are its own")
        let id = account.store.chats[channel]?.raw.object("type")?.int("supergroup_id") ?? 0
        var fields = account.store.supergroups[id]?.fields ?? [:]
        fields["show_message_sender"] = true
        account.store.apply(TDObject("updateSupergroup", ["supergroup": fields]))
        XCTAssertEqual(pane.senders.count, 2, "unless it shows who wrote them")
        pane.choose(.chat(4001))
        XCTAssertEqual(pane.senders.first?.sender, .chat(4001), "the current one first")
        XCTAssertEqual(sent("setChatMessageSender").count, 1)
        server.fail("setChatMessageSender", "SEND_AS_PEER_INVALID")
        pane.choose(.user(7))
        XCTAssertEqual(pane.currentSender, .chat(4001), "taken back")
        XCTAssertEqual(notices.last, "SEND_AS_PEER_INVALID")
        XCTAssertTrue(pane.toggleSilentPosting())
        XCTAssertTrue(say())
        XCTAssertEqual(sent().last?.object("options")?.bool("disable_notification"), true)
        pane.toggleSilentPosting()
        XCTAssertTrue(say())
        XCTAssertNil(sent().last?.object("options"))
        try tearDownChecks()
    }

    func scheduled(_ id: Int64, _ date: Int, text: String = "later") -> [String: Any] {
        let state: [String: Any] = date == 0 ? ["@type": "messageSchedulingStateSendWhenOnline"] : ["@type": "messageSchedulingStateSendAtDate", "send_date": date, "repeat_period": 0]
        let content: [String: Any] = ["@type": "messageText", "text": ["@type": "formattedText", "text": text] as [String: Any]]
        return ["@type": "message", "id": id, "chat_id": person, "date": 0, "is_outgoing": true, "sender_id": SendOptions.Sender.user(1).td, "scheduling_state": state, "content": content]
    }

    func testScheduledMessagesStayOutOfTheHistory() throws {
        pane.show(person)
        let before = account.history.messages(person).map(\.id)
        for (id, date) in [(Int64(50), 0), (51, 9000), (52, 8000)] { server.push(TDObject("updateNewMessage", ["message": scheduled(id, date)])) }
        XCTAssertEqual(account.history.messages(person).map(\.id), before)
        XCTAssertEqual(account.scheduled.messages(person).map(\.id), [52, 51, 50], "by date; when online last")
        XCTAssertTrue(pane.hasScheduled)
        server.push(TDObject("updateMessageSendSucceeded", ["message": scheduled(60, 9000), "old_message_id": 51]))
        XCTAssertEqual(account.scheduled.messages(person).map(\.id), [52, 60, 50])
        server.push(TDObject("updateMessageContent", ["chat_id": person, "message_id": 60, "new_content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "new"]]]))
        XCTAssertEqual(account.scheduled.item(person, 60)?.message.text, "new")
        XCTAssertEqual(account.scheduled.item(person, 60)?.date, Date(timeIntervalSince1970: 9000))
        server.push(TDObject("updateDeleteMessages", ["chat_id": person, "message_ids": [52, 60], "is_permanent": true, "from_cache": false]))
        XCTAssertEqual(account.scheduled.messages(person).map(\.id), [50])
        XCTAssertEqual(account.history.messages(person).map(\.id), before)
        XCTAssertTrue(account.history.messages(person).allSatisfy { $0.deletedAt == nil })
        account.reschedule(person, 50, nil)
        account.reschedule(person, 50, .at(Date(timeIntervalSince1970: 7000), repeatEvery: 86400))
        XCTAssertEqual(sent("editMessageSchedulingState").count, 2)
        try tearDownChecks()
    }

    func testScheduledPlaceAsksForADate() throws {
        pane.show(person)
        pane.setPlace(.scheduled)
        var asked: ((SendOptions.Schedule?) -> Void)?
        pane.pickSchedule = { asked = $0 }
        XCTAssertFalse(say("wait"))
        asked?(nil)
        XCTAssertEqual(draft, "wait", "given up: the text stays")
        XCTAssertTrue(sent().isEmpty)
        XCTAssertFalse(say("wait"))
        asked?(.whenOnline)
        XCTAssertEqual(draft, "")
        XCTAssertEqual(sent().last?.object("options")?.object("scheduling_state")?.type, "messageSchedulingStateSendWhenOnline")
        XCTAssertTrue(pane.send([[["@type": "inputMessageDice", "emoji": "🎲"]]]), "asks, then goes on by itself")
        // Another chat opened meanwhile: nothing goes anywhere.
        pane.show(group)
        asked?(.whenOnline)
        XCTAssertEqual(sent().count, 1)
        XCTAssertNil(pane.place)
    }

    func testCommentsGoToTheDiscussionGroup() throws {
        status(["@type": "chatMemberStatusCreator"], chat: channel)
        pane.show(channel)
        pane.setPlace(.comments(chat: group, thread: 88))
        pane.setReply(91)
        XCTAssertTrue(say("a comment"))
        let request = try XCTUnwrap(sent().last)
        XCTAssertEqual(request.int("chat_id"), group, "never to the channel")
        XCTAssertEqual(request.object("topic_id")?.int("message_thread_id"), 88)
        XCTAssertEqual(request.object("reply_to")?.int("message_id"), 91)
        // Commenting needs no membership, unless the group asks for it.
        status(["@type": "chatMemberStatusLeft"], chat: group)
        XCTAssertEqual(pane.composerMode(), .send)
        status(["@type": "chatMemberStatusLeft"], chat: group, ["join_to_send_messages": true])
        XCTAssertEqual(pane.composerMode(), .join)
        pane.setPlace(nil)
        XCTAssertNil(pane.sendDefaults.topic)
        XCTAssertTrue(say("a post"))
        XCTAssertEqual(sent().last?.int("chat_id"), channel)
        try tearDownChecks()
    }
}
