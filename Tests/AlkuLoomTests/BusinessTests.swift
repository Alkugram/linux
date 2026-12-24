@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// Telegram Business: its pages over the demo's answers, and that every request fits the schema.
@MainActor
class BusinessTestCase: XCTestCase {
    var demo: DemoServer!
    var account: Account!
    var business: BusinessLibrary!
    var modals: ModalHost!
    var ui: SettingsUILibrary!
    var libraries: LoomLibraries!
    var pages: [LoomView] = []
    var make: ((String, LoomLibraries) throws -> LoomView)!
    var server: FakeTDServer { demo.server }

    override func setUp() async throws {
        demo = DemoServer()
        demo.log = { _ in }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("business-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        demo.installBusiness(chat: true)
        let strings = Strings.shared, palette = try XCTUnwrap(Palette.builtIn("day")), theme = AppTheme(palette: palette, scale: 1).loomTheme
        make = { name, libraries in
            var context = LoomUIContext(theme: theme, localize: { strings($0) })
            context.libraries = libraries
            let view = LoomView(document: try Screens.compile(name, libraries: libraries), theme: theme, environment: AppEnvironment(strings: strings),
                                frame: CGRect(x: 0, y: 0, width: 600, height: 800), native: context, trust: .app)
            view.install(libraries: libraries)
            return view
        }
        modals = ModalHost(strings: strings, compile: make)
        modals.view.frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        business = BusinessLibrary(account: account, strings: strings, modals: modals, avatars: Avatars(account: account, palette: palette, scale: 1),
                                   emoji: CustomEmoji(account: account, palette: palette), palette: { palette })
        ui = SettingsUILibrary()
        modals.connect(ui)
        libraries = Screens.declarations(SettingsPages.libraries)
        business.install(into: libraries)
        ui.install(into: libraries)
        pages = []
        business.push = { [weak self] name, _, state in _ = try? self?.open(name, state) }
        business.pages = { [weak self] in self?.pages ?? [] }
        server.reset()
    }

    override func tearDown() async throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        for sent in server.requests { XCTAssertEqual(schema.problems(sent), [], sent.type) }
        pages = []
    }

    @discardableResult
    func open(_ name: String, _ state: [String: Value] = [:]) throws -> LoomView {
        let view = try make(name, libraries)
        for (key, value) in state { view.runtime.set(key, value) }
        view.updateNow()
        pages.append(view)
        return view
    }

    func wait(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }

    /// A field of a page's record, "loc.address".
    func value(_ view: LoomView, _ path: String) -> Value {
        var parts = path.split(separator: ".").map(String.init)
        var value = view.runtime.value(of: parts.removeFirst()) ?? .null
        for part in parts { if case let .record(fields) = value { value = fields[part] ?? .null } else { return .null } }
        return value
    }

    func ready(_ view: LoomView, _ name: String) async { await wait("\(name) ready") { value(view, name + ".ready").isTruthy } }
}

final class BusinessTests: BusinessTestCase {
    private func hours(_ sets: [(Int, Int)]) -> TDObject {
        TDObject("businessOpeningHours", ["time_zone_id": "Europe/London", "opening_hours": sets.map { ["@type": "businessOpeningHoursInterval", "start_minute": $0.0, "end_minute": $0.1] as [String: Any] }])
    }

    private func saved(_ sets: [(Int, Int)]) -> [[Int64]] {
        let schedule = BusinessHours.schedule(enabled: true, zone: "Europe/London", days: BusinessHours.days(hours(sets)))
        return BusinessHours.request(schedule).object("opening_hours")?.objects("opening_hours").map { [$0.int("start_minute") ?? -1, $0.int("end_minute") ?? -1] } ?? []
    }

    private static let sticker: [String: Any] = ["@type": "sticker", "width": 512, "height": 512, "sticker": ["@type": "file", "id": 77] as [String: Any]]

    func testHoursSurviveEditing() {
        let day = 1440
        XCTAssertEqual(saved([(540, 1080), (day + 540, day + 1080)]), [[540, 1080], [Int64(day + 540), Int64(day + 1080)]])
        XCTAssertEqual(saved([(0, 7 * day)]), [[0, Int64(7 * day)]], "always open")
        XCTAssertEqual(saved([(1320, 1560)]), [[1320, 1560]], "over midnight stays one set")
        XCTAssertEqual(saved([(6 * day + 1320, 7 * day + 120)]), [[Int64(6 * day + 1320), Int64(7 * day + 120)]], "Sunday into Monday")
        XCTAssertEqual(BusinessHours.request(.null)["opening_hours"] as? NSNull, NSNull())
    }

    func testOverlappingHoursAreRefused() {
        func day(_ sets: [(Int, Int)]) -> Value {
            .record(["open": .bool(true), "hours": .list(sets.enumerated().map { .record(["id": .int($0), "from": .int($1.0), "to": .int($1.1)]) })])
        }
        let closed = Value.record(["open": .bool(false), "hours": .list([])])
        XCTAssertEqual(BusinessHours.schedule(enabled: true, zone: "UTC", days: [day([(540, 720), (700, 900)])]), .string("invalid"))
        XCTAssertEqual(BusinessHours.schedule(enabled: true, zone: "UTC", days: [day([(0, 60)])] + [Value](repeating: closed, count: 5) + [day([(1320, 1500)])]), .string("invalid"))
        XCTAssertEqual(BusinessHours.schedule(enabled: false, zone: "UTC", days: []), .null)
    }

    func testHoursPageSaves() async throws {
        let page = try open("business.hours")
        await ready(page, "hours")
        await ready(page, "zones")
        XCTAssertFalse(value(page, "changed").isTruthy, "nothing to save yet")
        page.handle("zonePicked", [.string("Asia/Tokyo")])
        XCTAssertTrue(value(page, "changed").isTruthy)
        page.handle("done")
        await wait("saved") { !server.requests("setBusinessOpeningHours").isEmpty }
        XCTAssertEqual(server.requests("setBusinessOpeningHours").first?.object("opening_hours")?.string("time_zone_id"), "Asia/Tokyo")
        XCTAssertEqual(server.requests("setBusinessOpeningHours").first?.object("opening_hours")?.objects("opening_hours").count, 5)
        // The next page shows what was saved.
        let again = try open("business.hours")
        await ready(again, "hours")
        XCTAssertEqual(value(again, "hours.timezone"), .string("Asia/Tokyo"))
    }

    func testLocationPageSavesAndClears() async throws {
        business.pickPlace = { _, done in done(PickedPlace(latitude: 51.5, longitude: -0.12)) }
        let page = try open("business.location")
        await ready(page, "loc")
        await wait("the address") { value(page, "address").text != "" }
        page.runtime.set("address", .string("2 Sample Road"))
        page.handle("edited")
        page.handle("done")
        await wait("saved") { !server.requests("setBusinessLocation").isEmpty }
        XCTAssertEqual(server.requests("setBusinessLocation").first?.object("location")?.string("address"), "2 Sample Road")
        XCTAssertNil(BusinessLibrary.locationRequest(address: "", 1, 2).object("location"), "no address: no location")
        XCTAssertEqual(TDSchema.shared?.problems(BusinessLibrary.locationRequest(address: "", nil, nil)), [])
        XCTAssertEqual(TDSchema.shared?.problems(BusinessLibrary.locationRequest(address: "Here", 1.5, 2)), [])
    }

    func testStartPage() async throws {
        let sticker = Self.sticker
        business.pickSticker = { $0(TDObject(sticker)) }
        let page = try open("business.intro")
        await ready(page, "data")
        await wait("the page") { value(page, "ready").isTruthy }
        page.runtime.set("title", .string("Repairs"))
        page.runtime.set("message", .string("Tell us"))
        page.handle("input", [.string("title"), .string("Repairs")])
        page.handle("done")
        await wait("saved") { !server.requests("setBusinessStartPage").isEmpty }
        let sent = try XCTUnwrap(server.requests("setBusinessStartPage").first?.object("start_page"))
        XCTAssertEqual(sent.string("title"), "Repairs")
        XCTAssertEqual(sent.string("message"), "Tell us")
        XCTAssertEqual(TDSchema.shared?.problems(BusinessLibrary.introRequest(title: "", message: "", sticker: nil)), [])
        XCTAssertEqual(TDSchema.shared?.problems(BusinessLibrary.introRequest(title: "a", message: "", sticker: TDObject(sticker))), [])
    }

    func testEmptyChatCardUsesTheStartPage() throws {
        var page = try XCTUnwrap(TDObject(Demo.repairs).object("start_page"))
        let card = EmptyChatCard(startPage: page, name: "Loom Repairs", greeting: TDObject(Self.sticker), strings: .shared)
        XCTAssertEqual(card.sticker?.object("sticker")?.int("id"), 77, "a greeting while the business has no sticker of its own")
        page["title"] = ""
        XCTAssertEqual(card.title, "Loom Repairs")
        XCTAssertTrue(card.note.contains("Loom Repairs"))
        let bare = EmptyChatCard(startPage: TDObject("businessStartPage", ["title": "", "message": ""]), name: "A", greeting: nil, strings: .shared)
        XCTAssertFalse(EmptyChatCard(startPage: page, name: "A", greeting: nil, strings: .shared).title.isEmpty)
        XCTAssertFalse(bare.title.isEmpty, "the usual words")
    }

    func testARefusedChangeSaysSo() async throws {
        server.fail("setBusinessLocation", "BUSINESS_ADDRESS_INVALID")
        var answered = false
        business.change(BusinessLibrary.locationRequest(address: "x", nil, nil)) { answered = $0 == nil }
        await wait("the refusal") { answered }
    }
}
