@testable import AlkuCore
import XCTest

final class NumbersTests: XCTestCase {
    func testTheRegionComesFromTheEnvironment() {
        XCTAssertEqual(Numbers.systemLocale(environment: ["LANG": "ru_RU.UTF-8"]).identifier, "ru_RU")
        XCTAssertEqual(Numbers.systemLocale(environment: ["LANG": "ru_RU.UTF-8", "LC_NUMERIC": "en_US.UTF-8"]).identifier, "en_US")
        XCTAssertEqual(Numbers.systemLocale(environment: ["LC_ALL": "de_DE@euro", "LC_NUMERIC": "en_US.UTF-8"]).identifier, "de_DE")
        XCTAssertEqual(Numbers.systemLocale(environment: ["LANG": "C.UTF-8"]).identifier, "en_US")
        XCTAssertEqual(Numbers.systemLocale(environment: [:]).identifier, "en_US")
    }

    func testGrouping() {
        XCTAssertEqual(Numbers.separated(1284, Locale(identifier: "en_US")), "1,284")
        XCTAssertEqual(Numbers.separated(1284, Locale(identifier: "ru_RU")), "1\u{A0}284")
        XCTAssertEqual(Numbers.separated(1284, Locale(identifier: "de_DE")), "1.284")
        XCTAssertEqual([999, 1000, 12345, 1234567, -1284].map(Numbers.spaced), ["999", "1 000", "12 345", "1 234 567", "-1 284"])
    }

    /// The Mac's prettyNumber cuts the rest off.
    func testShort() {
        let us = Locale(identifier: "en_US")
        XCTAssertEqual([0, 999, 1000, 1049, 1284, 9999, 12_345, 999_999, 1_000_000, 1_250_000, 2_000_000_000].map { Numbers.short($0, us) },
                       ["0", "999", "1K", "1K", "1.2K", "9.9K", "12.3K", "999.9K", "1M", "1.2M", "2B"])
        XCTAssertEqual(Numbers.short(1284, Locale(identifier: "ru_RU")), "1,2K")
    }
}
