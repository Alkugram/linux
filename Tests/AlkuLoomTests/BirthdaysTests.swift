@testable import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest
@testable import AlkuLoom

@MainActor
final class BirthdaysTests: XCTestCase {
    private func make() -> (Birthdays, FakeTDServer) {
        let server = FakeTDServer()
        let account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("birthdays-\(UUID().uuidString)"), testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for (id, name) in [(5, "Vera"), (6, "Oleg")] {
            account.store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": id, "first_name": name, "last_name": "", "type": ["@type": "userTypeRegular"]] as [String: Any]]))
        }
        let palette = Palette.builtIn("day")!, strings = Strings(language: "en")
        let birthdays = Birthdays(account: account, avatars: Avatars(account: account, palette: palette, scale: 1), strings: strings, palette: palette)
        birthdays.now = { DateComponents(calendar: .init(identifier: .gregorian), year: 2025, month: 2, day: 28, hour: 12).date! }
        return (birthdays, server)
    }
    private func close(_ people: [(Int, Int, Int)]) -> TDObject {
        TDObject("updateContactCloseBirthdays", ["close_birthday_users": people.map { ["@type": "closeBirthdayUser", "user_id": $0.0, "birthdate": ["@type": "birthdate", "day": $0.1, "month": $0.2, "year": 0]] as [String: Any] }])
    }

    func testOnlyTodaysBirthdaysCount() {
        let (birthdays, _) = make()
        XCTAssertNil(birthdays.row())
        birthdays.apply(close([(5, 28, 2), (6, 1, 3), (99, 28, 2)]))
        XCTAssertEqual(birthdays.today, [5], "tomorrow's and unknown people's are left out")
        guard case let .record(row)? = birthdays.row() else { return XCTFail() }
        XCTAssertTrue(row["label"]?.asString?.contains("Vera") == true)
        // Born on the 29th of February: the 28th in a year without it.
        birthdays.apply(close([(5, 28, 2), (6, 29, 2)]))
        XCTAssertEqual(birthdays.today, [5, 6])
    }

    func testClosingHidesOnTheServer() {
        let (birthdays, server) = make()
        birthdays.apply(close([(5, 28, 2)]))
        birthdays.dismiss()
        XCTAssertNil(birthdays.row())
        XCTAssertEqual(server.requests("hideContactCloseBirthdays").count, 1)
        birthdays.apply(TDObject("updateSuggestedActions", ["added_actions": [["@type": "suggestedActionSetBirthdate"]], "removed_actions": [Any]()]))
        XCTAssertNotNil(birthdays.row())
        birthdays.dismiss()
        XCTAssertEqual(server.requests("hideSuggestedAction").first?.object("action")?.type, "suggestedActionSetBirthdate")
    }

    func testAddingYourOwn() async {
        let (birthdays, server) = make()
        birthdays.apply(TDObject("updateSuggestedActions", ["added_actions": [["@type": "suggestedActionSetBirthdate"]], "removed_actions": [Any]()]))
        server.on("setBirthdate", TDObject("ok"))
        let date = DateComponents(calendar: .init(identifier: .gregorian), year: 1990, month: 5, day: 17, hour: 12).date!
        let problem = await birthdays.set(date, withYear: false)
        XCTAssertNil(problem)
        let sent = server.requests("setBirthdate").first?.object("birthdate")
        XCTAssertEqual([sent?.int("day"), sent?.int("month"), sent?.int("year")], [17, 5, 0])
        XCTAssertFalse(birthdays.suggestsOwn)
        for request in server.requests("setBirthdate") + server.requests("hideSuggestedAction") { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], []) }
    }
}
