@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import LoomUICore
import TDClient
import XCTest

/// AlkuGram's edit history: versions under the text, the word diff, whose edits are kept.
final class EditHistoryTests: XCTestCase {
    let font = LoomShapedFont.systemFont(ofSize: 13)
    let gray = RGBA(hex: 0x808080), blue = RGBA(hex: 0x2481CC), black = RGBA(hex: 0)

    func settings(_ on: [AlkuGramSwitch] = []) -> LocalSettings {
        let local = LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent("edits-\(UUID().uuidString)/settings.json"))
        for item in on { local.set(item.key, true) }
        return local
    }

    func message(_ text: String, edits: [String]) -> HistoryMessage {
        var message = HistoryMessage(TDObject("message", ["id": 1 << 20, "chat_id": 5, "date": 1, "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text]] as [String: Any]]))
        message.edits = edits
        return message
    }

    func apply(_ message: HistoryMessage, _ settings: LocalSettings, accent: RGBA? = nil, isBot: Bool = false) -> [TextPiece] {
        EditHistory.apply([TextPiece(message.text, font, black)], message: message, isBot: isBot, font: font, historyFont: font, limit: 10, gray: gray, accent: accent ?? blue, settings: settings)
    }

    func testVersionsUnderTheText() {
        let pieces = apply(message("Third", edits: ["First", "Second"]), settings())
        XCTAssertEqual(pieces.map(\.text), ["Third", "\n", "Second", "\n", "First"])
        XCTAssertEqual(pieces.map(\.strike), [false, false, true, false, true])
        let off = settings()
        off.set(AlkuGramSwitch.showEditHistory.key, false)
        XCTAssertEqual(apply(message("Third", edits: ["First"]), off).count, 1)
    }

    /// Only the latest edit, inside the text: removed words crossed out, new ones in the link's colour.
    func testSmartHistoryMarksWords() {
        let edited = message("Meet me at seven near the station", edits: ["Old text", "Meet me at six near the station"])
        let pieces = apply(edited, settings([.smartEditHistory]))
        XCTAssertEqual(pieces.map(\.text).joined(), "Meet me at six seven near the station")
        XCTAssertEqual(pieces.filter(\.strike).map(\.text), ["six"])
        XCTAssertEqual(pieces.filter { $0.color == blue }.map(\.text), ["seven"])
        XCTAssertFalse(pieces.contains(where: \.underline))
        XCTAssertEqual(pieces.map { $0.source ?? $0.text }.joined(), edited.text, "a copy has the message's own text")
        XCTAssertEqual(apply(edited, settings([.smartEditHistory]), accent: RGBA(hex: 0xDDDDDD)).filter(\.underline).map(\.text), ["seven"], "a grey accent is underlined")
    }

    func testSmartHistoryAtTheEnds() {
        let end = apply(message("One two", edits: ["One two three"]), settings([.smartEditHistory]))
        XCTAssertEqual(end.map(\.text).joined(), "One two three")
        XCTAssertEqual(end.last?.strike, true)
        let start = apply(message("two three", edits: ["One two three"]), settings([.smartEditHistory]))
        XCTAssertEqual(start.first?.text, "One")
        // Nothing in common: the whole old text goes under the new one.
        XCTAssertEqual(apply(message("Hello", edits: ["Bye"]), settings([.smartEditHistory])).map(\.text), ["Hello", "\n", "Bye"])
    }

    func testBotsAreLeftOut() {
        let edited = message("2", edits: ["1"])
        XCTAssertEqual(apply(edited, settings(), isBot: true).count, 1)
        XCTAssertEqual(apply(edited, settings([.trackBotMessages]), isBot: true).count, 3)
        let store = HistoryStore()
        store.tracks = { $0.senderId != 7 }
        func put(_ id: Int64, _ sender: Int64) -> TDObject {
            TDObject("message", ["id": id, "chat_id": 5, "date": 1, "sender_id": ["@type": "messageSenderUser", "user_id": sender] as [String: Any],
                                 "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "before"]] as [String: Any]])
        }
        store.insert([put(1 << 20, 7), put(2 << 20, 8)])
        for id in [1 << 20, 2 << 20] {
            store.apply(TDObject("updateMessageContent", ["chat_id": 5, "message_id": id, "new_content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "after"]] as [String: Any]]))
        }
        XCTAssertEqual(store.messages(5).map(\.edits), [[], ["before"]])
        store.apply(TDObject("updateDeleteMessages", ["chat_id": 5, "message_ids": [1 << 20, 2 << 20], "is_permanent": true, "from_cache": false]))
        XCTAssertEqual(store.messages(5).map(\.senderId), [8], "the bot's message is gone, the other is kept")
    }

    func testVersionsWindow() {
        let versions = EditHistory.versions(message("Meet at seven", edits: ["Meet at five", "Meet at six"]), accent: blue, gray: gray)
        XCTAssertEqual(versions.count, 3)
        guard case let .record(first) = versions[0], case let .record(last) = versions[2] else { return XCTFail() }
        XCTAssertEqual(first["spans"]?.asList?.count, 4, "the common words, the removed one, a space, the new one")
        XCTAssertEqual(last["spans"]?.asList?.count, 1, "the oldest is plain")
    }
}
