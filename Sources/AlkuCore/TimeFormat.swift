import Foundation

/// AlkuGram's display settings that the history and the chat list read, from `~/.config/AlkuGram/settings.json`
/// (the Mac keeps them in AlkuGramSettingsStore): `showSeconds` (the Mac's showSecondsInTime) and `showViewsGain`.
/// Both default to on, as on the Mac.
public struct DisplaySettings: Equatable {
    public var showSeconds: Bool
    public var showViewsGain: Bool

    public init(showSeconds: Bool = true, showViewsGain: Bool = true) {
        self.showSeconds = showSeconds
        self.showViewsGain = showViewsGain
    }

    public static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/AlkuGram/settings.json")
    }

    /// The settings in a settings.json object; missing keys keep their defaults.
    public static func parse(_ data: Data?) -> DisplaySettings {
        var settings = DisplaySettings()
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return settings }
        if let value = object["showSeconds"] as? Bool { settings.showSeconds = value }
        if let value = object["showViewsGain"] as? Bool { settings.showViewsGain = value }
        return settings
    }

    private static var cached: (stamp: Date?, settings: DisplaySettings)?
    /// Set by the app to read the switches from its settings store (the settings pages' keys), so the pages and the
    /// chat agree on one file, demo mode's included.
    public static var provider: (() -> DisplaySettings)?

    /// The current settings, read again when the file changes (a settings page may write it while the app runs).
    public static var current: DisplaySettings {
        if let provider { return provider() }
        let url = fileURL
        let stamp = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if let cached, cached.stamp == stamp { return cached.settings }
        let settings = parse(stamp == nil ? nil : try? Data(contentsOf: url))
        cached = (stamp, settings)
        return settings
    }
}

/// Times as the Mac formats them: bubbles with the system's `jms` template when AlkuGram shows seconds
/// (alkuGramChatTimeWithSecondsFormatter) or its short time style (DateSelectorUtil.chatDateFormatter), the chat list
/// with the short time style. 12 or 24 hours follow the desktop's clock setting (GNOME's clock-format) where there is one,
/// else the system locale: on Linux LC_ALL, LC_TIME, then LANG.
public enum TimeFormat {
    /// The locale times follow: `ru_RU.UTF-8` → ru_RU; C or POSIX → en_US_POSIX (24 hours).
    public static func systemLocale(environment: [String: String] = ProcessInfo.processInfo.environment) -> Locale {
        for key in ["LC_ALL", "LC_TIME", "LANG"] {
            guard let value = environment[key], !value.isEmpty else { continue }
            let name = String(value.split(separator: ".").first ?? "").split(separator: "@").first.map(String.init) ?? ""
            if name == "C" || name == "POSIX" { return Locale(identifier: "en_US_POSIX") }
            if !name.isEmpty { return Locale(identifier: name) }
        }
        return Locale(identifier: "en_US_POSIX")
    }

    public static var locale: Locale { hoursOf(system) }
    private static let system = systemLocale()

    /// The desktop's own choice of 12 or 24 hours (nil: it says nothing, the locale decides).
    public static var twentyFourHours: Bool?

    /// `clock-format` of GNOME's org.gnome.desktop.interface: "12h" or "24h".
    public static func take(clockFormat: String?) {
        twentyFourHours = clockFormat == "24h" ? true : clockFormat == "12h" ? false : nil
    }

    /// A language's locale with the hours of the desktop's clock, for dates that are written in the app's language.
    public static func hoursOf(_ locale: Locale) -> Locale {
        guard let hours = twentyFourHours, hours == uses12Hours(locale) else { return locale }
        // "C" has no day periods of its own to write.
        let name = locale.identifier == "en_US_POSIX" ? "en_US" : locale.identifier
        return Locale(identifier: name + (name.contains("@") ? ";" : "@") + "hours=" + (hours ? "h23" : "h12"))
    }
    public static func locale(language: String) -> Locale {
        twentyFourHours == nil ? Locale(identifier: language) : hoursOf(Locale(identifier: language))
    }

    /// True when the locale writes times with a day period (AM/PM).
    public static func uses12Hours(_ locale: Locale) -> Bool {
        (DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale) ?? "H").contains("a")
    }

    private static var formatters: [String: DateFormatter] = [:]

    static func formatter(seconds: Bool, locale: Locale, timeZone: TimeZone) -> DateFormatter {
        let key = "\(locale.identifier)|\(seconds)|\(timeZone.identifier)"
        if let formatter = formatters[key] { return formatter }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        // "jms" / "jm": hours as the locale writes them (h a or HH), minutes, and seconds when asked.
        let pattern = DateFormatter.dateFormat(fromTemplate: seconds ? "jms" : "jm", options: 0, locale: locale)
            ?? (seconds ? "HH:mm:ss" : "HH:mm")
        formatter.dateFormat = pattern
        formatters[key] = formatter
        return formatter
    }

    /// A time of day: "10:29:42 AM", "10:29 AM", "22:29:42", as the locale and `seconds` ask.
    public static func time(_ date: Date, seconds: Bool, locale: Locale = TimeFormat.locale, timeZone: TimeZone = .current) -> String {
        // ICU puts a narrow no-break space before the day period; the Mac's text shows it as a space.
        formatter(seconds: seconds, locale: locale, timeZone: timeZone).string(from: date)
            .replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    /// The server's clock less this computer's (ServerClock).
    nonisolated(unsafe) public static var serverDifference = 0.0

    /// A message bubble's time, by this computer's clock: with seconds when AlkuGram's setting says so.
    public static func messageTime(_ timestamp: Int, settings: DisplaySettings = .current, locale: Locale = TimeFormat.locale) -> String {
        time(Date(timeIntervalSince1970: TimeInterval(timestamp) - serverDifference), seconds: settings.showSeconds, locale: locale)
    }

    /// The chat list's time for today: the short time style, never seconds.
    public static func listTime(_ timestamp: Int, locale: Locale = TimeFormat.locale) -> String {
        time(Date(timeIntervalSince1970: TimeInterval(timestamp)), seconds: false, locale: locale)
    }

    /// stringForRelativeTimestamp: "today at 10:29", else the whole date with seconds. `today` has the time's place, %@.
    public static func relative(_ timestamp: Int, now: Date = Date(), today: String, locale: Locale = TimeFormat.locale, timeZone: TimeZone = .current) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let clock = { (seconds: Bool) in time(date, seconds: seconds, locale: locale, timeZone: timeZone) }
        if calendar.isDate(date, inSameDayAs: now) { return today.replacingOccurrences(of: "%@", with: clock(false)) }
        let day = DateFormatter()
        day.locale = locale
        day.timeZone = timeZone
        day.dateStyle = .medium
        day.timeStyle = .none
        return day.string(from: date) + ", " + clock(true)
    }
}
