import Foundation

/// One event as an iCalendar file (RFC 5545), for the desktop's calendar to open.
public enum CalendarFile {
    public static func event(at time: Int, title: String, now: Date = Date()) -> String {
        func stamp(_ date: Date) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            return formatter.string(from: date)
        }
        let start = Date(timeIntervalSince1970: TimeInterval(time))
        var name = title
        for (mark, safe) in [("\\", "\\\\"), (";", "\\;"), (",", "\\,"), ("\n", "\\n")] { name = name.replacingOccurrences(of: mark, with: safe) }
        return ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//AlkuGram//Linux//EN", "BEGIN:VEVENT", "UID:\(UUID().uuidString)", "DTSTAMP:\(stamp(now))",
                "DTSTART:\(stamp(start))", "DTEND:\(stamp(start.addingTimeInterval(3600)))", "SUMMARY:\(name)", "END:VEVENT", "END:VCALENDAR", ""].joined(separator: "\r\n")
    }
}
