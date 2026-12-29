@testable import TelegramStart
import XCTest

final class StartIdentityTests: XCTestCase {
    func testTheProgramIsNotLoomDesktopAndKnowsItsEarlierId() {
        XCTAssertEqual(StartIdentity.name, "AlkuGram")
        XCTAssertNotEqual(StartIdentity.id, StartIdentity.earlierID)
        XCTAssertEqual(StartIdentity.earlierID, "org.alkugram.loom", "never the id of another program, whose files AlkuGram would take over or remove")
    }

    func testTheIdIsAValidAppUserModelId() {
        XCTAssertLessThanOrEqual(StartIdentity.id.count, 128)
        XCTAssertFalse(StartIdentity.id.contains(" "))
        XCTAssertTrue(StartIdentity.id.contains("."))
    }
}
