import AlkuCore
import TDClient
import XCTest

final class FolderTests: XCTestCase {
    func testFoldersAndTheirListsAreKeptApart() {
        let store = Store()
        store.apply(TDObject("updateChatFolders", ["chat_folders": [
            ["@type": "chatFolderInfo", "id": 7, "name": ["@type": "chatFolderName", "text": ["@type": "formattedText", "text": "Work"]], "icon": ["@type": "chatFolderIcon", "name": "Work"]],
        ], "main_chat_list_position": 0]))
        XCTAssertEqual(store.folders, [ChatFolder(id: 7, title: "Work", icon: "Work")])
        for (id, folder) in [(Int64(1), false), (2, true)] {
            var positions: [[String: Any]] = [["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": String(100 + id), "is_pinned": false]]
            if folder { positions.append(["@type": "chatPosition", "list": ["@type": "chatListFolder", "chat_folder_id": 7], "order": "5", "is_pinned": true]) }
            store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": id, "title": "c\(id)", "type": ["@type": "chatTypePrivate", "user_id": id], "positions": positions]]))
        }
        XCTAssertEqual(store.list(.main), [2, 1])
        XCTAssertEqual(store.list(.folder(7)), [2])
        XCTAssertTrue(store.isPinned(2, in: .folder(7)))
        XCTAssertFalse(store.isPinned(2))
        store.apply(TDObject("updateChatPosition", ["chat_id": 2, "position": ["@type": "chatPosition", "list": ["@type": "chatListFolder", "chat_folder_id": 7], "order": "0", "is_pinned": false]]))
        XCTAssertEqual(store.list(.folder(7)), [])
    }
}
