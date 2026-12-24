@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import LoomCore
import XCTest

final class AppearanceTests: SecurityTestCase {
    override func tearDown() {
        ChatFont.size = 13
        Palette.greysContent = false
        super.tearDown()
    }

    func testAccentRepaintsThePalette() throws {
        let day = try XCTUnwrap(Palette.builtIn("day"))
        let red = day.withAccent(PaletteAccent(RGBA(hex: 0xf83b4c)))
        XCTAssertEqual(red.accent.rgbHex, "#f83b4c")
        XCTAssertEqual(red.outgoingBubble.map(\.rgbHex), ["#f83b4c"])
        XCTAssertEqual(red["textBubble_outgoing"].rgbHex, "#ffffff")
        XCTAssertEqual(red["background"].hex, day["background"].hex, "a day theme keeps its page")
        let pale = day.withAccent(PaletteAccent(RGBA(hex: 0x2481cc), [RGBA(hex: 0xdcf8c6), RGBA(hex: 0xffffff)]))
        XCTAssertEqual(pale["textBubble_outgoing"].rgbHex, "#000000", "dark text on a light bubble")
        XCTAssertEqual(pale.outgoingBubble.count, 2)
        let night = try XCTUnwrap(Palette.builtIn("nightAccent"))
        XCTAssertNotEqual(night.withAccent(PaletteAccent(RGBA(hex: 0xf83b4c)))["background"].hex, night["background"].hex, "the night theme takes the accent's tone")
        XCTAssertFalse(day.withoutBubbles.bubbled)
        XCTAssertTrue(red.exported.contains("accent = #f83b4c"))
    }

    /// DefaultTheme.paired: the monochrome themes come and go together.
    func testMonochromeThemesArePaired() {
        let appearance = settings.appearance
        appearance.keep("monochrome")
        XCTAssertEqual([appearance.light, appearance.dark, appearance.nightTheme], ["monochrome", "monochromeDark", "monochromeDark"])
        appearance.keep("nightAccent")
        XCTAssertEqual([appearance.light, appearance.dark, appearance.nightTheme], ["dayClassic", "nightAccent", "nightAccent"])
        appearance.keep("day")
        XCTAssertEqual([appearance.light, appearance.dark], ["day", "nightAccent"])
    }

    func testThePageChangesWhatIsDrawn() async throws {
        let page = try page("settings.appearance")
        await settle("ready") { page.runtime.value(of: "data").map { "\($0)".contains("dayClassic") } ?? false }
        settings.appearance.schedule = .off // following the system, picking a theme asks first
        var drawn: [String] = []
        settings.onTheme = { drawn.append($0) }
        settings.perform("appearance.pickTheme", [.string("nightAccent")])
        XCTAssertEqual(drawn, ["nightAccent"])
        XCTAssertTrue(settings.palette?.isDark == true)
        settings.perform("appearance.accent", [.string("a1")])
        XCTAssertEqual(settings.palette?.accent.rgbHex, "#f83b4c")
        settings.perform("appearance.bubbles", [.bool(false)])
        XCTAssertEqual(settings.palette?.bubbled, false)
        settings.perform("appearance.fontSize", [.int(16)])
        XCTAssertEqual(ChatFont.size, 16)
        settings.perform("appearance.monochrome", [.bool(false)])
        XCTAssertFalse(Palette.greysContent)
        _ = page.handle("toggle", [.string("theme_night_mode")])
        await settle("day") { settings.themeName == settings.appearance.light }
        _ = page.handle("toggle", [.string("theme_night_mode")])
        await settle("night") { settings.themeName == "nightAccent" }
        settings.perform("appearance.reset")
        XCTAssertNil(settings.appearance.accent("nightAccent"))
    }

    /// As the Mac's default; a theme picked while this app's default was not to follow stays, and so does turning it off.
    func testTheThemeFollowsTheSystemUntilOneIsPicked() {
        settings.themeName = "day"
        XCTAssertEqual(settings.appearance.schedule, .system)
        var dark = true
        settings.systemIsDark = { dark }
        settings.followSchedule()
        XCTAssertEqual(settings.themeName, "nightAccent")
        dark = false
        settings.followSchedule()
        XCTAssertEqual(settings.themeName, "dayClassic")
        settings.appearance.keep("monochrome")
        XCTAssertEqual(settings.appearance.schedule, .off)
        settings.perform("autoNight.system")
        XCTAssertEqual(settings.appearance.schedule, .system)
        settings.perform("autoNight.disable")
        XCTAssertEqual(settings.appearance.schedule, .off)
    }

    func testAutoNightFollowsTheClock() throws {
        settings.appearance.keep("day")
        settings.themeName = "day"
        settings.perform("autoNight.schedule")
        XCTAssertEqual(settings.appearance.schedule, .hours(from: 22, to: 9))
        let calendar = Calendar.current
        func at(_ hour: Int) -> Date { calendar.date(bySettingHour: hour, minute: 30, second: 0, of: Date())! }
        settings.followSchedule(at: at(23))
        XCTAssertEqual(settings.themeName, "nightAccent")
        settings.followSchedule(at: at(12))
        XCTAssertEqual(settings.themeName, "day")
        settings.perform("autoNight.from", [.int(11)])
        settings.perform("autoNight.to", [.int(13)])
        settings.followSchedule(at: at(12))
        XCTAssertEqual(settings.themeName, "nightAccent")
        var dark = false
        settings.systemIsDark = { dark }
        settings.perform("autoNight.system")
        XCTAssertEqual(settings.themeName, "day")
        dark = true
        settings.perform("autoNight.setTheme", [.string("monochromeDark")])
        XCTAssertEqual(settings.themeName, "monochromeDark")
        settings.perform("autoNight.disable")
        XCTAssertEqual(settings.appearance.schedule, .off)
    }

    func testSunAndPlace() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        // Greenwich, 21 June 2024: the sun rises at 4:43 and sets at 21:21.
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 6, day: 21, hour: 12)))
        let sun = try XCTUnwrap(Sun.times(day, latitude: 51.48, longitude: 0, calendar: calendar))
        XCTAssertEqual(sun.sunrise.timeIntervalSince(calendar.date(bySettingHour: 4, minute: 43, second: 0, of: day)!), 0, accuracy: 240)
        XCTAssertEqual(sun.sunset.timeIntervalSince(calendar.date(bySettingHour: 21, minute: 21, second: 0, of: day)!), 0, accuracy: 240)
        XCTAssertNil(Sun.times(day, latitude: 80, longitude: 0, calendar: calendar), "the sun does not set")
        let place = try XCTUnwrap(Sun.coordinates("+554521+0373704"))
        XCTAssertEqual(place.0, 55.756, accuracy: 0.01)
        XCTAssertEqual(place.1, 37.618, accuracy: 0.01)
    }
}
