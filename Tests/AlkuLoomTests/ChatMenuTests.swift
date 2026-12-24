@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import TDClient
import XCTest

final class ChatMenuTests: XCTestCase {
    func ids(_ items: [MenuItem]) -> [String] { items.map(\.id) }

    func testPrivateChatFollowsTheMac() {
        XCTAssertEqual(ids(ChatMenuModel.items(kind: .user, muted: false)),
                       ["edit", "info", "mute", "videoCall", "createGroup", "wallpaper", "export", "rules", "-", "autoDelete", "clear", "delete"])
        let items = ChatMenuModel.items(kind: .user, muted: false)
        XCTAssertTrue(items.first { $0.id == "mute" }!.submenu)
        XCTAssertEqual(items.first { $0.id == "mute" }!.key, "Chat.Context.EnableNotifications")
        XCTAssertTrue(items.first { $0.id == "delete" }!.destructive)
        XCTAssertEqual(items.first { $0.id == "delete" }!.key, "ChatList.Context.DeleteChat")
        let muted = ChatMenuModel.items(kind: .user, muted: true)
        XCTAssertEqual(muted[2].id, "unmute")
        XCTAssertEqual(muted[2].key, "Chat.Context.DisableNotifications")
        XCTAssertEqual(muted[2].icon, "menu_unmuted")
        XCTAssertFalse(muted[2].submenu)
    }

    func testBotSavedMessagesAndService() {
        XCTAssertEqual(ids(ChatMenuModel.items(kind: .bot, muted: false)),
                       ["edit", "info", "mute", "createGroup", "wallpaper", "export", "rules", "-", "clear", "delete"])
        XCTAssertEqual(ids(ChatMenuModel.items(ChatMenuChat(kind: .bot, isForumBot: true))), ["search"])
        XCTAssertEqual(ids(ChatMenuModel.items(kind: .savedMessages, muted: false)), ["edit", "info", "export", "rules", "-", "clear", "delete"])
        XCTAssertEqual(ids(ChatMenuModel.items(kind: .service, muted: true)), ["edit", "info", "unmute", "export", "rules", "-", "clear", "delete"])
    }

    func testGroupsAndChannelsByRole() {
        XCTAssertEqual(ids(ChatMenuModel.items(kind: .basicGroup, muted: false)),
                       ["edit", "info", "mute", "export", "rules", "blockAll", "unblockAll", "-", "autoDelete", "clear", "delete"])
        XCTAssertEqual(ChatMenuModel.items(kind: .basicGroup, muted: false).last?.key, "ChatList.Context.DeleteAndExit")
        XCTAssertEqual(ids(ChatMenuModel.items(ChatMenuChat(kind: .basicGroup, isAdmin: true, canManageVideoChats: true))),
                       ["edit", "info", "mute", "videoChat", "export", "rules", "blockAll", "unblockAll", "-", "autoDelete", "clear", "delete"])

        XCTAssertEqual(ids(ChatMenuModel.items(kind: .supergroup, muted: false)), ["edit", "info", "mute", "export", "rules", "-", "clear", "leave"])
        XCTAssertEqual(ids(ChatMenuModel.items(ChatMenuChat(kind: .supergroup, isPublic: true))), ["edit", "info", "mute", "export", "rules", "-", "leave"])
        XCTAssertEqual(ids(ChatMenuModel.items(kind: .supergroup, muted: false, isCreator: true)),
                       ["edit", "info", "mute", "videoChat", "export", "rules", "blockAll", "unblockAll", "-", "autoDelete", "clear", "leave"])
        XCTAssertEqual(ChatMenuModel.items(kind: .supergroup, muted: false).last?.key, "ChatList.Context.LeaveGroup")

        XCTAssertEqual(ids(ChatMenuModel.items(kind: .channel, muted: false)), ["edit", "info", "mute", "export", "rules", "-", "leave"])
        let owner = ChatMenuModel.items(kind: .channel, muted: false, isCreator: true)
        XCTAssertEqual(ids(owner), ["edit", "info", "mute", "videoChat", "export", "rules", "blockAll", "unblockAll", "-", "autoDelete", "clear", "leave"])
        XCTAssertEqual(owner.first { $0.id == "videoChat" }?.key, "PeerInfo.Action.LiveStream")
        XCTAssertEqual(owner.last?.key, "ChatList.Context.LeaveChannel")
        XCTAssertEqual(ids(ChatMenuModel.items(ChatMenuChat(kind: .channel, isProtected: true))), ["edit", "info", "mute", "rules", "-", "leave"])
    }

    func testMuteDurations() {
        let items = ChatMenuModel.muteItems().filter { ChatMenuModel.muteSeconds($0.id) != nil }
        XCTAssertEqual(items.map(\.key), ["ChatList.Mute.1Hour", "ChatList.Mute.4Hours", "ChatList.Mute.8Hours", "ChatList.Mute.1Day",
                                          "ChatList.Mute.3Days", "ChatList.Mute.Forever"])
        XCTAssertEqual(items.map { ChatMenuModel.muteSeconds($0.id) }, [3600, 14400, 28800, 86400, 259200, 2_147_483_647])
        XCTAssertNil(ChatMenuModel.muteSeconds("edit"))
    }

    func testAutoDeleteAndRules() {
        let (items, selected) = ChatMenuModel.autoDeleteItems(current: 0)
        XCTAssertEqual(ids(items), ["autoDelete0", "autoDelete86400", "autoDelete604800", "autoDelete2678400"])
        XCTAssertEqual(selected, "autoDelete0")
        XCTAssertEqual(ids(ChatMenuModel.autoDeleteItems(current: 3600).items).last, "autoDelete3600")
        XCTAssertEqual(ids(ChatMenuModel.ruleItems(kind: .supergroup)), ["rule.locked", "rule.noRead", "rule.noTyping"])
        XCTAssertEqual(ids(ChatMenuModel.ruleItems(kind: .user)), ["rule.locked", "rule.noRead", "rule.noTyping"])
    }

    func testWrap() {
        XCTAssertEqual(ChatMenuModel.wrap("Are you sure you want to leave this channel?"), ["Are you sure you want to leave", "this channel?"])
        XCTAssertEqual(ChatMenuModel.wrap("One\n\nTwo"), ["One", "Two"])
        XCTAssertTrue(ChatMenuModel.wrap(String(repeating: "word ", count: 40)).allSatisfy { $0.count <= 30 })
    }

    // MARK: - The controller

    func makeController(_ language: String = "en") -> (ChatMenuController, Account, MenuOverlay) {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("chatmenu-\(UUID().uuidString)")
        let account = Account(config: AccountConfig(directory: directory, testDC: true, credentials: .tdlibSampleForTestDC))
        let strings = Strings(language: language)
        let pane = ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: Palette.builtIn("day")!, scale: 1), strings: strings)
        let menu = MenuOverlay()
        let controller = ChatMenuController(account: account, strings: strings, pane: pane, menu: menu)
        controller.log = { _ in }
        account.store.apply(TDObject("updateNewChat", ["chat": [
            "@type": "chat", "id": 10, "title": "Ann", "type": ["@type": "chatTypePrivate", "user_id": 10],
            "notification_settings": ["@type": "chatNotificationSettings", "mute_for": 0],
        ]]))
        account.store.apply(TDObject("updateNewChat", ["chat": [
            "@type": "chat", "id": -100, "title": "Group", "type": ["@type": "chatTypeBasicGroup", "basic_group_id": 100],
        ]]))
        return (controller, account, menu)
    }

    func testDemoModeNeverSends() {
        let (controller, account, menu) = makeController()
        var sent: [String] = []
        controller.send = { sent.append($0.type); return TDObject("ok") }
        controller.loadsFromServer = false
        let bounds = CGSize(width: 1000, height: 700)
        let point = CGPoint(x: 900, y: 56)

        controller.open(chat: 10, at: point, in: bounds)
        XCTAssertTrue(menu.isOpen)
        XCTAssertEqual(ids(menu.items).prefix(3), ["edit", "info", "mute"])
        menu.pick("mute")
        XCTAssertEqual(ids(menu.items), ids(ChatMenuModel.muteItems()))
        menu.pick("mute3600")
        XCTAssertEqual(account.store.chats[10]?.muted, true)

        controller.open(chat: 10, at: point, in: bounds)
        XCTAssertEqual(menu.items[2].id, "unmute")
        menu.pick("unmute")
        XCTAssertEqual(account.store.chats[10]?.muted, false)

        for (item, choice) in [("clear", "clearForAll"), ("delete", "deleteForAll"), ("delete", "delete")] {
            controller.open(chat: 10, at: point, in: bounds)
            menu.pick(item)
            XCTAssertEqual(menu.items.first?.kind, .info)
            XCTAssertTrue(ids(menu.items).contains(choice), "\(item): \(ids(menu.items))")
            XCTAssertEqual(menu.items.last?.id, "cancel")
            menu.pick(choice)
        }
        for item in ["autoDelete", "rules"] {
            controller.open(chat: -100, at: point, in: bounds)
            menu.pick(item)
            menu.pick(ids(menu.items).first { $0 != "-" }!)
        }
        for item in ["blockAll", "delete"] {
            controller.open(chat: -100, at: point, in: bounds)
            menu.pick(item)
            if menu.isOpen { menu.pick(ids(menu.items).first { $0 == "deleteAndLeave" } ?? "cancel") }
        }
        let settle = expectation(description: "settle")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { settle.fulfill() }
        wait(for: [settle], timeout: 2)
        XCTAssertEqual(sent, [])
    }

    func testInfoAndCallbacks() {
        let (controller, _, menu) = makeController()
        controller.loadsFromServer = false
        var profile: Int64?
        var exported: Int64?
        controller.onProfile = { profile = $0 }
        controller.onExport = { exported = $0 }
        let bounds = CGSize(width: 1000, height: 700)
        controller.open(chat: 10, at: CGPoint(x: 900, y: 56), in: bounds)
        menu.pick("info")
        controller.open(chat: 10, at: CGPoint(x: 900, y: 56), in: bounds)
        menu.pick("export")
        XCTAssertEqual(profile, 10)
        XCTAssertEqual(exported, 10)
    }

    func testRussianTitles() {
        let (controller, _, _) = makeController("ru")
        XCTAssertEqual(controller.title(MenuItem("rules", "", "Chat Rules")), "Правила чата")
        XCTAssertEqual(controller.title(MenuItem("autoDelete86400", "", "")), "1 день")
        XCTAssertEqual(controller.title(MenuItem("mute3600", "ChatList.Mute.1Hour", "For 1 Hour")), "На час")
        let (english, _, _) = makeController()
        XCTAssertEqual(english.title(MenuItem("autoDelete604800", "", "")), "1 week")
        XCTAssertEqual(english.title(MenuItem("autoDelete2678400", "", "")), "1 month")
    }

    func testServerMuteSendsTheSettings() {
        let (controller, _, menu) = makeController()
        var requests: [TDObject] = []
        let done = expectation(description: "setChatNotificationSettings")
        controller.send = { request in
            requests.append(request)
            if request.type == "getChat" {
                return TDObject("chat", ["id": 10, "notification_settings": ["@type": "chatNotificationSettings", "mute_for": 0, "use_default_sound": true]])
            }
            if request.type == "setChatNotificationSettings" { done.fulfill() }
            return TDObject("ok")
        }
        controller.open(chat: 10, at: CGPoint(x: 900, y: 56), in: CGSize(width: 1000, height: 700))
        let opened = expectation(description: "menu")
        func check() { if menu.isOpen { opened.fulfill() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: check) } }
        check()
        wait(for: [opened], timeout: 3)
        menu.pick("mute")
        menu.pick("muteForever")
        wait(for: [done], timeout: 3)
        let settings = requests.last?.object("notification_settings")
        XCTAssertEqual(settings?.int("mute_for"), Int64(Int32.max))
        XCTAssertEqual(settings?.bool("use_default_mute_for"), false)
        XCTAssertEqual(settings?.bool("use_default_sound"), true)
    }
}
