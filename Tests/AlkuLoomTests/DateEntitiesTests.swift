@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomUICore
import TDClient
import XCTest

/// Dates in messages, written in the reader's language and time zone.
@MainActor
final class DateEntitiesTests: XCTestCase {
    private let time = 1_798_102_800 // Thursday, 24 December 2026, 09:00 UTC
    private func dates(_ language: String, _ locale: String) -> DateEntities {
        var dates = DateEntities(Strings(language: language))
        dates.locale = Locale(identifier: locale)
        dates.timeZone = TimeZone(identifier: "UTC")!
        return dates
    }

    func testAbsoluteForms() {
        let english = dates("en", "en_GB"), russian = dates("ru", "ru_RU")
        XCTAssertEqual(english.text(time, .init(time: .short, date: .long, weekday: true)), "Thursday December 24, 2026 at 09:00")
        XCTAssertEqual(english.text(time, .init(date: .short, weekday: true)), "Thu 24/12/26")
        XCTAssertEqual(dates("en", "en_US").text(time, .init(date: .short)), "12/24/26")
        XCTAssertEqual(russian.text(time, .init(date: .short)), "24.12.26")
        XCTAssertEqual(russian.text(time, .init(time: .long)), "09:00:00")
        XCTAssertEqual(russian.text(time, .init(time: .short, date: .long)), "24 декабря 2026 г. в 09:00")
        XCTAssertEqual(english.full(time), "Dec 24, 2026 at 09:00")
    }

    func testRelativeForms() {
        let english = dates("en", "en_GB"), russian = dates("ru", "ru_RU"), style = TextStyle.DateStyle(relative: true)
        XCTAssertEqual(english.text(time, style, now: time - 30), "in 30 seconds")
        XCTAssertEqual(english.text(time, style, now: time + 300), "5 minutes ago")
        XCTAssertEqual(russian.text(time, style, now: time - 2 * 86_400), "через 2 дня")
        XCTAssertEqual(russian.text(time, style, now: time - 5 * 86_400), "через 5 дней")
    }

    func testInAText() {
        let entity = { (from: Int, length: Int, type: [String: Any]) in TDObject("textEntity", ["offset": from, "length": length, "type": type]) }
        var style = MessageText(palette: Palette.builtIn("day")!, incoming: true, font: .systemFont(ofSize: 13), copyLabel: "")
        style.date = { $0.object("formatting_type") == nil ? nil : "tomorrow" }
        let date: [String: Any] = ["@type": "textEntityTypeDateTime", "unix_time": time, "formatting_type": ["@type": "dateTimeFormattingTypeRelative"] as [String: Any]]
        let pieces = style.pieces("See you 24 Dec, ok", entities: [entity(8, 6, date), entity(8, 2, ["@type": "textEntityTypeBold"])])
        XCTAssertEqual(pieces.map(\.text), ["See you ", "tomorrow", ", ok"])
        XCTAssertEqual(pieces[1].source, "24 Dec")
        XCTAssertEqual(pieces[1].link, "date:\(time)")
        let plain = style.pieces("See you 24 Dec", entities: [entity(8, 6, ["@type": "textEntityTypeDateTime", "unix_time": time])])
        XCTAssertEqual(plain.map(\.text), ["See you ", "24 Dec"], "a date without a form stays as it is written")
        XCTAssertNil(plain[1].source)
    }

    func testCalendarFile() {
        let file = CalendarFile.event(at: time, title: "24 Dec, 09:00")
        XCTAssertTrue(file.contains("DTSTART:20261224T090000Z\r\n"))
        XCTAssertTrue(file.contains("SUMMARY:24 Dec\\, 09:00\r\n"))
    }
}
