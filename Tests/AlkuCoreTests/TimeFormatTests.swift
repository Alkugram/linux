import Foundation
import XCTest
@testable import AlkuCore

final class TimeFormatTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!
    // 2026-12-21 10:29:42 UTC
    let morning = Date(timeIntervalSince1970: 1_798_280_982)

    func testLocaleFromEnvironment() {
        XCTAssertEqual(TimeFormat.systemLocale(environment: ["LANG": "ru_RU.UTF-8"]).identifier, "ru_RU")
        XCTAssertEqual(TimeFormat.systemLocale(environment: ["LANG": "ru_RU.UTF-8", "LC_TIME": "en_US.UTF-8"]).identifier, "en_US")
        XCTAssertEqual(TimeFormat.systemLocale(environment: ["LC_ALL": "de_DE@euro", "LC_TIME": "en_US.UTF-8"]).identifier, "de_DE")
        XCTAssertEqual(TimeFormat.systemLocale(environment: ["LANG": "C.UTF-8"]).identifier, "en_US_POSIX")
        XCTAssertEqual(TimeFormat.systemLocale(environment: [:]).identifier, "en_US_POSIX")
    }

    func testTwelveHoursAsTheMac() {
        let us = Locale(identifier: "en_US")
        XCTAssertTrue(TimeFormat.uses12Hours(us))
        XCTAssertEqual(TimeFormat.time(morning, seconds: true, locale: us, timeZone: utc), "10:29:42 AM")
        XCTAssertEqual(TimeFormat.time(morning, seconds: false, locale: us, timeZone: utc), "10:29 AM")
        let evening = morning.addingTimeInterval(12 * 3600)
        XCTAssertEqual(TimeFormat.time(evening, seconds: true, locale: us, timeZone: utc), "10:29:42 PM")
    }

    /// The desktop's clock setting wins over the locale.
    func testDesktopClock() {
        defer { TimeFormat.take(clockFormat: nil) }
        let evening = morning.addingTimeInterval(12 * 3600)
        func time(_ name: String) -> String { TimeFormat.time(evening, seconds: false, locale: TimeFormat.hoursOf(Locale(identifier: name)), timeZone: utc) }
        TimeFormat.take(clockFormat: "24h")
        XCTAssertEqual(time("en_US"), "22:29")
        XCTAssertEqual(time("ru_RU"), "22:29")
        TimeFormat.take(clockFormat: "12h")
        XCTAssertEqual(time("en_US"), "10:29 PM")
        XCTAssertEqual(time("ru_RU"), "10:29 PM")
        XCTAssertEqual(time("en_US_POSIX"), "10:29 PM")
        TimeFormat.take(clockFormat: "")
        XCTAssertNil(TimeFormat.twentyFourHours)
        XCTAssertEqual(time("en_US"), "10:29 PM")
        XCTAssertEqual(time("ru_RU"), "22:29")
    }

    func testTwentyFourHours() {
        let ru = Locale(identifier: "ru_RU")
        XCTAssertFalse(TimeFormat.uses12Hours(ru))
        let evening = morning.addingTimeInterval(12 * 3600)
        XCTAssertEqual(TimeFormat.time(evening, seconds: true, locale: ru, timeZone: utc), "22:29:42")
        XCTAssertEqual(TimeFormat.time(evening, seconds: false, locale: ru, timeZone: utc), "22:29")
    }

    func testSettingsFile() {
        XCTAssertEqual(DisplaySettings.parse(nil), DisplaySettings(showSeconds: true, showViewsGain: true))
        XCTAssertEqual(DisplaySettings.parse(Data(#"{"showSeconds": false}"#.utf8)), DisplaySettings(showSeconds: false, showViewsGain: true))
        XCTAssertEqual(DisplaySettings.parse(Data(#"{"showViewsGain": false, "other": 1}"#.utf8)).showViewsGain, false)
        XCTAssertEqual(DisplaySettings.parse(Data("not json".utf8)), DisplaySettings())
    }
}
