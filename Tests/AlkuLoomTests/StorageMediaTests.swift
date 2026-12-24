@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
import TDClient
import XCTest

final class StorageMediaTests: XCTestCase {
    func testOnlyFilesOnTheDiskAndDeletingThem() throws {
        let server = FakeTDServer(), client = TDClient(fake: server)
        client.deliver = { $0() }
        let account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("storage-\(UUID().uuidString)"), testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        let media = StorageMedia(account: account, strings: Strings(language: "en"))
        func document(_ id: Int, _ size: Int, local: Bool) -> [String: Any] {
            ["@type": "message", "id": id, "chat_id": 5, "date": id, "content": ["@type": "messageDocument", "document": ["@type": "document", "file_name": "f\(id)", "document":
                ["@type": "file", "id": id + 100, "size": size, "local": ["@type": "localFile", "path": local ? "/tmp/f" : "", "is_downloading_completed": local, "downloaded_size": local ? size : 0]]]]]
        }
        server.on("searchMessages") { request in
            guard request.object("filter")?.type == "searchMessagesFilterDocument" else { return TDObject("foundMessages", ["messages": [Any](), "next_offset": ""]) }
            return request.string("offset") == "" ? TDObject("foundMessages", ["messages": [document(1, 10, local: true), document(2, 99, local: false)], "next_offset": "n"])
                : TDObject("foundMessages", ["messages": [document(3, 30, local: true)], "next_offset": ""])
        }
        server.on("deleteFile", TDObject("ok"))
        media.load(nil)
        XCTAssertEqual(media.shownTabs, ["files"])
        XCTAssertEqual(media.items["files"]?.map(\.key), ["5:3", "5:1"], "the largest first, from both pages")
        media.picked = ["5:3"]
        XCTAssertEqual(media.pickedBytes, 30)
        var cleared = 0
        media.onCleared = { cleared += 1 }
        media.clear(media.picked)
        XCTAssertEqual(server.requests("deleteFile").map { $0.int("file_id") }, [103])
        XCTAssertEqual(cleared, 1)
        XCTAssertEqual(media.items["files"]?.map(\.key), ["5:1"])
        // Of one chat: another request.
        server.on("searchChatMessages") { _ in TDObject("foundChatMessages", ["messages": [Any](), "next_from_message_id": 0]) }
        media.load(5)
        XCTAssertEqual(media.shownTabs, [])
        let schema = try XCTUnwrap(TDSchema.shared)
        for request in server.requests { XCTAssertEqual(schema.problems(request), [], request.type) }
    }
}
