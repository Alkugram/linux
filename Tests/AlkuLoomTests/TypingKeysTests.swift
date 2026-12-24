import AlkuLoom
import LoomPlatform
import LoomUICore
import XCTest

@MainActor
final class TypingKeysTests: XCTestCase {
    private func key(_ text: String, _ flags: LoomInputEvent.ModifierFlags = []) -> Bool {
        TypingKeys.startsTyping(LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: 0, window: nil, modifierFlags: flags, keyCode: 0, characters: text, charactersIgnoringModifiers: text))
    }

    func testOnlyTextAndPasteStartTyping() {
        for text in ["h", "П", "1", "?", " ", "é"] { XCTAssertTrue(key(text), text) }
        XCTAssertTrue(key("H", .shift))
        XCTAssertTrue(key("v", .control))
        for text in ["", "\r", "\t", "\u{1B}", "\u{7F}", "\u{F700}", "\u{F703}"] { XCTAssertFalse(key(text), text.debugDescription) }
        for flags: LoomInputEvent.ModifierFlags in [.control, .command, .option] { XCTAssertFalse(key("k", flags)) }
        XCTAssertFalse(key("v", .option))
    }
}
