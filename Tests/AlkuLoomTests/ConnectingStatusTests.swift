@testable import AlkuLoom
import Foundation
import TDClient
import XCTest

final class ConnectingStatusTests: XCTestCase {
    func testStates() {
        let status = ConnectingStatus(strings: Strings(language: "en"))
        var changes = 0
        status.onChange = { changes += 1 }
        XCTAssertNil(status.text)
        XCTAssertTrue(status.value().isNull)
        func state(_ name: String) { status.handle(TDObject("updateConnectionState", ["state": ["@type": "connectionState" + name]])) }
        for name in ["WaitingForNetwork", "ConnectingToProxy", "Connecting", "Updating"] {
            state(name)
            XCTAssertFalse(status.text?.isEmpty ?? true, name)
            XCTAssertNotEqual(status.text, ConnectingStatus.key("connectionState" + name), "\(name) has words")
        }
        state("Updating")
        XCTAssertEqual(changes, 4, "the same state again changes nothing")
        state("Ready")
        XCTAssertNil(status.text)
    }
}
