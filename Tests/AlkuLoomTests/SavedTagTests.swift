import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import LoomCore
import TDClient
import XCTest

final class SavedTagTests: XCTestCase {
    /// The ends of a tag keep their form, only the middle grows, and it grows evenly.
    func testStretchKeepsTheEnds() {
        let map = IconStore.stretched(30, to: 50, from: 5, 15)
        XCTAssertEqual(map.count, 50)
        XCTAssertEqual(map.prefix(5).map(\.at), [0, 1, 2, 3, 4])
        XCTAssertEqual(map.suffix(15).map(\.at), Array(15..<30))
        for (a, b) in zip(map, map.dropFirst()) { XCTAssertLessThanOrEqual(Double(a.at) + a.part, Double(b.at) + b.part) }
        XCTAssertEqual(IconStore.stretched(30, to: 30, from: 5, 15).map(\.at), Array(0..<30))
    }

    func testShapeHasTheAskedSizeAndColour() throws {
        let icons = IconStore(palette: try XCTUnwrap(Palette.builtIn("day")), scale: 2)
        for icon in ["reactionTag", "savedTag", "searchTag"] {
            let image = try XCTUnwrap(icons.tagShape("tagShape:\(icon):60x26:accent"), icon)
            XCTAssertEqual(image.width, 120)
            XCTAssertEqual(image.height, 52)
        }
        XCTAssertNil(icons.tagShape("tagShape:savedTag:60:accent"))
    }

    private func tag(_ emoji: String, _ label: String, _ count: Int) -> TDObject {
        TDObject("savedMessagesTag", ["tag": ["@type": "reactionTypeEmoji", "emoji": emoji] as [String: Any], "label": label, "count": count])
    }

    func testStrip() throws {
        func state(_ tags: [TDObject], premium: Bool) -> [String: Value] { SavedTagStrip.state(tags, selected: "👍", premium: premium, palette: Palette.builtIn("day")!) { $0 } }
        let two = [tag("👍", "", 3), tag("⭐", "Read", 12)]
        guard case let .list(chips)? = state(two, premium: true)["tags"] else { return XCTFail("no tags") }
        XCTAssertEqual(chips.count, 2)
        XCTAssertEqual(state(two, premium: true)["add"], .null)
        guard case let .record(first) = chips[0], case let .record(second) = chips[1] else { return XCTFail("no records") }
        XCTAssertEqual(first["on"], .bool(true))
        XCTAssertEqual(first["countX"]?.asDouble, 26)
        XCTAssertEqual(first["w"]?.asDouble, 40 + SavedTagStrip.width("3"))
        XCTAssertEqual(second["countX"]?.asDouble, 31 + SavedTagStrip.width("Read"))
        guard case let .list(locked)? = state(two, premium: false)["tags"], case let .record(unlock) = locked[0], case let .record(dim) = locked[1] else { return XCTFail("no lock") }
        XCTAssertEqual(unlock["id"], .string("unlock"))
        XCTAssertEqual(dim["enabled"], .bool(false))
        XCTAssertNotEqual(state([], premium: true)["add"], .null)
    }
}
