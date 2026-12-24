@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import LoomCore
import LoomUI
import XCTest

/// Native menus (branch mac4-desktop): what `NativeMenus` hands Loom's presenter.
final class NativeMenusTests: XCTestCase {
    func field(_ value: Value, _ key: String) -> Value? {
        if case let .record(record) = value { return record[key] }
        return nil
    }

    func testEntriesCarrySubmenusShortcutsAndIcons() {
        let items = [
            MenuItem("reply", "", "Reply", icon: "menu_reply", shortcut: "R"),
            .separator,
            MenuItem("mute", "", "Mute", icon: "menu_mute", submenu: true),
            MenuItem("forward", "", "Forward", icon: "menu_forward", submenu: true),
            MenuItem("note", "", "Just a note", kind: .info),
            MenuItem("channel", "", "Channel", icon: "icon.profile.menu_channel"),
        ]
        var picked: [String] = []
        let mute = MenuSubmenu(items: ChatMenuModel.muteItems(), title: { $0.fallback }) { picked.append($0) }
        let (entries, rows) = NativeMenus.entries(items, title: { $0.fallback }, shortcut: { MessageMenu.shortcutText($0.shortcut) },
                                                  submenu: { $0.id == "mute" ? mute : nil })
        XCTAssertEqual(entries.count, items.count)
        XCTAssertEqual(entries[0].key, "Ctrl+R")
        XCTAssertEqual(field(entries[0].data, "icon")?.asString, "icon.menu.menu_reply")
        XCTAssertTrue(entries[1].separator)
        XCTAssertEqual(entries[2].submenu.count, ChatMenuModel.muteItems().count)
        XCTAssertEqual(field(entries[2].data, "sub")?.isTruthy, true)
        // Forward has no submenu to show: a plain row without the chevron.
        XCTAssertTrue(entries[3].submenu.isEmpty)
        XCTAssertEqual(field(entries[3].data, "sub")?.isTruthy, false)
        XCTAssertTrue(entries[4].inert)
        XCTAssertFalse(entries[4].selectable)
        XCTAssertEqual(field(entries[5].data, "icon")?.asString, "icon.profile.menu_channel")
        rows[2].submenu?.pick(ChatMenuModel.muteItems()[0].id)
        XCTAssertEqual(picked, [ChatMenuModel.muteItems()[0].id])
    }

    func testEscapeClosesAMenuInTheWindow() {
        let menu = MenuOverlay()
        XCTAssertFalse(menu.takesEscape(53), "nothing is open")
        menu.open([MenuItem("reply", "", "Reply")], at: .zero, in: CGSize(width: 800, height: 600), title: { $0.fallback }) { _ in XCTFail("nothing was picked") }
        XCTAssertFalse(menu.takesEscape(36))
        XCTAssertTrue(menu.isOpen)
        XCTAssertTrue(menu.takesEscape(53))
        XCTAssertFalse(menu.isOpen)
    }

    func testChatMenuSubmenus() {
        let account = Account(config: AccountConfig(directory: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("native-\(UUID().uuidString)"),
                                                    testDC: true, credentials: .tdlibSampleForTestDC))
        let strings = Strings(language: "en")
        let pane = ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: Palette.builtIn("day")!, scale: 1), strings: strings)
        let controller = ChatMenuController(account: account, strings: strings, pane: pane, menu: MenuOverlay())
        let info = ChatMenuChat(kind: .supergroup, autoDeleteTime: 86400)
        XCTAssertEqual(controller.submenu("mute", info: info, chatId: 10)?.items.map(\.id), ChatMenuModel.muteItems().map(\.id))
        let autoDelete = controller.submenu("autoDelete", info: info, chatId: 10)
        XCTAssertNotNil(autoDelete)
        XCTAssertTrue(autoDelete!.items.contains { autoDelete!.title($0).hasSuffix(" ✓") }, "the current time is ticked")
        XCTAssertNotNil(controller.submenu("rules", info: info, chatId: 10))
        XCTAssertNil(controller.submenu("info", info: info, chatId: 10))
    }

    func testWidthMatchesTheInWindowMenu() {
        let items = [MenuItem("reply", "", "Reply", icon: "menu_reply", shortcut: "R"), MenuItem("copy", "", "Copy Text", icon: "menu_copy")]
        let layout = MenuOverlay.layout(items, at: .zero, alignRight: false, in: CGSize(width: 1000, height: 800), title: { $0.fallback })
        XCTAssertEqual(Double(MenuOverlay.width(items, title: { $0.fallback }, shortcut: { MessageMenu.shortcutText($0.shortcut) })),
                       field(layout, "w")?.asDouble ?? -1, accuracy: 0.5)
    }

    /// Without a compositor the menu is drawn in the window: the full picker needs that strip's place too.
    func testTheInWindowMenuTellsWhereItsStripIs() {
        let menu = MenuOverlay()
        menu.open([MenuItem("copy", "", "Copy Text")], at: CGPoint(x: 400, y: 300), in: CGSize(width: 1000, height: 800), title: { $0.fallback },
                  reactions: ["👍", "🔥"], moreReactions: {}) { _ in }
        XCTAssertEqual(menu.strip.visible, ["👍", "🔥"])
        XCTAssertEqual(menu.strip.bar.maxY, 290)
        XCTAssertEqual(menu.strip.bar.width, 120)
        // A reaction flies from its cell: two of 40 points in the middle of the bar.
        let bar = menu.strip.bar
        var from: CGPoint?
        menu.open([MenuItem("copy", "", "Copy Text")], at: CGPoint(x: 400, y: 300), in: CGSize(width: 1000, height: 800), title: { $0.fallback },
                  reactions: ["👍", "🔥"], react: { _ in from = menu.pickedReaction }) { _ in }
        menu.handle([.string("react"), .string("🔥")])
        XCTAssertEqual(from, CGPoint(x: bar.minX + 20 + 1 + 40 + 18.5, y: bar.midY))
        XCTAssertNil(menu.pickedReaction)
        menu.open([MenuItem("copy", "", "Copy Text")], at: .zero, in: CGSize(width: 1000, height: 800), title: { $0.fallback }) { _ in }
        XCTAssertTrue(menu.strip.visible.isEmpty)
    }

    /// ChatHistoryRowActions: seven reactions and the expand button make a 320-point bar in a 340-by-60 view; fewer than
    /// six are centred in the bar.
    func testReactionStripMatchesTheMac() {
        let seven = NativeMenus.stripLayout(7)
        XCTAssertEqual(seven.bar, 320)
        XCTAssertEqual(seven.inset, 1)
        XCTAssertEqual(seven.size, CGSize(width: 340, height: 60))
        XCTAssertEqual(NativeMenus.stripLayout(12).bar, 320)
        let three = NativeMenus.stripLayout(3)
        XCTAssertEqual(three.bar, 160)
        XCTAssertEqual(three.inset, 21)
        // Its capsule ends 30 points past the menu's right edge, 10 above its top (Loom's topPanelFrame).
        let menu = CGRect(x: 100, y: 200, width: 250, height: 200)
        let frame = LoomMenuPresenter.topPanelFrame(menu: menu, size: seven.size, extra: 0)
        XCTAssertEqual(frame.maxX - 10, menu.maxX + 30)
        XCTAssertEqual(menu.minY - (frame.maxY - 15), 10)
    }
}
