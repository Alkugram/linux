import AlkuCore
import TDClient
import XCTest

/// `TDClient.answer`: a conference call's threads wait for TDLib to encrypt a frame.
final class ClientAnswerTests: XCTestCase {
    func testItWaitsOnTheAskingThread() {
        let server = FakeTDServer(), client = TDClient(fake: server), done = expectation(description: "answered")
        server.on("encryptGroupCallData") { _ in TDObject("data", ["data": "AAE="]) }
        DispatchQueue.global().async {
            XCTAssertEqual(client.answer(TDObject("encryptGroupCallData", ["group_call_id": 1]), timeout: 5)?.string("data"), "AAE=")
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
    }
}
