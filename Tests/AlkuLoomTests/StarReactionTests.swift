@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// Reactions with Stars: the Mac's page over the payment desk.
final class StarReactionTests: PaymentTestCase {
    var reactions: StarReactions!
    let channel: Int64 = 2004
    lazy var message: HistoryMessage = { account.history.messages(channel).last! }()

    override func setUp() async throws {
        try await super.setUp()
        account.history.insert([TDObject(["@type": "message", "id": 900 << 20, "chat_id": channel, "date": 9, "is_channel_post": true, "sender_id": ["@type": "messageSenderChat", "chat_id": channel] as [String: Any],
                                          "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "post"] as [String: Any]] as [String: Any]])])
        reactions = StarReactions(desk: desk)
        account.store.apply(TDObject("updateOption", ["name": "paid_reaction_star_count_max", "value": ["@type": "optionValueInteger", "value": "2500"] as [String: Any]]))
        server.on("getMessage") { [unowned self] _ in
            TDObject("message", ["interaction_info": ["reactions": ["paid_reactors": [
                ["@type": "paidReactor", "sender_id": ["@type": "messageSenderUser", "user_id": 2001] as [String: Any], "star_count": 40, "is_me": false, "is_anonymous": false] as [String: Any],
                ["@type": "paidReactor", "sender_id": ["@type": "messageSenderUser", "user_id": account.store.myId ?? 0] as [String: Any], "star_count": 5, "is_me": true, "is_anonymous": true] as [String: Any],
            ]] as [String: Any]] as [String: Any]])
        }
        server.on("getChatAvailablePaidMessageReactionSenders", TDObject("messageSenders", ["total_count": 1, "senders": [["@type": "messageSenderChat", "chat_id": channel] as [String: Any]]]))
        for name in ["addPendingPaidMessageReaction", "commitPendingPaidMessageReactions", "removePendingPaidMessageReactions", "setPaidMessageReactionType"] { server.on(name, TDObject("ok")) }
    }

    private func page() async throws -> StarReactions.Page {
        let page = StarReactions.Page(message)
        page.openedAt = time
        return page
    }

    /// Chosen among the reactions, the star opens its page and is not sent as an emoji.
    func testTheStarIsNeverAnOrdinaryReaction() async throws {
        let strings = stars.strings, palette = try XCTUnwrap(Palette.builtIn("day")), avatars = Avatars(account: account, palette: palette, scale: 1)
        let history = ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: strings)
        let actions = ChatActions(account: account, strings: strings, pane: ChatPaneLibrary(account: account, avatars: avatars, strings: strings), history: history, menu: MenuOverlay())
        var opened: [Int64] = []
        actions.onPaidReaction = { opened.append($0.id) }
        server.on("addMessageReaction", TDObject("ok"))
        actions.react(MessageReactions.paid, big: false, chosen: false, message: message)
        await pause()
        XCTAssertEqual(opened, [message.id])
        XCTAssertEqual(server.requests("addMessageReaction").count, 0)
        actions.react("👍", big: false, chosen: false, message: message)
        await wait("ordinary") { server.requests("addMessageReaction").count == 1 }
        XCTAssertEqual(opened.count, 1)
    }

    func testTheSliderIsTheMacs() {
        XCTAssertEqual(StarSlider.position(50, of: 2500), 714)
        XCTAssertEqual(StarSlider.amount(at: 0, of: 2500), 1)
        XCTAssertEqual(StarSlider.amount(at: 2500, of: 2500), 2500)
        XCTAssertEqual(StarSlider.amount(at: 5, of: 1), 1)
    }

    func testThePageSendsOnceAndOnlyWithItsButton() async throws {
        let modal = try XCTUnwrap(reactions.open(message))
        await wait("ready") { state(modal, "details", "ready") == .bool(true) }
        XCTAssertEqual(state(modal, "details", "targetTitle")?.asString, stars.name(channel))
        XCTAssertEqual(modal.view.runtime.value(of: "balance"), .int(1000))
        time += 1
        _ = stars.modals.key(36)
        await pause()
        XCTAssertEqual(server.requests("addPendingPaidMessageReaction").count, 0, "Return never pays")
        _ = modal.view.runtime.handle("primary")
        _ = modal.view.runtime.handle("primary")
        await wait("sent") { server.requests("commitPendingPaidMessageReactions").count == 1 }
        await pause()
        let add = try XCTUnwrap(server.requests("addPendingPaidMessageReaction").first)
        XCTAssertEqual(server.requests("addPendingPaidMessageReaction").count, 1)
        XCTAssertEqual(server.requests("commitPendingPaidMessageReactions").count, 1)
        XCTAssertEqual([add.int("chat_id"), add.int("message_id"), add.int("star_count")], [channel, message.id, 50])
        XCTAssertEqual(add.object("type")?.type, "paidReactionTypeAnonymous", "as it was given before")
    }

    func testWhoGives() throws {
        XCTAssertEqual(reactions.kind(.null)["@type"] as? String, "paidReactionTypeAnonymous")
        XCTAssertEqual(reactions.kind(.string("\(account.store.myId ?? 0)"))["@type"] as? String, "paidReactionTypeRegular")
        XCTAssertEqual(reactions.kind(.string("\(channel)"))["chat_id"] as? Int64, channel)
    }

    func testRefusedTakesThePendingStarsBack() async throws {
        server.on("commitPendingPaidMessageReactions", TDObject("error", ["code": 400, "message": "BALANCE_TOO_LOW"]))
        let page = try await page()
        time += 1
        reactions.send(50, reactions.kind(.null), page)
        await wait("taken back") { server.requests("removePendingPaidMessageReactions").count == 1 }
        XCTAssertEqual(server.requests("commitPendingPaidMessageReactions").count, 1)
        XCTAssertFalse(desk.unsettled.contains("reaction:\(channel):\(message.id)"))
    }

    func testNoAnswerIsSaidAndNotRepeated() async throws {
        desk.patience = 0.1
        server.hold("commitPendingPaidMessageReactions")
        let page = try await page()
        time += 1
        reactions.send(50, reactions.kind(.null), page)
        await wait("said") { alert != nil }
        XCTAssertEqual(server.requests("commitPendingPaidMessageReactions").count, 1)
        // Another try asks first, and then takes a click on a card.
        stars.modals.closeAll()
        reactions.send(50, reactions.kind(.null), page)
        await pause()
        XCTAssertEqual(server.requests("addPendingPaidMessageReaction").count, 1)
        XCTAssertNotNil(alert)
    }

    func testTooFewStarsAndNoConnection() async throws {
        let page = try await page()
        time += 1
        reactions.send(1500, reactions.kind(.null), page)
        XCTAssertEqual(topUps, [500])
        desk.isOnline = { false }
        reactions.send(5, reactions.kind(.null), page)
        await pause()
        XCTAssertEqual(server.requests("addPendingPaidMessageReaction").count, 0)
        XCTAssertEqual(desk.inFlight, [])
    }

    func testTheStripOffersTheStar() {
        let available = TDObject("availableReactions", ["top_reactions": [["type": ["@type": "reactionTypePaid"] as [String: Any]] as [String: Any], ["type": ["@type": "reactionTypeEmoji", "emoji": "👍"] as [String: Any]] as [String: Any]]])
        XCTAssertEqual(MessageReactions(available, accessToAll: false).all, [MessageReactions.paid, "👍"])
    }
}
