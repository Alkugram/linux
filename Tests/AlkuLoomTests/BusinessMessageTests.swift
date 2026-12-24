@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// The greeting and the away message.
@MainActor
final class BusinessMessageTests: BusinessTestCase {
    private func page(_ kind: QuickReplies.Kind) async throws -> LoomView {
        business.messageKind = kind
        let page = try open("business.message", ["kind": .string(kind == .away ? "away" : "greetings")])
        await wait("draft") { value(page, "draft") != .null }
        return page
    }

    func testRecipientsSurviveTheirIds() {
        let all = BusinessRecipients(excludes: false, ids: BusinessRecipients.categories.map(\.id) + [2001, 2002], never: [2003])
        XCTAssertEqual(BusinessRecipients(TDObject(all.td)), all)
        XCTAssertEqual(all.td["chat_ids"] as? [Int64], [2001, 2002], "the kinds are no chats")
        XCTAssertEqual(BusinessRecipients(nil), BusinessRecipients(excludes: true, ids: []))
    }

    func testGreetingShowsAndSaves() async throws {
        let page = try await page(.greeting)
        XCTAssertEqual(value(page, "draft.enabled"), .bool(true))
        XCTAssertEqual(value(page, "draft.period"), .int(14))
        XCTAssertEqual(value(page, "data.shortcut.id"), .int(1))
        XCTAssertEqual(value(page, "draft.exclude"), BusinessLibrary.packed([Int64.min + 3, 2001]))
        XCTAssertFalse(value(page, "changed").isTruthy)
        page.handle("select", [.string("period"), .int(3)])
        page.handle("recipientRemoved", [.list([.string("all"), .string("2001")])])
        page.handle("done")
        await wait("saved") { !self.server.requests("setBusinessGreetingMessageSettings").isEmpty }
        let sent = server.requests("setBusinessGreetingMessageSettings").first?.object("greeting_message_settings")
        XCTAssertEqual(sent?.int("inactivity_days"), 28)
        XCTAssertEqual(sent?.int("shortcut_id"), 1)
        XCTAssertEqual(sent?.object("recipients").map { BusinessRecipients($0) }, BusinessRecipients(ids: [Int64.min + 3]))
    }

    func testTurningTheGreetingOffSendsNothingElse() async throws {
        let page = try await page(.greeting)
        page.handle("toggle", [.string("enabled")])
        page.handle("done")
        await wait("saved") { !self.server.requests("setBusinessGreetingMessageSettings").isEmpty }
        XCTAssertNil(server.requests("setBusinessGreetingMessageSettings").first?.object("greeting_message_settings"))
    }

    func testAwayNeedsAMessageFirst() async throws {
        let page = try await page(.away)
        XCTAssertEqual(value(page, "draft.enabled"), .bool(false))
        page.handle("toggle", [.string("enabled")])
        page.handle("open", [.string("schedule_custom")])
        page.handle("done")
        XCTAssertTrue(server.requests("setBusinessAwayMessageSettings").isEmpty)
        // The page's row opens the away message's own chat; what is written there makes it.
        var room: Int64?
        business.openRoom = { room = $0 }
        page.handle("open", [.string("create_message")])
        await wait("room") { room != nil }
        XCTAssertEqual(account.replies.target(room), .shortcut(name: "away"))
        account.sendText("We are closed", to: try XCTUnwrap(room))
        await wait("made") { self.value(page, "data.shortcut.id") != .null }
        page.handle("done")
        await wait("saved") { !self.server.requests("setBusinessAwayMessageSettings").isEmpty }
        let sent = server.requests("setBusinessAwayMessageSettings").first?.object("away_message_settings"), schedule = sent?.object("schedule")
        XCTAssertEqual(sent?.int("shortcut_id"), account.replies.shortcut(.away)?.id)
        XCTAssertEqual(sent?.bool("offline_only"), true)
        XCTAssertEqual(schedule?.type, "businessAwayMessageScheduleCustom")
        XCTAssertEqual((schedule?.int("end_date") ?? 0) - (schedule?.int("start_date") ?? 0), 604_800)
        XCTAssertTrue(server.requests("sendMessage").isEmpty)
        // Opened again, it shows what was saved.
        let again = try await self.page(.away)
        XCTAssertEqual(value(again, "draft.schedule"), .string("custom"))
    }

    func testAShortcutNotSentYetCannotBeChosen() {
        XCTAssertTrue(QuickReplies.Shortcut(id: 7, name: "a", first: nil, count: 1).isOnServer)
        XCTAssertFalse(QuickReplies.Shortcut(id: 2_000_000_000, name: "a", first: nil, count: 1).isOnServer)
        XCTAssertNil(BusinessLibrary.request(.greeting, .record(["enabled": .bool(true), "recipientMode": .string("all"), "period": .int(7)]), shortcut: nil))
    }

    func testDates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12))!, strings = Strings(language: "en")
        func label(_ day: Int) -> String { BusinessLibrary.dateLabel(Int(calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: 9, minute: 5))!.timeIntervalSince1970), strings, calendar: calendar, now: now) }
        XCTAssertTrue(label(10).hasPrefix("today at "), label(10))
        XCTAssertTrue(label(11).hasPrefix("tomorrow at "), label(11))
        XCTAssertTrue(label(17).hasPrefix("Mar 17 at "), label(17))
    }

    func testThePickerOffersKindsAndPeople() async throws {
        let palette = try XCTUnwrap(Palette.builtIn("day")), avatars = Avatars(account: account, palette: palette, scale: 1), strings = Strings.shared
        business.pickers = PeerPicker(account: account, avatars: avatars, pane: ChatPaneLibrary(account: account, avatars: avatars, strings: strings), strings: strings, modals: modals)
        var picked: [Int64]?
        business.pickRecipients(first: "newChats", [2001]) { picked = $0 }
        await wait("open") { self.business.pickers?.session != nil }
        guard case let .record(shown)? = business.pickers?.session?.entries() else { return XCTFail("no rows") }
        let ids = (shown["items"]?.asList ?? []).compactMap { if case let .record(row) = $0 { return row["peerId"]?.asString.flatMap { Int64($0) } } else { return nil } }
        XCTAssertEqual(Array(ids.prefix(3)), [Int64.min + 2, Int64.min + 3, Int64.min + 4])
        XCTAssertTrue(ids.contains(2001))
        XCTAssertTrue(ids.dropFirst(3).allSatisfy { $0 > 0 && $0 != self.account.store.myId && self.account.store.users[$0]?.type != "userTypeBot" }, "people only")
        modals.top?.finish(BusinessLibrary.packed([Int64.min + 2, 2002]))
        await wait("picked") { picked != nil }
        XCTAssertEqual(picked, [Int64.min + 2, 2002])
    }
}
