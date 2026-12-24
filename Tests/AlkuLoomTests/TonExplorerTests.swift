@testable import AlkuLoom
import XCTest

@MainActor
final class TonExplorerTests: XCTestCase {
    func testOnlyGramOrgsPagesMove() {
        let address = "UQBHwevfgW8qKYHsRXIX3H0CXNfUjb1FrUZnWbMVdlJJmy6c"
        XCTAssertEqual(TonExplorer.replaced("https://gram.org/address/\(address)", choice: 0), "https://tonviewer.com/\(address)")
        XCTAssertEqual(TonExplorer.replaced("https://www.gram.org/nft/\(address)?a=1", choice: 1), "https://tonscan.org/address/\(address)")
        XCTAssertEqual(TonExplorer.replaced("https://gram.org/tx/ab%2Bc", choice: 0), "https://tonviewer.com/transaction/ab%2Bc")
        XCTAssertEqual(TonExplorer.replaced("https://gram.org/transaction/abc", choice: 1), "https://tonscan.org/tx/abc")
        for url in ["https://gram.org", "https://gram.org/address", "https://gram.org/about/us", "https://example.org/address/x", "https://gram.org.example.com/address/x", "ftp://gram.org/address/x"] {
            XCTAssertEqual(TonExplorer.replaced(url, choice: 0), url)
        }
        XCTAssertEqual(TonExplorer.replaced("https://gram.org/address/x", choice: 2), "https://gram.org/address/x")
        XCTAssertEqual(TonExplorer.page("", choice: 1), "")
        XCTAssertEqual(TonExplorer.page("x", choice: 1), "https://tonscan.org/address/x")
    }

    /// The Mac's rows: Hide Wallet is on, what asks third parties is off, as there; the prices' row says who learns whose account this is.
    func testThePage() throws {
        let settings = MarketServiceTests.settings(), page = try XCTUnwrap(AlkuGramPage.all(settings).first { $0.id == "wallet" })
        XCTAssertEqual(page.rows.map(\.id), ["explorer", "hideWallet", "giftMarket", "numberOwner"])
        for row in page.rows.dropFirst() {
            guard case let .toggle(get, _) = row.kind else { return XCTFail(row.id) }
            XCTAssertEqual(get(), row.id == "hideWallet", row.id)
        }
        for word in ["Portals", "MRKT", "ID"] { XCTAssertTrue(page.rows[2].info.contains(word), word) }
    }
}
