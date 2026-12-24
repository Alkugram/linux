@testable import AlkuCore
import TDClient
import XCTest

/// Web proxies: how TDLib's requests for relay pages are answered.
final class WebProxyCarriersTests: XCTestCase {
    final class Page: WebProxyPage {
        var sent: [String] = [], isClosed = false
        func send(_ data: String, binary: Bool) { sent.append((binary ? "b" : "t") + data) }
        func close() { isClosed = true }
    }
    let server = FakeTDServer()
    var pages: [Page] = [], message: ((String, Bool) -> Void)?, failed: ((WebProxyCarriers.Failure) -> Void)?
    var has = true
    lazy var client = TDClient(fake: server)
    lazy var carriers = WebProxyCarriers(client: client) { [unowned self] _, message, failed in
        guard has else { return nil }
        self.message = message
        self.failed = failed
        pages.append(Page())
        return pages.last
    }

    func open(_ id: Int, temporary: Bool = false, url: String = "https://relay.example.com/r/?bridge=x#f") {
        carriers.apply(TDObject("updateWebProxyCarrierOpened", ["carrier": ["@type": "webProxyCarrier", "id": id, "proxy_id": 1, "url": url, "origin": "https://relay.example.com",
                                                                                 "path_prefix": "/r/", "bridge_object_name": "TelegramWebProxy", "is_temporary": temporary] as [String: Any]]))
    }
    func answers() -> [String] { server.requests.map { ($0.object("error") ?? $0.object("message"))?.type ?? $0.type } }

    func testMessagesPassBothWaysUntilItCloses() throws {
        carriers.farewell = 0.01
        open(5)
        message?("AAE=", true)
        message?("hello", false)
        XCTAssertEqual(server.requests.map(\.type), ["processWebProxyCarrierMessage", "processWebProxyCarrierMessage"])
        XCTAssertEqual(answers(), ["webProxyCarrierMessageBinary", "webProxyCarrierMessageText"])
        XCTAssertEqual(server.requests.first?.object("message")?.string("data"), "AAE=")
        for data in ["AQ==", "Ag=="] { carriers.apply(TDObject("updateWebProxyCarrierData", ["carrier_id": 5, "data": data])) }
        let page = try XCTUnwrap(pages.first)
        XCTAssertEqual(page.sent, ["bAQ==", "bAg=="])
        carriers.apply(TDObject("updateWebProxyCarrierClosed", ["carrier_id": 5]))
        XCTAssertEqual(page.sent.last, #"t{"t":"close"}"#)
        XCTAssertFalse(page.isClosed)
        message?("late", false)
        XCTAssertEqual(server.requests.count, 2)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(page.isClosed)
        XCTAssertEqual(carriers.count, 0)
    }

    func testOneThatSaidNothingClosesAtOnce() {
        open(5)
        carriers.apply(TDObject("updateWebProxyCarrierClosed", ["carrier_id": 5]))
        XCTAssertEqual(pages.first?.isClosed, true)
        XCTAssertEqual(pages.first?.sent, [])
    }

    func testWhatIsNotOpened() {
        open(1, temporary: true)
        open(2, url: "https://elsewhere.example.com/r/")
        XCTAssertEqual(pages.count, 0)
        has = false
        var told = 0
        carriers.onUnsupported = { told += 1 }
        open(3)
        XCTAssertEqual(told, 1)
        XCTAssertEqual(answers(), ["webProxyCarrierErrorRefused", "webProxyCarrierErrorLoadFailed", "webProxyCarrierErrorUnsupported"])
        XCTAssertFalse(server.requests.contains { $0.json().contains("bridge=") || $0.json().contains("https:") }, "the address opens the proxy")
    }

    func testFailures() {
        open(1)
        failed?(.load(404))
        failed?(.terminated)
        XCTAssertEqual(answers(), ["webProxyCarrierErrorLoadFailed", "webProxyCarrierErrorTerminated"])
        XCTAssertEqual(server.requests.first?.object("error")?.string("message"), "error 404")
    }
}
