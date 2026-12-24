@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import LoomCore
import TDClient
import XCTest

/// The reaction strip's and the full picker's reactions (branch mac5-polish).
final class ReactionPickerTests: XCTestCase {
    func emoji(_ e: String, premium: Bool = false) -> [String: Any] {
        ["@type": "availableReaction", "type": ["@type": "reactionTypeEmoji", "emoji": e], "needs_premium": premium]
    }

    func picker() -> ReactionPicker {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("reactions-\(UUID().uuidString)")
        let account = Account(config: AccountConfig(directory: directory, testDC: true, credentials: .tdlibSampleForTestDC))
        let panel = Entertainment(account: account, strings: Strings(language: "en"), palette: Palette.builtIn("day")!, directory: directory)
        panel.loadsFromServer = false
        return ReactionPicker(account: account, panel: panel)
    }

    func testAvailableReactionsAreReadOnceInOrder() {
        let available = TDObject(["@type": "availableReactions", "allow_custom_emoji": true,
                                  "top_reactions": [emoji("👍"), emoji("🔥")],
                                  "recent_reactions": [emoji("🔥"), ["@type": "availableReaction", "needs_premium": true,
                                                                     "type": ["@type": "reactionTypeCustomEmoji", "custom_emoji_id": "5368324170671202286"]]],
                                  "popular_reactions": [emoji("🎉"), ["@type": "availableReaction", "type": ["@type": "reactionTypePaid"]]]])
        let reactions = MessageReactions(available, chosen: ["🔥"], accessToAll: true)
        XCTAssertEqual(reactions.all, ["👍", "🔥", "custom:5368324170671202286", "🎉", MessageReactions.paid])
        XCTAssertEqual(reactions.premium, ["custom:5368324170671202286"])
        XCTAssertTrue(reactions.allowsCustom)
        XCTAssertTrue(reactions.showsMore)
        XCTAssertFalse(MessageReactions(available, accessToAll: false).showsMore, "a channel's strip has no expand button")
        XCTAssertEqual(MessageReactions.type("custom:5368324170671202286")["custom_emoji_id"] as? String, "5368324170671202286")
        XCTAssertEqual(MessageReactions.type("🎉")["emoji"] as? String, "🎉")
        XCTAssertEqual(MessageReactions.display("❤"), "❤️")
    }

    func testBucketsAreTwoRowsThenTheRest() {
        let (popular, rest) = ReactionPicker.buckets(.demo)
        XCTAssertEqual(popular.count, 16)
        XCTAssertEqual(rest.count, MessageReactions.demo.all.count - 16)
        XCTAssertEqual(Set(popular + rest).count, MessageReactions.demo.all.count)
    }

    func testPickerOpensOverTheStripSearchesAndPicks() {
        let picker = picker()
        var sent: [(String, Bool)] = []
        // The first row lies where the strip's was: 89 points under the picker's top.
        picker.open(.demo, over: CGRect(x: 300, y: 400, width: 320, height: 40), visible: ["👍", "🔥"], in: CGSize(width: 1280, height: 860)) { sent.append(($0, $1)) }
        XCTAssertEqual(picker.frame, CGRect(x: 300, y: 311, width: 320, height: 300))
        XCTAssertEqual(ReactionPicker.place(over: CGRect(x: 1100, y: 20, width: 320, height: 40), in: CGSize(width: 1280, height: 860)).origin, CGPoint(x: 954, y: 6))
        guard case let .record(carried) = picker.carried else { return XCTFail() }
        XCTAssertEqual(Set(carried.keys), ["a.reactions_popular.👍", "a.reactions_popular.🔥"])
        picker.search("fire", category: "")
        XCTAssertEqual(picker.found, ["🔥", "❤‍🔥"])
        picker.search("❤️", category: "")
        XCTAssertEqual(picker.found, ["❤"])
        picker.search("", category: "")
        XCTAssertNil(picker.found)
        picker.close()
        XCTAssertFalse(picker.isOpen)
        XCTAssertTrue(sent.isEmpty)
    }

    func testStripWithoutTheExpandButton() {
        XCTAssertEqual(NativeMenus.stripLayout(30, more: false).bar, 280)
        XCTAssertEqual(NativeMenus.stripLayout(4, more: false).bar, 160)
        XCTAssertEqual(NativeMenus.stripLayout(30).bar, 320)
    }
}
