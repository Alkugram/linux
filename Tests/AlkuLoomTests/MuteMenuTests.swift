@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import LoomCore
import TDClient
import XCTest

/// Mute ▸ Mute Until..., Sound ▸ and the date picker (branch mac5-polish).
final class MuteMenuTests: XCTestCase {
    func makeController() -> (ChatMenuController, Account) {
        let account = Account(config: AccountConfig(directory: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mute-\(UUID().uuidString)"),
                                                    testDC: true, credentials: .tdlibSampleForTestDC))
        let strings = Strings(language: "en")
        let pane = ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: Palette.builtIn("day")!, scale: 1), strings: strings)
        let controller = ChatMenuController(account: account, strings: strings, pane: pane, menu: MenuOverlay())
        controller.log = { _ in }
        account.store.apply(TDObject("updateNewChat", ["chat": [
            "@type": "chat", "id": 10, "title": "Ann", "type": ["@type": "chatTypePrivate", "user_id": 10],
            "notification_settings": ["@type": "chatNotificationSettings", "mute_for": 0, "use_default_sound": false, "sound_id": "77", "show_preview": true],
        ]]))
        return (controller, account)
    }

    func testListsAreTheMacs() {
        XCTAssertEqual(ChatListMenuModel.muteItems().map(\.id), ["mute3600", "mute28800", "mute259200", "-", "muteUntil", "muteForever", "-", "sound"])
        XCTAssertEqual(ChatMenuModel.muteItems().map(\.id).suffix(5), ["-", "muteUntil", "muteForever", "-", "sound"])
    }

    func testSoundIsASubmenuOfASubmenu() async throws {
        let (controller, _) = makeController()
        controller.send = { request in
            XCTAssertEqual(request.type, "getSavedNotificationSounds")
            return TDObject("notificationSounds", ["notification_sounds": [["@type": "notificationSound", "id": "77", "title": "Bell.mp3", "sound": ["@type": "file", "id": 5]],
                                                                           ["@type": "notificationSound", "id": "78", "title": ""]]])
        }
        controller.loadSounds()
        for _ in 0..<50 where controller.sounds.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(controller.sounds.map(\.title), ["Bell", "#"])
        let root = [MenuItem("mute", "", "Mute", submenu: true), MenuItem("unmute", "", "Unmute")]
        let (entries, rows) = NativeMenus.entries(root, title: { $0.fallback }, shortcut: { _ in "" }, submenu: { item in
            item.id == "mute" ? controller.muteSubmenu(ChatListMenuModel.muteItems(), chatId: 10) : controller.unmuteSubmenu(chatId: 10)
        })
        let sound = try XCTUnwrap(entries[0].submenu.last)
        XCTAssertEqual(sound.submenu.map(\.title), ["Default", "None", "", "Bell", "#"])
        XCTAssertTrue(sound.submenu.allSatisfy(\.hovers))
        XCTAssertEqual(sound.submenu.map { entry -> Bool in if case let .record(r) = entry.data { return r["check"]?.isTruthy ?? false }; return false },
                       [false, false, false, true, false])
        XCTAssertFalse(entries[0].picksWithSubmenu)
        XCTAssertTrue(entries[1].picksWithSubmenu, "a click on Unmute unmutes")
        XCTAssertEqual(entries[1].submenu.map(\.title), ["Sound"])
        XCTAssertEqual(NativeMenus.row(at: [0, 7, 3], in: rows)?.0.item.id, "sound.77")
        XCTAssertNil(NativeMenus.row(at: [1], in: rows)?.1)
        XCTAssertNil(NativeMenus.row(at: [0, 7, 9], in: rows))
    }

    func testSettingASoundKeepsTheOtherSettings() async throws {
        let (controller, account) = makeController()
        var sent: TDObject?
        controller.send = { request in
            if request.type == "getChat" { return account.store.chats[10]!.raw }
            sent = request
            return TDObject("ok", [:])
        }
        controller.setSound(10, "sound.none")
        for _ in 0..<50 where sent == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        let settings = try XCTUnwrap(sent?.object("notification_settings"))
        XCTAssertEqual(sent?.type, "setChatNotificationSettings")
        XCTAssertFalse(settings.bool("use_default_sound"))
        XCTAssertEqual(settings.int("sound_id"), 0)
        XCTAssertTrue(settings.bool("show_preview"))
        XCTAssertEqual(controller.currentSound(10), "sound.77")
    }

    func testMuteUntilMutesForTheTimeLeft() {
        let (controller, account) = makeController()
        controller.loadsFromServer = false
        account.client.onUpdate = { account.store.apply($0) }
        controller.onMuteUntil = { $0(Date().addingTimeInterval(7200)) }
        controller.muteSubmenu(ChatListMenuModel.muteItems(), chatId: 10).pick("muteUntil")
        let left = account.store.chats[10]?.raw.object("notification_settings")?.int("mute_for") ?? 0
        XCTAssertTrue((7198...7200).contains(left))
    }

    func testDatePicker() {
        let selector = DateSelector(strings: Strings(language: "en"))
        let now = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 10, minute: 5))!
        selector.now = { now }
        var chosen: Date?
        selector.open(title: "T", button: "B") { chosen = $0 }
        guard case let .record(today) = selector.moment(now), case let .record(later) = selector.moment(now.addingTimeInterval(14 * 86400)),
              case let .record(month) = selector.month(now) else { return XCTFail() }
        XCTAssertEqual(today["title"]?.asString, "Today")
        XCTAssertEqual(later["title"]?.asString, "Jan 5, 2027")
        XCTAssertEqual(month["monthName"]?.asString, "December")
        XCTAssertEqual(month["days"]?.asList?.count, 31)
        XCTAssertEqual(month["onlyFuture"], .bool(true))
        selector.finish(.record(["date": .double(now.timeIntervalSince1970 + 60)]))
        XCTAssertEqual(chosen, now.addingTimeInterval(60))
        XCTAssertFalse(selector.isOpen)
    }

    func testSharedLinkCarriesTheComment() {
        XCTAssertEqual(ChatShare.linkText("https://t.me/a%20b", comment: ""), "https://t.me/a b")
        XCTAssertEqual(ChatShare.linkText("https://t.me/alku", comment: "look"), "https://t.me/alku\nlook")
    }
}
