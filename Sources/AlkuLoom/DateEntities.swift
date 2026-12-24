import AlkuCore
import Foundation
import TDClient

/// Dates in messages (textEntityTypeDateTime): a point in time each reader sees in their own language and time zone, in
/// the form the sender chose (MessageDateFormatting/DateTimeEntityFormat.swift on the Mac). A date without a form stays
/// as it is written: TDLib asks for that, where the Mac writes its longest form.
public struct DateEntities {
    let strings: Strings
    var timeZone = TimeZone.current
    var locale = TimeFormat.locale

    public init(_ strings: Strings) { self.strings = strings }

    func text(_ time: Int, _ style: TextStyle.DateStyle, now: Int = Int(Date().timeIntervalSince1970)) -> String {
        if style.relative { return relative(time, now: now) }
        let date = Date(timeIntervalSince1970: TimeInterval(time)), parts = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
        var words: [String] = []
        if style.weekday {
            let day = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"][(parts.weekday ?? 1) - 1]
            words.append(strings("Weekday." + (style.date == .short ? "Short" : "") + day))
        }
        switch style.date {
        case .none: break
        case .short: words.append(shortDate(date))
        case .long: words.append(StarsFormat.fill(strings("FormattedDate.LongDate.m\(parts.month ?? 1)"), "\(parts.day ?? 1)", "\(parts.year ?? 0)"))
        }
        let day = words.joined(separator: " ")
        guard style.time != .none else { return day }
        let clock = TimeFormat.time(date, seconds: style.time == .long, locale: locale, timeZone: timeZone)
        return day.isEmpty ? clock : StarsFormat.fill(strings("Time.AtPreciseDate"), day, clock)
    }

    /// stringForFullDate: the menu's first line.
    public func full(_ time: Int) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(time)), parts = calendar.dateComponents([.year, .month, .day], from: date)
        return StarsFormat.fill(strings("Time.PreciseDate_m\(parts.month ?? 1)"), "\(parts.day ?? 1)", "\(parts.year ?? 0)",
                                TimeFormat.time(date, seconds: false, locale: locale, timeZone: timeZone))
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// RelativeDateTimeEntityValue.
    private func relative(_ time: Int, now: Int) -> String {
        let distance = abs(now - time)
        let (unit, seconds) = distance < 60 ? ("Seconds", 1) : distance <= 3600 ? ("Minutes", 60) : distance <= 86_400 ? ("Hours", 3600) : ("Days", 86_400)
        let count = Int((Double(distance) / Double(seconds)).rounded())
        let form = strings.pluralTemplate("FormattedDate." + (now > time ? unit + "Ago" : "In" + unit), count)
        return form.replacingOccurrences(of: "%1$d", with: "\(count)").replacingOccurrences(of: "%d", with: "\(count)")
    }

    /// Day, month and year in two digits each, in the locale's order.
    private func shortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        let form = DateFormatter.dateFormat(fromTemplate: "MdY", options: 0, locale: locale) ?? "M/d/Y"
        let separator = form.contains(".") ? "." : form.contains("/") ? "/" : form.contains("-") ? "-" : "/"
        let spaced = form.contains(". ")
        let monthFirst = (form.firstIndex(of: "M") ?? form.startIndex) < (form.firstIndex(of: "d") ?? form.startIndex)
        formatter.dateFormat = (monthFirst ? ["MM", "dd"] : ["dd", "MM"]).joined(separator: "'\(separator)'") + "'\(separator)'" + (spaced ? "yyyy'.'" : "yy")
        return formatter.string(from: date)
    }
}

extension ChatHistoryLibrary {
    /// How a message's date is written; the ones that count from now are kept to be written again.
    func writtenDate(_ type: TDObject) -> String? {
        guard case let .date(time, style)? = TextStyle(type), style != TextStyle.DateStyle() else { return nil }
        let text = DateEntities(strings).text(time, style)
        if style.relative { relativeDates[time] = text }
        return text
    }

    /// Writes "in 5 minutes" again when it has become "in 4 minutes"; true when something changed.
    @discardableResult
    public func refreshDates(now: Int = Int(Date().timeIntervalSince1970)) -> Bool {
        guard !relativeDates.isEmpty else { return false }
        let dates = DateEntities(strings), style = TextStyle.DateStyle(relative: true)
        guard relativeDates.contains(where: { dates.text($0.key, style, now: now) != $0.value }) else { return false }
        relativeDates = [:]
        setNeedsUpdate()
        return true
    }
}
