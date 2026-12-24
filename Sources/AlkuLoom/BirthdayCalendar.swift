import Foundation
import LoomCore

/// The Mac's calendar for a birthday (CalendarPickerDates with a low year of 1900 and "—" for no year), for
/// `calendar.picker.loom` in a modal. A date without a year is one of the year 1, as the Mac keeps it.
struct BirthdayCalendar {
    static let noYear = 1, lowYear = 1900
    let language: String
    var now = Date()
    private let calendar = Calendar(identifier: .gregorian)

    init(language: String, now: Date = Date()) {
        self.language = language
        self.now = now
    }

    static func seconds(_ date: Date) -> Value { .int(Int(date.timeIntervalSince1970.rounded(.down))) }
    static func date(_ value: Value?) -> Date? { value?.asDouble.map { Date(timeIntervalSince1970: $0) } }

    func date(year: Int, month: Int, day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? now
    }

    /// A picked date as TDLib's birthdate (year 0: hidden).
    func birthdate(_ date: Date) -> (day: Int, month: Int, year: Int) {
        let parts = calendar.dateComponents([.day, .month, .year, .era], from: date)
        let year = parts.year ?? 0
        return (parts.day ?? 1, parts.month ?? 1, year < Self.lowYear ? 0 : year)
    }

    func state(_ current: Date, scale: Double) -> [String: Value] {
        ["month": Self.seconds(start(current)), "selectedDay": Self.seconds(calendar.startOfDay(for: current)), "height": .double(300),
         "backingScale": .double(scale), "autoclose": .bool(true)]
    }

    private func start(_ date: Date) -> Date { calendar.dateInterval(of: .month, for: date)?.start ?? date }

    func month(_ month: Date) -> Value {
        let start = start(month), today = calendar.startOfDay(for: now)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language)
        formatter.calendar = calendar
        formatter.dateFormat = "LLLL"
        let name = formatter.string(from: start)
        formatter.dateFormat = "yyyy"
        let full = DateFormatter()
        full.locale = Locale(identifier: language)
        full.dateStyle = .full
        full.timeStyle = .none
        let days = (calendar.range(of: .day, in: .month, for: start) ?? 1..<2).compactMap { calendar.date(byAdding: .day, value: $0 - 1, to: start) }
        func step(_ n: Int) -> Value { calendar.date(byAdding: .month, value: n, to: start).map(Self.seconds) ?? .null }
        return .record([
            "start": Self.seconds(start), "monthName": .string(name), "yearName": .string(formatter.string(from: start)),
            "monthNumber": .int(calendar.component(.month, from: start)), "year": .int(calendar.component(.year, from: start)),
            "weekday": .int(calendar.component(.weekday, from: start)), "symbols": .list((formatter.shortWeekdaySymbols ?? []).map(Value.string)),
            "days": .list(days.map { .record(["date": Self.seconds($0), "title": .string(full.string(from: $0))]) }),
            "previousMonth": step(-1), "nextMonth": step(1), "currentMonth": Self.seconds(self.start(today)),
            "currentYear": .int(calendar.component(.year, from: today)), "today": Self.seconds(today), "nextYearMonth": .null, "nextYearDay": .null,
            "limit": .null, "lowYear": .int(Self.lowYear), "noYear": .int(Self.noYear), "canBeNoYear": .bool(true), "onlyFuture": .bool(false),
        ])
    }

    func changeYear(month: Date, selectedDay: Date, year: Int?) -> Value {
        let today = calendar.startOfDay(for: now), currentYear = calendar.component(.year, from: today)
        let requested = year ?? Self.noYear
        let target = requested == Self.noYear ? Self.noYear : min(max(requested, Self.lowYear), currentYear)
        let first = date(year: target, month: calendar.component(.month, from: month), day: 1)
        let day = calendar.component(.day, from: selectedDay), last = calendar.range(of: .day, in: .month, for: first)?.count ?? 28
        func selection(_ date: Date) -> Value { .record(["month": Self.seconds(start(date)), "day": Self.seconds(date)]) }
        func at(_ day: Int) -> Value { selection(calendar.date(byAdding: .day, value: day - 1, to: first) ?? first) }
        return .record([
            "dayNumber": .int(day), "lastDayNumber": .int(last), "candidate": at(day), "lastDay": at(last), "today": selection(today), "limit": .null,
            "year": .int(requested), "noYear": .int(Self.noYear), "lowYear": .int(Self.lowYear), "currentYear": .int(currentYear),
            "canBeNoYear": .bool(true), "onlyFuture": .bool(false),
        ])
    }
}
