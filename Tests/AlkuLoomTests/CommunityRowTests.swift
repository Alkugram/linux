@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// A community shown as one chat, and the communities a chat may be added to.
@MainActor
final class CommunityRowTests: XCTestCase {
    private var account: Account!, server: FakeTDServer!, store: CommunityStore!, list: ChatListLibrary!

    override func setUp() async throws {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("community-\(UUID().uuidString)"), testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        for (id, order, pinned, date, unread) in [(-1, 90, true, 50, 0), (-2, 80, true, 10, 2), (-3, 70, false, 60, 3), (-4, 60, false, 40, 0)] as [(Int64, Int, Bool, Int, Int)] {
            account.store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": -id, "status": ["@type": "chatMemberStatusCreator"]]]))
            account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": id, "title": "c\(-id)", "unread_count": unread, "type": ["@type": "chatTypeSupergroup", "supergroup_id": -id],
                "last_message": ["@type": "message", "id": 1 << 20, "chat_id": id, "date": date, "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "t"]]] as [String: Any],
                "positions": [["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": "\(order)", "is_pinned": pinned] as [String: Any]]] as [String: Any]]))
        }
        store = CommunityStore(account: account)
        server.on("getCommunityFullInfo", TDObject("communityFullInfo", ["chats": [-2, -3, -9].map { ["@type": "communityChat", "chat_id": $0] as [String: Any] }]))
        let palette = Palette.builtIn("day")!
        list = ChatListLibrary(account: account, avatars: Avatars(account: account, palette: palette, scale: 1), strings: Strings(language: "en"))
        list.loadsFromServer = false
        list.communities = store
    }
    private func tell(collapsed: Bool, status: String = "communityMemberStatusMember") {
        store.apply(TDObject("updateCommunity", ["community": ["@type": "community", "id": 7, "have_access": true, "name": "Club", "status": ["@type": status], "are_chats_collapsed": collapsed]]))
    }
    private func ids() -> [[String]] {
        guard case let .record(rows) = list.rows() else { return [] }
        return ["pinned", "rest"].map { (rows[$0]?.asList ?? []).compactMap { if case let .record(row) = $0 { return row["id"]?.asString } else { return nil } } }
    }

    func testItsChatsStandInOneRow() async throws {
        tell(collapsed: false)
        XCTAssertEqual(ids(), [["c-1", "c-2"], ["c-3", "c-4"]])
        tell(collapsed: true)
        for _ in 0..<50 where store.full[7] == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(ids(), [["c-1"], ["g7", "c-4"]])
        guard case let .record(rows) = list.rows(), case let .record(row)? = rows["rest"]?.asList?.first else { return XCTFail() }
        XCTAssertEqual(row["badge"]?.asString, "5")
        XCTAssertEqual(row["title"]?.asString, "Club")
        XCTAssertEqual(row["stack"], .bool(true))
        // Its chats, opened.
        list.community = 7
        XCTAssertEqual(ids(), [[], ["c-2", "c-3"]])
        list.community = nil
        tell(collapsed: true, status: "communityMemberStatusLeft")
        XCTAssertEqual(ids(), [["c-1", "c-2"], ["c-3", "c-4"]])
    }

    func testDraggingAPinnedChatCountsTheHiddenOnes() async throws {
        tell(collapsed: true)
        for _ in 0..<50 where store.full[7] == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        account.store.apply(TDObject("updateChatPosition", ["chat_id": -4, "position": ["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": "75", "is_pinned": true]]))
        XCTAssertEqual(ids()[0], ["c-1", "c-4"])
        var moved: (Int, Int)?
        list.onReorder = { moved = ($0, $1) }
        list.reorder(1, 0)
        XCTAssertEqual(moved?.0, 2)
        XCTAssertEqual(moved?.1, 0)
    }
}
