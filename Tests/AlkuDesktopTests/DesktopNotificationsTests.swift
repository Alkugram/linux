@testable import AlkuDesktop
import AlkuCore
import Foundation
import TDClient
import XCTest

final class DesktopNotificationsTests: XCTestCase {
    var settings: [String: Bool] = [:]

    func makeStore() -> Store {
        let store = Store()
        store.apply(TDObject("updateOption", ["name": "my_id", "value": ["@type": "optionValueInteger", "value": 1]]))
        store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": 7, "first_name": "Anna", "last_name": "K.", "type": ["@type": "userTypeRegular"]]]))
        for (id, title, type, mute) in [
            (Int64(7), "Anna", ["@type": "chatTypePrivate", "user_id": 7] as [String: Any], 0),
            (-100, "Linux Porting", ["@type": "chatTypeSupergroup", "supergroup_id": 100, "is_channel": false], 0),
            (-200, "News", ["@type": "chatTypeSupergroup", "supergroup_id": 200, "is_channel": true], 0),
            (-300, "Muted", ["@type": "chatTypeBasicGroup", "basic_group_id": 300], 3600),
            (9, "Secret", ["@type": "chatTypeSecret", "secret_chat_id": 1, "user_id": 7], 0),
        ] {
            store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": id, "title": title, "type": type,
                                                             "notification_settings": ["@type": "chatNotificationSettings", "use_default_mute_for": false, "mute_for": mute]]]))
        }
        return store
    }

    func makePolicy(_ store: Store) -> NotificationPolicy {
        settings = ["notifications.enabled": true, "notifications.previews": true]
        let policy = NotificationPolicy(store: store, setting: { [unowned self] in self.settings[$0] ?? false },
                                        localize: { key, english in key == "Notification.LockedPreview" ? "Вам новое сообщение" : english })
        policy.now = { Date(timeIntervalSince1970: 1_000_000) }
        policy.avatarPath = { "/tmp/avatar-\($0).png" }
        return policy
    }

    func message(_ chatId: Int64, from sender: Int64 = 7, text: String = "Hello", outgoing: Bool = false, date: Int = 1_000_000) -> TDObject {
        TDObject("updateNewMessage", ["message": ["@type": "message", "id": 55, "chat_id": chatId, "date": date, "is_outgoing": outgoing,
                                                   "sender_id": ["@type": "messageSenderUser", "user_id": sender],
                                                   "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text]]]])
    }

    func testLockedNotificationsNameNobody() {
        let store = makeStore(), policy = makePolicy(store)
        let update = TDObject("updateNewMessage", ["message": ["@type": "message", "id": 1, "chat_id": 7, "date": Int(Date().timeIntervalSince1970), "is_outgoing": false,
                                                               "sender_id": ["@type": "messageSenderUser", "user_id": 7],
                                                               "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "the secret plan"]]]])
        policy.avatarPath = { _ in "/tmp/face.png" }
        XCTAssertEqual(policy.notification(for: update)?.body, "the secret plan")
        policy.isLocked = { true }
        let locked = policy.notification(for: update)
        XCTAssertEqual(locked?.title, "AlkuGram")
        XCTAssertEqual(locked?.body, "Вам новое сообщение")
        XCTAssertNil(locked?.image)
    }

    func testTheAccountIsNamedWhenSeveralNotify() {
        let policy = makePolicy(makeStore())
        policy.accountName = { "Work" }
        XCTAssertEqual(policy.notification(for: message(7))?.title, "Anna → Work")
        policy.isLocked = { true }
        XCTAssertEqual(policy.notification(for: message(7))?.title, "AlkuGram")
    }

    func testSpoilersStayHidden() {
        let policy = makePolicy(makeStore())
        var update = message(7, text: "He dies")
        var inner = update.object("message")!
        inner["content"] = ["@type": "messageText", "text": ["@type": "formattedText", "text": "He dies", "entities": [
            ["@type": "textEntity", "offset": 3, "length": 4, "type": ["@type": "textEntityTypeSpoiler"]] as [String: Any]]] as [String: Any]] as [String: Any]
        update["message"] = inner.fields
        let body = policy.notification(for: update)?.body ?? ""
        XCTAssertTrue(body.hasPrefix("He "))
        XCTAssertEqual(body.count, 7)
        XCTAssertFalse(body.contains("dies"))
    }

    func testWhatNotifies() {
        let store = makeStore()
        let policy = makePolicy(store)
        XCTAssertEqual(policy.notification(for: message(7)),
                       DesktopNotification(chatId: 7, messageId: 55, title: "Anna", body: "Hello", image: "/tmp/avatar-7.png"))
        // Groups name the sender, as the Mac's subtitle does.
        XCTAssertEqual(policy.notification(for: message(-100))?.body, "Anna K.: Hello")
        XCTAssertEqual(policy.notification(for: message(-200))?.title, "News")
        XCTAssertNil(policy.notification(for: message(-300)), "muted chat")
        XCTAssertNil(policy.notification(for: message(7, outgoing: true)), "own message")
        XCTAssertNil(policy.notification(for: message(7, from: 1)), "sent from another device")
        XCTAssertNil(policy.notification(for: message(7, date: 1_000_000 - 3600)), "old message after a reconnect")
        XCTAssertNil(policy.notification(for: message(12345)), "unknown chat")
        // Secret chats never show the text.
        XCTAssertEqual(policy.notification(for: message(9))?.body, "Вам новое сообщение")

        policy.isChatVisible = { $0 == 7 }
        XCTAssertNil(policy.notification(for: message(7)), "the chat is open in the active window")
        policy.isChatVisible = { _ in false }

        settings["notifications.previews"] = false
        XCTAssertEqual(policy.notification(for: message(7))?.body, "Вам новое сообщение")
        settings["notifications.enabled"] = false
        XCTAssertNil(policy.notification(for: message(7)))
    }

    /// A forum topic names itself, follows its own mute before the chat's, and is what is opened.
    func testTopicsNotifyForThemselves() {
        let store = makeStore(), policy = makePolicy(store), server = FakeTDServer(), client = TDClient(fake: server)
        client.deliver = { $0() }
        let topics = TopicStore(client: client, store: store)
        policy.topics = topics
        func topic(_ chat: Int64, _ id: Int, mute: Int, own: Bool) {
            topics.insert(TDObject("forumTopic", ["info": ["@type": "forumTopicInfo", "forum_topic_id": id, "name": "t\(id)"],
                                                  "notification_settings": ["@type": "chatNotificationSettings", "use_default_mute_for": !own, "mute_for": mute]]), chat)
        }
        topic(-100, 3, mute: 0, own: false)
        topic(-100, 4, mute: 3600, own: true)
        topic(-300, 5, mute: 0, own: true)
        func inTopic(_ chat: Int64, _ id: Int) -> TDObject {
            let update = message(chat)
            var fields = update.object("message")!.fields
            fields["topic_id"] = ["@type": "messageTopicForum", "forum_topic_id": id]
            return TDObject("updateNewMessage", ["message": fields])
        }
        XCTAssertEqual(policy.notification(for: inTopic(-100, 3))?.title, "Linux Porting → t3")
        XCTAssertEqual(policy.notification(for: inTopic(-100, 3))?.topic, .forum(3))
        XCTAssertNil(policy.notification(for: inTopic(-100, 4)), "muted topic")
        XCTAssertNotNil(policy.notification(for: inTopic(-300, 5)), "a topic unmuted in a muted chat")
        XCTAssertNil(policy.notification(for: inTopic(-300, 6)))
        policy.isTopicVisible = { $1 == .forum(3) }
        policy.isChatVisible = { _ in true }
        XCTAssertNil(policy.notification(for: inTopic(-100, 3)))
        XCTAssertNotNil(policy.notification(for: inTopic(-100, 7)), "another topic of the open forum")
    }

    func testMuteFollowsTheChatAndItsScope() {
        let store = makeStore()
        let policy = makePolicy(store)
        let follow = TDObject("updateChatNotificationSettings", ["chat_id": -100, "notification_settings": ["@type": "chatNotificationSettings", "use_default_mute_for": true, "mute_for": 0]])
        policy.apply(follow)
        store.apply(follow)
        XCTAssertNotNil(policy.notification(for: message(-100)))
        policy.apply(TDObject("updateScopeNotificationSettings", ["scope": ["@type": "notificationSettingsScopeGroupChats"],
                                                                  "notification_settings": ["@type": "scopeNotificationSettings", "mute_for": 86400]]))
        XCTAssertTrue(policy.isMuted(-100))
        XCTAssertNil(policy.notification(for: message(-100)), "groups are muted by default")
        XCTAssertNotNil(policy.notification(for: message(7)), "private chats are not")
        let unmute = TDObject("updateChatNotificationSettings", ["chat_id": -300, "notification_settings": ["@type": "chatNotificationSettings", "use_default_mute_for": false, "mute_for": 0]])
        policy.apply(unmute)
        XCTAssertNotNil(policy.notification(for: message(-300)))
    }

    func testPreviewsTonesAndFocus() {
        let store = makeStore()
        let policy = makePolicy(store)
        var tones: [String: String] = ["notifications.tone": "modern.4"]
        policy.localTone = { tones[$0] }
        XCTAssertEqual(policy.notification(for: message(7))?.tone, "modern.4", "the app's tone")
        let scope = TDObject("updateScopeNotificationSettings", ["scope": ["@type": "notificationSettingsScopePrivateChats"], "notification_settings": [
            "@type": "scopeNotificationSettings", "mute_for": 0, "show_preview": false, "sound_id": "12"] as [String: Any]])
        store.apply(scope)
        policy.apply(scope)
        XCTAssertEqual(policy.notification(for: message(7))?.body, "Вам новое сообщение", "no previews for private chats")
        XCTAssertEqual(policy.notification(for: message(7))?.tone, "cloud.12")
        let own = TDObject("updateChatNotificationSettings", ["chat_id": 7, "notification_settings": [
            "@type": "chatNotificationSettings", "use_default_mute_for": true, "mute_for": 0, "use_default_show_preview": false, "show_preview": true, "use_default_sound": true] as [String: Any]])
        store.apply(own)
        policy.apply(own)
        tones["notifications.tone.chat.7"] = "classic.1"
        XCTAssertEqual(policy.notification(for: message(7))?.body, "Hello", "the chat's own setting")
        XCTAssertEqual(policy.notification(for: message(7))?.tone, "classic.1")
        policy.isActive = { true }
        XCTAssertNil(policy.notification(for: message(7)), "the window is active")
        settings["notifications.inFocus"] = true
        XCTAssertNotNil(policy.notification(for: message(7)))
    }

    func testReactionsNotify() {
        let store = makeStore()
        let policy = makePolicy(store)
        func reaction(_ user: Int64) -> TDObject {
            TDObject("updateMessageUnreadReactions", ["chat_id": 7, "message_id": 5, "unread_reaction_count": 1, "unread_reactions": [
                ["@type": "unreadReaction", "type": ["@type": "reactionTypeEmoji", "emoji": "🔥"], "sender_id": ["@type": "messageSenderUser", "user_id": user]] as [String: Any]]])
        }
        XCTAssertEqual(policy.notification(for: reaction(7))?.body, "Anna K.: 🔥")
        XCTAssertNil(policy.notification(for: reaction(7)), "told once")
        policy.apply(TDObject("updateReactionNotificationSettings", ["notification_settings": ["@type": "reactionNotificationSettings", "message_reaction_source": ["@type": "reactionNotificationSourceContacts"], "sound_id": "0", "show_preview": false] as [String: Any]]))
        XCTAssertNil(policy.notification(for: reaction(8)), "not a contact")
        store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": 8, "first_name": "Ben", "is_contact": true, "type": ["@type": "userTypeRegular"]] as [String: Any]]))
        XCTAssertEqual(policy.notification(for: reaction(8)), nil, "already seen")
        let next = policy.notification(for: TDObject("updateMessageUnreadReactions", ["chat_id": 7, "message_id": 6, "unread_reactions": reaction(8)["unread_reactions"] ?? []]))
        XCTAssertEqual(next?.body, "New reaction to your message")
        XCTAssertEqual(next?.tone, "none")
    }

    func testNotifyArguments() {
        let arguments = DesktopNotifier.arguments(DesktopNotification(chatId: 7, messageId: 55, title: "Anna", body: "Hello", image: "/tmp/a.png"))
        XCTAssertEqual(arguments.signature, "(susssasa{sv}i)")
        XCTAssertEqual(arguments[0]?.asString, "AlkuGram")
        XCTAssertEqual(arguments[2]?.asString, "org.alkugram.AlkuGram")
        XCTAssertEqual(arguments[3]?.asString, "Anna")
        XCTAssertEqual(arguments[5], .strings(["default", "Open"]))
        guard case let .dict(hints)? = arguments[6] else { return XCTFail("hints") }
        XCTAssertEqual(hints.first { $0.0 == "image-path" }?.1, .string("/tmp/a.png"))
        XCTAssertEqual(hints.first { $0.0 == "desktop-entry" }?.1, .string("org.alkugram.AlkuGram"))
    }

    /// Hidden chats (TDVeil): nothing pops up for them and the badge does not count them, also while another space is open.
    func testHiddenChatsNeitherNotifyNorCount() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hidden-badge-\(UUID().uuidString)/account")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let server = FakeTDServer(), client = TDClient(fake: server)
        client.deliver = { $0() }
        let account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        settings = ["notifications.badge": true, "notifications.countMessages": true, "notifications.groups": true, "notifications.channels": true, "notifications.enabled": true, "notifications.previews": true]
        account.countDelay = 0
        let badge = LauncherBadge(bus: nil, store: account.store, setting: { [unowned self] in self.settings[$0] ?? false })
        let policy = NotificationPolicy(store: account.store, setting: { [unowned self] in self.settings[$0] ?? false }, localize: { $1 })
        policy.now = { Date(timeIntervalSince1970: 1_000_000) }
        var shown: [Int64] = []
        account.onRawUpdate = { update in
            badge.handle(update)
            if let notification = policy.notification(for: update) { shown.append(notification.chatId) }
        }
        server.push(TDObject("updateOption", ["name": "my_id", "value": ["@type": "optionValueInteger", "value": 1]]))
        for (id, unread) in [(Int64(7), 2), (8, 3)] {
            server.push(TDObject("updateUser", ["user": ["@type": "user", "id": id, "first_name": "P\(id)", "type": ["@type": "userTypeRegular"]]]))
            server.push(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": id, "title": "P\(id)", "type": ["@type": "chatTypePrivate", "user_id": id], "unread_count": unread,
                                                            "notification_settings": ["@type": "chatNotificationSettings", "use_default_mute_for": false, "mute_for": 0],
                                                            "positions": [["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": "\(id)", "is_pinned": false]]]]))
        }
        func count() {
            server.push(TDObject("updateUnreadChatCount", ["chat_list": ["@type": "chatListMain"], "unread_count": 2, "unread_unmuted_count": 2]))
            server.push(TDObject("updateUnreadMessageCount", ["chat_list": ["@type": "chatListMain"], "unread_count": 5, "unread_unmuted_count": 5]))
        }
        count()
        XCTAssertEqual(badge.count(), 5)
        XCTAssertTrue(account.hidden.hide([7]))
        count()
        XCTAssertEqual(badge.count(), 3, "messages")
        settings["notifications.countMessages"] = false
        XCTAssertEqual(badge.count(), 1, "chats")
        server.push(message(7))
        server.push(message(8, from: 8))
        XCTAssertEqual(shown, [8])
        account.hidden.enter([])
        server.push(message(7))
        XCTAssertEqual(shown, [8], "another space is open")
        XCTAssertEqual(badge.count(), 1)
    }

    func testBadgeCount() {
        let store = makeStore()
        settings = ["notifications.badge": true, "notifications.countMessages": true, "notifications.groups": true, "notifications.channels": false]
        let badge = LauncherBadge(bus: nil, store: store, setting: { [unowned self] in self.settings[$0] ?? false })
        for (id, order) in [(Int64(7), "5"), (-100, "4"), (-200, "3")] {
            store.apply(TDObject("updateChatPosition", ["chat_id": id, "position": ["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": order, "is_pinned": false]]))
        }
        store.apply(TDObject("updateChatReadInbox", ["chat_id": -200, "last_read_inbox_message_id": 0, "unread_count": 4]))
        store.apply(TDObject("updateChatReadInbox", ["chat_id": 7, "last_read_inbox_message_id": 0, "unread_count": 2]))
        store.apply(TDObject("updateUnreadChatCount", ["chat_list": ["@type": "chatListMain"], "unread_count": 2, "unread_unmuted_count": 2]))
        badge.handle(TDObject("updateUnreadMessageCount", ["chat_list": ["@type": "chatListMain"], "unread_count": 6, "unread_unmuted_count": 6]))
        XCTAssertEqual(badge.count(), 2, "the channel's 4 messages are left out")
        settings["notifications.channels"] = true
        XCTAssertEqual(badge.count(), 6)
        settings["notifications.countMessages"] = false
        XCTAssertEqual(badge.count(), 2, "chats")
        settings["notifications.badge"] = false
        XCTAssertEqual(badge.count(), 0)
    }

    func testVariantsRoundTrip() {
        let value = DBusValue.tuple([.string("a"), .uint32(3), .strings(["x", "y"]), .dict([("count", .int64(5)), ("on", .bool(true))]), .int32(-1)])
        XCTAssertEqual(value.roundTrip().description, value.description)
    }

    /// Over a real session bus (run under dbus-run-session; skipped without one): Notify reaches the fake daemon with
    /// the avatar and the desktop entry, and its click opens the chat.
    func testNotifyAndClickOverTheBus() throws {
        guard ProcessInfo.processInfo.environment["DBUS_SESSION_BUS_ADDRESS"] != nil,
              case let .success(serverBus) = DBusConnection.session() else { throw XCTSkip("no session bus") }
        guard case let .success(appBus) = DBusConnection.session() else { throw XCTSkip("no session bus") }
        // g_bus_get_sync shares one connection per process: the daemon and the app talk over it here.
        let server = FakeNotificationServer(bus: serverBus)
        server.log = { _ in }
        server.clicks = 0.05
        guard server.start() else { throw XCTSkip("a notification daemon already runs") }
        defer { server.stop() }
        let store = makeStore()
        let notifier = DesktopNotifier(bus: appBus, policy: makePolicy(store))
        var opened: [Int64] = []
        var shown: [UInt32] = []
        var steps: [String] = []
        notifier.onActivationToken = { steps.append($0) }
        notifier.onOpen = { opened.append($0); steps.append("open") }
        notifier.onShow = { shown.append($1) }
        notifier.handle(message(-100))
        runGLibLoop(for: 3) { !opened.isEmpty }
        XCTAssertEqual(shown, [1])
        XCTAssertEqual(opened, [-100])
        XCTAssertEqual(steps, ["token-1", "open"], "the desktop's leave to come to the front goes first")
        let notify = try XCTUnwrap(server.calls.first { $0.method == "Notify" })
        XCTAssertEqual(notify.arguments[3]?.asString, "Linux Porting")
        XCTAssertEqual(notify.arguments[4]?.asString, "Anna K.: Hello")
    }

    func testCallNotificationArguments() {
        let arguments = CallNotifier.arguments(title: "Lena", body: "is calling you...", accept: "Accept", decline: "Decline", image: nil)
        XCTAssertEqual(arguments.signature, "(susssasa{sv}i)")
        XCTAssertEqual(arguments[3]?.asString, "Lena")
        XCTAssertTrue(arguments.description.contains("call.incoming"))
    }

    /// An incoming call's notification: Accept comes back as an answer, and a call that ends withdraws it.
    func testCallNotificationOverTheBus() throws {
        guard ProcessInfo.processInfo.environment["DBUS_SESSION_BUS_ADDRESS"] != nil,
              case let .success(bus) = DBusConnection.session() else { throw XCTSkip("no session bus") }
        let server = FakeNotificationServer(bus: bus)
        server.log = { _ in }
        guard server.start() else { throw XCTSkip("a notification daemon already runs") }
        defer { server.stop() }
        let notifier = CallNotifier(bus: bus)
        var answers: [CallNotifier.Answer] = []
        var tokens: [String] = []
        notifier.onActivationToken = { tokens.append($0) }
        notifier.onAnswer = { answers.append($0) }
        notifier.show(title: "Lena", body: "", accept: "Accept", decline: "Decline", image: nil)
        runGLibLoop(for: 1) { false }
        let id = UInt32(server.calls.filter { $0.method == "Notify" }.count)
        server.click(id, action: "accept")
        runGLibLoop(for: 3) { !answers.isEmpty }
        XCTAssertEqual(answers, [.accept])
        XCTAssertEqual(tokens, ["token-\(id)"])
        notifier.show(title: "Lena", body: "", accept: "Accept", decline: "Decline", image: nil)
        notifier.hide() // before the daemon has answered
        runGLibLoop(for: 3) { server.calls.contains { $0.method == "CloseNotification" } }
        XCTAssertTrue(server.calls.contains { $0.method == "CloseNotification" })
    }
}
