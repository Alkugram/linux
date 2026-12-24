import AlkuCore
import Foundation
import LoomCore

/// The Mac's date and time picker (DateSelectorLoomLibrary, `app.date_picker.loom` in its "date" mode) with its
/// future-only month calendar (CalendarPickerLoomLibrary, `calendar.picker.loom`). The host shows both documents and
/// gives the callbacks below what they need.
public final class DateSelector {
    let strings: Strings
    public private(set) var isOpen = false
    public private(set) var title = ""
    public private(set) var button = ""
    /// The calendar under the day button: the day it starts at, and the button's element id; nil: closed.
    public private(set) var calendar: (current: Date, anchor: String)?
    private var chosen: ((Date) -> Void)?
    private var dayPicked: ((Date) -> Void)?
    /// The picker or its calendar opened or closed.
    public var onChange: (() -> Void)?
    /// An element should shake (a time that has passed).
    public var onShake: ((String) -> Void)?
    var now: () -> Date = { Date() }

    public init(strings: Strings) { self.strings = strings }

    /// The Mac's `.date(title:doneTitle:)`, an hour from now to begin with.
    public func open(title: String, button: String, chosen: @escaping (Date) -> Void) {
        self.title = title
        self.button = button
        self.chosen = chosen
        calendar = nil
        isOpen = true
        onChange?()
    }

    public func close() {
        guard isOpen else { return }
        isOpen = false
        chosen = nil
        closeCalendar(silent: true)
        onChange?()
    }

    public func closeCalendar(silent: Bool = false) {
        guard calendar != nil else { return }
        calendar = nil
        dayPicked = nil
        if !silent { onChange?() }
    }

    /// `app.date_picker`'s state for a new opening.
    public func state() -> [String: Value] {
        ["mode": .string("date"), "start": .double((now().timeIntervalSince1970 + 3600).rounded(.down)), "hasSeconds": .bool(true),
         "info": .string(""), "action": .string(""), "period": .null]
    }

    /// `calendar.picker`'s state for the calendar that is open.
    public func calendarState(scale: Double) -> [String: Value] {
        let current = calendar?.current ?? now()
        let gregorian = Calendar(identifier: .gregorian)
        let month = gregorian.dateInterval(of: .month, for: current)?.start ?? current
        return ["month": .int(Self.seconds(month)), "selectedDay": .int(Self.seconds(gregorian.startOfDay(for: current))), "chosenDay": .null,
                "height": .double(300), "backingScale": .double(scale), "autoclose": .bool(true), "finished": .bool(false), "transitionDirection": .string("")]
    }

    static func seconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970.rounded(.down)) }

    var locale: Locale { Locale(identifier: strings.language) }

    /// DateSelectorUtil.formatDay: "Today", otherwise "MMM d, yyyy" in Telegram's language.
    func dayTitle(_ date: Date) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now()) { return strings("Date.Today", fallback: "Today") }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateFormat = "MMM d, yyyy"
        return formatter.string(from: date)
    }

    func moment(_ date: Date) -> Value {
        let parts = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return .record(["start": .int(Self.seconds(Calendar.current.startOfDay(for: date))), "title": .string(dayTitle(date)),
                        "today": .bool(Calendar.current.isDate(date, inSameDayAs: now())), "hours": .int(parts.hour ?? 0),
                        "minutes": .int(parts.minute ?? 0), "seconds": .int(parts.second ?? 0), "time": .string(TimeFormat.listTime(Self.seconds(date)))])
    }

    /// CalendarPickerDates.month with `onlyFuture`.
    func month(_ month: Date) -> Value {
        let gregorian = Calendar(identifier: .gregorian)
        let today = gregorian.startOfDay(for: now())
        let currentMonth = gregorian.dateInterval(of: .month, for: today)?.start ?? today
        guard let start = gregorian.dateInterval(of: .month, for: month)?.start, let range = gregorian.range(of: .day, in: .month, for: start) else { return .null }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = gregorian
        formatter.dateFormat = "LLLL"
        let name = formatter.string(from: start)
        formatter.dateFormat = "yyyy"
        let full = DateFormatter()
        full.locale = locale
        full.dateStyle = .full
        full.timeStyle = .none
        let days = range.compactMap { gregorian.date(byAdding: .day, value: $0 - 1, to: start) }
            .map { Value.record(["date": .int(Self.seconds($0)), "title": .string(full.string(from: $0))]) }
        func step(_ unit: Calendar.Component, _ n: Int, _ date: Date) -> Value { gregorian.date(byAdding: unit, value: n, to: date).map { .int(Self.seconds($0)) } ?? .null }
        return .record([
            "start": .int(Self.seconds(start)), "monthName": .string(name), "yearName": .string(formatter.string(from: start)),
            "monthNumber": .int(gregorian.component(.month, from: start)), "year": .int(gregorian.component(.year, from: start)),
            "weekday": .int(gregorian.component(.weekday, from: start)), "symbols": .list((formatter.shortWeekdaySymbols ?? []).map(Value.string)),
            "days": .list(days), "previousMonth": step(.month, -1, start), "nextMonth": step(.month, 1, start),
            "currentMonth": .int(Self.seconds(currentMonth)), "currentYear": .int(gregorian.component(.year, from: today)),
            "today": .int(Self.seconds(today)), "nextYearMonth": step(.year, 1, currentMonth), "nextYearDay": step(.year, 1, today),
            "limit": .null, "lowYear": .int(2013), "noYear": .int(1), "canBeNoYear": .bool(false), "onlyFuture": .bool(true),
        ])
    }

    func finish(_ value: Value) {
        guard case let .record(fields) = value, let date = fields["date"]?.asDouble else { close(); return }
        let done = chosen
        close()
        done?(Date(timeIntervalSince1970: date))
    }

    /// For `app.date_picker`.
    public func install(into libraries: LoomLibraries) {
        libraries.implement("dateSelector.moment") { [weak self] args in
            guard let self, let seconds = args.first?.asDouble else { return .null }
            return self.moment(Date(timeIntervalSince1970: seconds))
        }
        libraries.implement("dateSelector.now") { [weak self] _ in .double((self?.now() ?? Date()).timeIntervalSince1970) }
        libraries.implement("dateSelector.doneTitle") { _ in .null }
        libraries.implementSource("dateSelector.sendWhenOnline") { _, _, update in update(.bool(false)); return {} }
        libraries.implementSource("account.isPremium") { _, _, update in update(.bool(false)); return {} }
        libraries.implementAction("dateSelector.pickDay") { [weak self] args, call in
            guard let self, args.count == 3, self.calendar == nil else { call.reply(); return }
            let event = args[0].text
            self.dayPicked = { call.send(event, [.int(Self.seconds($0))]) }
            self.calendar = (args[2].asDouble.map { Date(timeIntervalSince1970: $0) } ?? self.now(), args[1].text)
            self.onChange?()
            call.reply()
        }
        libraries.implementAction("ui.done") { [weak self] args, call in self?.finish(args.first ?? .null); call.reply() }
        for name in ["ui.shake", "ui.shakeWhole"] {
            libraries.implementAction(name) { [weak self] args, call in self?.onShake?(args.first?.text ?? ""); call.reply() }
        }
    }

    /// For `app.date_picker` in its "schedule" mode shown as a modal of its own (its `ui` is the modal host's):
    /// `pickDay` opens a calendar and answers with a day.
    public func installSchedule(into libraries: LoomLibraries, online: Bool, premium: Bool, pickDay: @escaping (Date, @escaping (Date) -> Void) -> Void) {
        libraries.implement("dateSelector.moment") { [self] args in args.first?.asDouble.map { moment(Date(timeIntervalSince1970: $0)) } ?? .null }
        libraries.implement("dateSelector.now") { [self] _ in .double(now().timeIntervalSince1970) }
        libraries.implement("dateSelector.doneTitle") { _ in .null }
        libraries.implementSource("dateSelector.sendWhenOnline") { _, _, update in update(.bool(online)); return {} }
        libraries.implementSource("account.isPremium") { _, _, update in update(.bool(premium)); return {} }
        libraries.implementAction("dateSelector.pickDay") { args, call in
            let event = args.first?.text ?? ""
            pickDay(args.count > 2 ? args[2].asDouble.map { Date(timeIntervalSince1970: $0) } ?? Date() : Date()) { call.send(event, [.int(Self.seconds($0))]) }
            call.reply()
        }
    }

    /// `calendar.picker` as a modal: its state for a day.
    public func calendarState(for day: Date, scale: Double) -> [String: Value] {
        let gregorian = Calendar(identifier: .gregorian), month = gregorian.dateInterval(of: .month, for: day)?.start ?? day
        return ["month": .int(Self.seconds(month)), "selectedDay": .int(Self.seconds(gregorian.startOfDay(for: day))), "chosenDay": .null,
                "height": .double(300), "backingScale": .double(scale), "autoclose": .bool(true), "finished": .bool(false), "transitionDirection": .string("")]
    }

    public func installMonths(into libraries: LoomLibraries) {
        libraries.implement("calendarPicker.month") { [self] args in args.first?.asDouble.map { month(Date(timeIntervalSince1970: $0)) } ?? .null }
        libraries.implement("calendarPicker.changeYear") { _ in .null }
    }

    /// For `calendar.picker`, whose `ui.done` gives the day.
    public func installCalendar(into libraries: LoomLibraries) {
        libraries.implement("calendarPicker.month") { [weak self] args in
            guard let seconds = args.first?.asDouble else { return .null }
            return self?.month(Date(timeIntervalSince1970: seconds)) ?? .null
        }
        // Years are not offered for future dates.
        libraries.implement("calendarPicker.changeYear") { _ in .null }
        libraries.implementAction("ui.done") { [weak self] args, call in
            call.reply()
            guard let self, let seconds = args.first?.asDouble else { return }
            let picked = self.dayPicked
            self.closeCalendar()
            picked?(Date(timeIntervalSince1970: seconds))
        }
    }
}
