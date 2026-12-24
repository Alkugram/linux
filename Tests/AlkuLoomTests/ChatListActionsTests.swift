@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import LoomCore
import TDClient
import XCTest

final class ChatListActionsTests: XCTestCase {
    func ids(_ items: [MenuItem]) -> [String] { items.map(\.id) }

    /// The row menu's groups as ChatListRowItem.chatListMenuItems builds them.
    func testRowMenuFollowsTheMac() {
        var user = ChatListMenuChat(kind: .user)
        user.folders = [(1, "Work", false, true)]
        XCTAssertEqual(ids(ChatListMenuModel.items(user)), ["pin", "mute", "markUnread", "-", "archive", "folders", "-", "clear", "delete"])
        user.pinned = true
        user.muted = true
        user.unread = true
        user.archived = true
        user.folder = 1
        XCTAssertEqual(ids(ChatListMenuModel.items(user)), ["unpin", "unmute", "markRead", "-", "unarchive", "folders", "removeFromFolder", "-", "clear", "delete"])
        XCTAssertEqual(ids(ChatListMenuModel.items(ChatListMenuChat(kind: .savedMessages))), ["pin", "markUnread", "-", "clear", "delete"])
        XCTAssertEqual(ids(ChatListMenuModel.items(ChatListMenuChat(kind: .channel))), ["pin", "mute", "markUnread", "-", "archive", "-", "leave"])
        var group = ChatListMenuChat(kind: .supergroup)
        group.isPublic = true
        XCTAssertEqual(ids(ChatListMenuModel.items(group)), ["pin", "mute", "markUnread", "-", "archive", "-", "leave"])
        XCTAssertEqual(ids(ChatListMenuModel.items(ChatListMenuChat(kind: .basicGroup))), ["pin", "mute", "markUnread", "-", "archive", "-", "clear", "delete"])
        XCTAssertTrue(ChatListMenuModel.items(ChatListMenuChat(kind: .user)).first { $0.id == "mute" }!.submenu)
    }

    func testSubmenusAndSwipes() {
        XCTAssertEqual(ids(ChatListMenuModel.muteItems()), ["mute3600", "mute28800", "mute259200", "-", "muteUntil", "muteForever", "-", "sound"])
        var chat = ChatListMenuChat(kind: .user)
        chat.folders = [(1, "Work", true, true), (2, "Home", false, false)]
        let folders = ChatListMenuModel.folderItems(chat)
        XCTAssertEqual(ids(folders), ["folder1", "folder2"])
        XCTAssertTrue(folders[0].fallback.hasSuffix("✓"))
        XCTAssertEqual(folders[1].kind, .info)
        XCTAssertEqual(ids(ChatListMenuModel.archiveItems(collapsed: false)), ["collapse", "-", "archiveSettings"])
        XCTAssertEqual(ids(ChatListMenuModel.archiveItems(collapsed: true)).first, "expand")
        let swipes = ChatListMenuModel.swipes(ChatListMenuChat(kind: .user), allChats: true)
        XCTAssertEqual(swipes.leading, ["unread"])
        XCTAssertEqual(swipes.trailing, ["pin", "delete", "archive"])
        XCTAssertEqual(ChatListMenuModel.swipes(ChatListMenuChat(kind: .user), allChats: false).trailing, ["pin", "delete"])
        XCTAssertTrue(ChatListMenuModel.swipes(ChatListMenuChat(kind: .savedMessages), allChats: true).trailing.isEmpty)
    }

    // MARK: - Folders in demo mode

    func makeAccount() -> Account {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("chatlist-\(UUID().uuidString)")
        let account = Account(config: AccountConfig(directory: directory, testDC: true, credentials: .tdlibSampleForTestDC))
        for (id, type) in [(Int64(1), ["@type": "chatTypePrivate", "user_id": 1] as [String: Any]), (-2, ["@type": "chatTypeBasicGroup", "basic_group_id": 2])] {
            account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": id, "title": "c\(id)", "type": type,
                                                                    "positions": [["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": "\(10 - id)", "is_pinned": false]]]]))
        }
        return account
    }

    func testFoldersTakeOnlyChatsTheyDoNotShow() {
        let service = ChatFolderService(account: makeAccount())
        service.loadsFromServer = false
        service.log = { _ in }
        var rules = ChatFolderRules(title: "Work", icon: "Work")
        rules.included = [1]
        let saved = expectation(description: "saved")
        var folder: Int64 = 0
        Task { @MainActor in folder = try await service.save(rules, id: nil); saved.fulfill() }
        wait(for: [saved], timeout: 5)
        XCTAssertFalse(service.takes(1, .folder(folder)))
        XCTAssertTrue(service.takes(-2, .folder(folder)))
        XCTAssertFalse(service.takes(-2, .folder(999)), "a folder whose definition is not read yet")
        XCTAssertFalse(service.takes(1, .main), "not in the archive")
        XCTAssertEqual(FolderMagnifier.magnification(distance: 0, length: 60), 1.7, accuracy: 0.001)
        XCTAssertEqual(FolderMagnifier.magnification(distance: 200, length: 60), 1)
        XCTAssertEqual(folderDropScroll(position: 300, length: 300, offset: 10, content: 400), 18)
        XCTAssertEqual(folderDropScroll(position: 150, length: 300, offset: 10, content: 400), 10)
    }

    func testEditorCreatesAFolderWithoutSending() {
        let account = makeAccount()
        let service = ChatFolderService(account: account)
        service.loadsFromServer = false
        var sent: [String] = []
        service.send = { sent.append($0.type); return TDObject("ok") }
        service.log = { _ in }
        let editor = FolderEditorLibrary(account: account, strings: Strings(language: "en"), service: service)
        editor.begin(nil)
        XCTAssertNil(editor.folderId)
        // The picker: Groups and chat 1.
        let picker = FolderPicker(include: true, rules: editor.draft, limit: 100)
        picker.toggle("cat.groups")
        picker.toggle("1")
        XCTAssertTrue(picker.isPicked(category: "groups"))
        XCTAssertEqual(picker.chats, [1])
        editor.setIncluded(chats: picker.chats, categories: picker.categories)
        XCTAssertEqual(editor.draft.title, "", "a chosen chat keeps the name empty")
        editor.setTitle("Test")
        let done = expectation(description: "saved")
        editor.save { status in
            XCTAssertEqual(status, "ok")
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(sent, [], "demo mode sends nothing")
        XCTAssertEqual(account.store.folders.map(\.title), ["Test"])
        let id = account.store.folders[0].id
        XCTAssertEqual(Set(account.store.list(.folder(id))), [1, -2], "chat 1 by id, the group by type")
        XCTAssertFalse(editor.changed)

        // Delete.
        service.delete(id)
        XCTAssertEqual(account.store.folders.count, 0)
        XCTAssertEqual(sent, [])
    }

    func testPickerRowsAndLimit() {
        let account = makeAccount()
        let picker = FolderPicker(include: false, rules: ChatFolderRules(title: "x"), limit: 1)
        let rows = picker.rows(store: account.store, strings: Strings(language: "en"), avatar: { "a:" + $0 }, categoryTitle: { $0 })
        let rowIds = rows.compactMap { value -> String? in if case let .record(r) = value { return r["id"]?.text }; return nil }
        XCTAssertEqual(rowIds, ["types", "cat.excludeMuted", "cat.excludeRead", "cat.excludeArchived", "chats", "-2", "1"])
        XCTAssertTrue(picker.toggle("1"))
        XCTAssertFalse(picker.toggle("-2"), "the limit stops a second chat")
        picker.query = "c-2"
        let found = picker.rows(store: account.store, strings: Strings(language: "en"), avatar: { $0 }, categoryTitle: { $0 })
        XCTAssertEqual(found.count, 2, "no chat types while searching: the header and the one chat")
    }

    func testUIMenuItems() {
        let (items, ids) = SettingsUILibrary.menuItems([
            .record(["title": .string("Edit"), "id": .list([.string("edit"), .string("7")]), "icon": .string("menu_edit")]),
            .record(["separator": .bool(true)]),
            .record(["title": .string("Delete"), "id": .string("d"), "destructive": .bool(true)]),
        ])
        XCTAssertEqual(items.map(\.kind), [.action, .separator, .action])
        XCTAssertEqual(items[0].icon, "menu_edit")
        XCTAssertTrue(items[2].destructive)
        XCTAssertEqual(ids[0], .list([.string("edit"), .string("7")]))
    }

    /// The folder editor, Archive Settings and the pickers compile against the declared libraries.
    func testDocumentsCompile() throws {
        let libraries = Screens.declarations(SettingsPages.libraries)
        for document in ["settings.folders.folder", "settings.archive", "alkugram.folder.picker", "alkugram.folder.icons", "alkugram.settings.bar"] {
            XCTAssertNoThrow(try Screens.compile(document, libraries: libraries), document)
        }
    }
}
