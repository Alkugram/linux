import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The Mac's calendar.search.loom (CalendarSearchLoomLibrary): picks the day a chat jumps to, from 2013 to today.
public final class CalendarSearch {
    static let lowYear = 2013
    /// The first year offered.
    public var firstYear = CalendarSearch.lowYear
    private let strings: Strings
    public var now: () -> Date = Date.init
    /// How many clicks the last press was: a double click on a day goes there at once.
    public var clickCount: () -> Int = { 1 }

    public init(strings: Strings) { self.strings = strings }

    private let calendar = Calendar(identifier: .gregorian)
    private func seconds(_ date: Date) -> Value { .int(Int(date.timeIntervalSince1970)) }
    private func monthStart(_ date: Date) -> Date { calendar.dateInterval(of: .month, for: date)?.start ?? date }
    private func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: strings.language)
        formatter.calendar = calendar
        formatter.dateFormat = format
        return formatter
    }

    /// The document's state, opened on `current`.
    public func state(_ current: Date) -> [String: Value] {
        let today = calendar.startOfDay(for: now())
        let earliest = calendar.date(from: DateComponents(year: firstYear, month: 1, day: 1)) ?? today
        func day(_ date: Date) -> Value { .record(["day": seconds(date), "month": seconds(monthStart(date))]) }
        return ["initialDates": .record(["requested": day(calendar.startOfDay(for: current)), "earliest": day(earliest), "today": day(today)])]
    }

    func month(_ month: Date) -> Value {
        let start = monthStart(month), today = calendar.startOfDay(for: now()), currentMonth = monthStart(today)
        guard let range = calendar.range(of: .day, in: .month, for: start) else { return .null }
        let full = formatter("")
        full.dateStyle = .full
        full.timeStyle = .none
        let days = range.compactMap { calendar.date(byAdding: .day, value: $0 - 1, to: start) }.map { Value.record(["date": seconds($0), "title": .string(full.string(from: $0))]) }
        func step(_ n: Int) -> Value { calendar.date(byAdding: .month, value: n, to: start).map(seconds) ?? .null }
        return .record([
            "start": seconds(start), "monthName": .string(formatter("LLLL").string(from: start)), "yearName": .string(formatter("yyyy").string(from: start)),
            "monthNumber": .int(calendar.component(.month, from: start)), "year": .int(calendar.component(.year, from: start)),
            "weekday": .int(calendar.component(.weekday, from: start)), "symbols": .list((formatter("EEE").shortStandaloneWeekdaySymbols ?? []).map(Value.string)),
            "days": .list(days), "previousMonth": step(-1), "nextMonth": step(1),
            "currentMonth": seconds(currentMonth), "currentYear": .int(calendar.component(.year, from: today)), "today": seconds(today),
            "nextYearMonth": .null, "nextYearDay": .null, "limit": .null, "lowYear": .int(firstYear), "noYear": .int(1), "canBeNoYear": .bool(false),
            "onlyFuture": .bool(false), "title": .string(formatter("LLLL yyyy").string(from: start).capitalized),
        ])
    }

    func monthMenu(_ month: Date) -> Value {
        let last = monthStart(calendar.startOfDay(for: now()))
        let lastYear = calendar.component(.year, from: last)
        let starts = lastYear < firstYear ? [] : (firstYear...lastYear).flatMap { year -> [Value] in
            (1...12).map { calendar.date(from: DateComponents(year: year, month: $0, day: 1)).map(seconds) ?? .null }
        }
        return .record([
            "firstYear": .int(firstYear), "lastMonth": seconds(last), "selectedMonth": seconds(monthStart(month)), "starts": .list(starts),
            "names": .list((formatter("LLLL").standaloneMonthSymbols ?? []).map { .string($0.capitalized) }),
        ])
    }

    public func install(into libraries: LoomLibraries) {
        func date(_ args: [Value]) -> Date? { args.first?.asDouble.map { Date(timeIntervalSince1970: $0) } }
        libraries.implement("calendarSearch.month") { [weak self] args in date(args).flatMap { self?.month($0) } ?? .null }
        libraries.implement("calendarSearch.monthMenuData") { [weak self] args in date(args).flatMap { self?.monthMenu($0) } ?? .null }
        libraries.implement("calendarSearch.clickCount") { [weak self] _ in .int(self?.clickCount() ?? 1) }
        // The days' pictures are not drawn yet.
        libraries.implementSource("calendarModal.previews") { _, _, update in update(.record([:])); return {} }
    }

}

extension Account {
    /// The first message sent in a chat at `date` or later, else its last one before (nil in an empty chat). TDLib only
    /// finds the last message up to a date (getChatMessageByDate), so the one after that is asked for. Reads.
    public func message(from date: Date, in chat: Int64) async -> Int64? {
        let start = Int(date.timeIntervalSince1970)
        func last(upTo date: Int) async -> Int64? { try? await client.request(TDObject("getChatMessageByDate", ["chat_id": chat, "date": date])).int("id") }
        guard let before = await last(upTo: start - 1) else {
            // Nothing before that day: the chat began on it (or later, and then there is nothing to go to). Its first
            // message is at most a page up.
            guard let day = await last(upTo: start + 86_399) else { return nil }
            let older = try? await client.request(TDObject("getChatHistory", ["chat_id": chat, "from_message_id": day, "offset": 0, "limit": 100, "only_local": false]))
            return older?.objects("messages").compactMap { $0.int("id") }.min() ?? day
        }
        let after = try? await client.request(TDObject("getChatHistory", ["chat_id": chat, "from_message_id": before, "offset": -1, "limit": 2, "only_local": false]))
        return after?.objects("messages").compactMap { $0.int("id") }.filter { $0 > before }.min() ?? before
    }
}
