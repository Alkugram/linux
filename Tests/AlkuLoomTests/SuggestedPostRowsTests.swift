@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// A suggested post's terms over its message and the buttons under it.
@MainActor
final class SuggestedPostRowsTests: XCTestCase {
    private func setUp(admin: Bool) -> (Account, ChatHistoryLibrary, SuggestedPosts) {
        let client = TDClient(fake: FakeTDServer())
        client.deliver = { $0() }
        let account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("suggested-\(UUID().uuidString)"), testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        account.store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 5, "is_direct_messages_group": true, "is_administered_direct_messages_group": admin, "status": ["@type": "chatMemberStatusMember"]]]))
        account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": -5, "title": "News", "type": ["@type": "chatTypeSupergroup", "supergroup_id": 5]]]))
        let strings = Strings(language: "en"), palette = Palette.builtIn("day")!, avatars = Avatars(account: account, palette: palette, scale: 1)
        let history = ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: strings)
        return (account, history, SuggestedPosts(account: account, pane: ChatPaneLibrary(account: account, avatars: avatars, strings: strings), strings: strings))
    }
    private func message(_ info: [String: Any], outgoing: Bool = false) -> HistoryMessage {
        HistoryMessage(TDObject("message", ["id": Int64(9) << 20, "chat_id": -5, "date": 100, "is_outgoing": outgoing, "sender_id": ["@type": "messageSenderUser", "user_id": 7],
                                            "suggested_post_info": info.merging(["@type": "suggestedPostInfo"]) { $1 }, "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "post"]]]))
    }

    func testButtonsFollowTheState() {
        let (_, history, _) = setUp(admin: true)
        let pending: [String: Any] = ["@type": "suggestedPostStatePending"]
        XCTAssertEqual(history.suggestionMarkup(message(["state": pending, "can_be_approved": true, "can_be_declined": true]))?.actions, [[.decline, .approve], [.offer]])
        let own = history.suggestionMarkup(message(["state": pending], outgoing: true))
        XCTAssertEqual(own?.actions, [[.offer]])
        XCTAssertEqual(own?.markup.rows.first?.first?.text, "Edit")
        XCTAssertNil(history.suggestionMarkup(message(["state": ["@type": "suggestedPostStateApproved"]])))
        XCTAssertNil(SuggestedPostAction.parse("suggest:1:pay"))
        XCTAssertEqual(SuggestedPostAction.parse("suggest:12:approve")?.message, 12)
    }

    func testTheTermsStayAfterTheDecision() {
        let (_, history, _) = setUp(admin: true)
        var rows: [Value] = []
        history.appendSuggestionTerms(message(["state": ["@type": "suggestedPostStateDeclined"], "price": ["@type": "suggestedPostPriceStar", "star_count": 250]]), to: &rows)
        XCTAssertEqual(rows.count, 1)
    }

    func testOnlyTheWriterPays() {
        let paid = SuggestedPostTerms(stars: 250)
        XCTAssertFalse(setUp(admin: true).2.pays(paid, chat: -5))
        XCTAssertTrue(setUp(admin: false).2.pays(paid, chat: -5))
        XCTAssertFalse(setUp(admin: false).2.pays(SuggestedPostTerms(), chat: -5))
    }
}
