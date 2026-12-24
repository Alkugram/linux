import AlkuTheme
import Foundation

/// How the window looks, as Settings ▸ Appearance keeps it on this device: the theme by day and by night, the accents picked
/// for each theme, bubbles or a plain list, the text size and font, and when the night theme comes.
public final class AppearanceSettings {
    let settings: LocalSettings
    public init(_ settings: LocalSettings) { self.settings = settings }

    public var bubbled: Bool {
        get { settings.bool("appearance.bubbles") }
        set { settings.set("appearance.bubbles", newValue) }
    }
    public var fontSize: Double {
        get { min(18, max(11, settings.number("appearance.fontSize") ?? 13)) }
        set { settings.set("appearance.fontSize", newValue) }
    }
    /// Pictures are grey in the monochrome themes.
    public var greysContent: Bool {
        get { settings.bool("appearance.greysContent") }
        set { settings.set("appearance.greysContent", newValue) }
    }

    /// The fonts there is a family for on every Linux desktop (fontconfig's own names); the Mac's others are Apple's.
    public static let families = ["system", "serif", "monospaced"]
    public var family: String {
        get { settings.string("appearance.fontFamily").flatMap { Self.families.contains($0) ? $0 : nil } ?? "system" }
        set { settings.set("appearance.fontFamily", newValue == "system" ? nil : newValue) }
    }
    /// Pango's name of the family; nil for Loom's own.
    public static func pangoFamily(_ family: String) -> String? { ["serif": "Serif", "monospaced": "Monospace"][family] }

    /// Loom takes its text family from the environment once, before the first text is drawn.
    public func applyFamilyAtStart() {
        if let name = Self.pangoFamily(family) { setenv("LOOM_TEXT_FONT", name, 0) }
    }

    /// Puts the switches that drawing reads in place.
    public func apply() {
        ChatFont.size = fontSize
        Palette.greysContent = greysContent
    }

    // MARK: Themes

    /// The themes this client has palettes for, in the Mac's order (AppearanceViewController's local themes).
    public static let themes = ["dayClassic", "day", "nightAccent", "monochrome", "monochromeDark"]
    /// The Mac's defaults (ThemePaletteSettings.defaultTheme): Classic by day, Night Accent by night.
    public static let firstLight = "dayClassic"
    public var light: String { settings.string("theme.light") ?? Self.firstLight }
    public var dark: String { settings.string("theme.dark") ?? "nightAccent" }

    /// Keeps a theme as the one shown and as the day's or the night's.
    public func keep(_ theme: String) {
        settings.set("theme", theme)
        guard let palette = base(theme) else { return }
        settings.set(palette.isDark ? "theme.dark" : "theme.light", theme)
        // DefaultTheme.paired: a monochrome theme brings the other one of its pair, and a coloured theme ends both.
        func isMonochrome(_ id: String) -> Bool { id == "monochrome" || id == "monochromeDark" }
        let other = palette.isDark ? light : dark
        guard isMonochrome(theme) || isMonochrome(other) else { return }
        let partner = isMonochrome(theme) ? (palette.isDark ? "monochrome" : "monochromeDark") : palette.isDark ? Self.firstLight : "nightAccent"
        settings.set(palette.isDark ? "theme.light" : "theme.dark", partner)
        // updateThemeInteractivetly: the night theme goes with them.
        if isMonochrome(theme) { nightTheme = "monochromeDark" } else if isMonochrome(nightTheme) { nightTheme = "nightAccent" }
    }

    public func accent(_ theme: String) -> PaletteAccent? {
        guard let stored = settings.value("theme.accent." + theme) as? [String], let color = stored.first.flatMap(RGBA.init) else { return nil }
        return PaletteAccent(color, stored.dropFirst().compactMap(RGBA.init))
    }

    public func setAccent(_ accent: PaletteAccent?, for theme: String) {
        settings.set("theme.accent." + theme, accent.map { [$0.color.rgbHex] + $0.messages.map(\.rgbHex) })
    }

    /// A theme's palette with its accent.
    public func colors(_ theme: String) -> Palette? {
        guard let palette = base(theme) else { return nil }
        return accent(theme).map(palette.withAccent) ?? palette
    }

    /// The palette the window is drawn with: `colors`, and without bubbles when they are off.
    public func palette(_ theme: String) -> Palette? {
        colors(theme).map { bubbled ? $0 : $0.withoutBubbles }
    }

    // MARK: The night theme

    public enum Schedule: Equatable {
        case off, system
        /// Hours of the day, 0–23.
        case hours(from: Int, to: Int)
        case sunrise(latitude: Double, longitude: Double, place: String?)
    }

    public var schedule: Schedule {
        get {
            switch settings.string("autonight.mode") {
            case "system": return .system
            case "hours": return .hours(from: Int(settings.number("autonight.from") ?? 22), to: Int(settings.number("autonight.to") ?? 9))
            case "sunrise": return .sunrise(latitude: settings.number("autonight.latitude") ?? 0, longitude: settings.number("autonight.longitude") ?? 0, place: settings.string("autonight.place"))
            case "off": return .off
            // The Mac's default follows the system; a theme picked here before that was this app's default stays.
            default: return settings.string("theme") == nil ? .system : .off
            }
        }
        set {
            switch newValue {
            case .off: settings.set("autonight.mode", "off")
            case .system: settings.set("autonight.mode", "system")
            case let .hours(from, to):
                settings.set("autonight.from", from); settings.set("autonight.to", to)
                settings.set("autonight.mode", "hours")
            case let .sunrise(latitude, longitude, place):
                settings.set("autonight.latitude", latitude); settings.set("autonight.longitude", longitude); settings.set("autonight.place", place)
                settings.set("autonight.mode", "sunrise")
            }
        }
    }

    public var nightTheme: String {
        get { settings.string("autonight.theme") ?? "nightAccent" }
        set { settings.set("autonight.theme", newValue) }
    }

    /// Whether it is night by the schedule; nil when there is none (or no place for the sun yet).
    public func isNight(at date: Date = Date(), calendar: Calendar = .current, system: () -> Bool) -> Bool? {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        let now = (parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0)
        func between(_ from: Int, _ to: Int) -> Bool { to > from ? now >= from && now < to : to < from && (now >= from || now < to) }
        switch schedule {
        case .off: return nil
        case .system: return system()
        case let .hours(from, to): return between(from * 3600, to * 3600)
        case let .sunrise(latitude, longitude, _):
            guard latitude != 0 || longitude != 0 else { return nil }
            guard let sun = Sun.times(date, latitude: latitude, longitude: longitude, calendar: calendar) else { return false }
            func second(_ d: Date) -> Int { let p = calendar.dateComponents([.hour, .minute, .second], from: d); return (p.hour ?? 0) * 3600 + (p.minute ?? 0) * 60 + (p.second ?? 0) }
            return between(second(sun.sunset), second(sun.sunrise))
        }
    }

    /// The theme the schedule wants now; nil leaves the picked one.
    public func scheduledTheme(at date: Date = Date(), calendar: Calendar = .current, system: () -> Bool) -> String? {
        isNight(at: date, calendar: calendar, system: system).map { $0 ? nightTheme : light }
    }
}

/// Sunrise and sunset (the sunrise equation; good to a minute or two away from the poles).
enum Sun {
    static func times(_ date: Date, latitude: Double, longitude: Double, calendar: Calendar) -> (sunrise: Date, sunset: Date)? {
        let noon = calendar.startOfDay(for: date).addingTimeInterval(43200)
        let julian = noon.timeIntervalSince1970 / 86400 + 2_440_587.5
        let day = (julian - 2_451_545 + longitude / 360).rounded() - longitude / 360
        let rad = Double.pi / 180
        let m = (357.5291 + 0.98560028 * day).truncatingRemainder(dividingBy: 360)
        let center = 1.9148 * sin(m * rad) + 0.02 * sin(2 * m * rad) + 0.0003 * sin(3 * m * rad)
        let l = (m + center + 180 + 102.9372).truncatingRemainder(dividingBy: 360)
        let transit = 2_451_545 + day + 0.0053 * sin(m * rad) - 0.0069 * sin(2 * l * rad)
        let declination = asin(sin(l * rad) * sin(23.44 * rad))
        let angle = (sin(-0.833 * rad) - sin(latitude * rad) * sin(declination)) / (cos(latitude * rad) * cos(declination))
        guard abs(angle) <= 1 else { return nil }
        let half = acos(angle) / (2 * .pi)
        func at(_ j: Double) -> Date { Date(timeIntervalSince1970: (j - 2_440_587.5) * 86400) }
        return (at(transit - half), at(transit + half))
    }

    /// The place of the system's time zone (tzdata's zone table): its main city. Nothing asks the network where you are.
    static func place(zone: String = TimeZone.current.identifier, tables: [String] = ["/usr/share/zoneinfo/zone1970.tab", "/usr/share/zoneinfo/zone.tab"]) -> (latitude: Double, longitude: Double, name: String)? {
        for table in tables {
            guard let text = try? String(contentsOfFile: table, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") where !line.hasPrefix("#") {
                let fields = line.split(separator: "\t")
                guard fields.count > 2, fields[2] == zone, let (latitude, longitude) = coordinates(String(fields[1])) else { continue }
                return (latitude, longitude, (zone.split(separator: "/").last ?? "").replacingOccurrences(of: "_", with: " "))
            }
        }
        return nil
    }

    /// ISO 6709: ±DDMM±DDDMM or ±DDMMSS±DDDMMSS.
    static func coordinates(_ text: String) -> (Double, Double)? {
        guard let split = text.dropFirst().firstIndex(where: { $0 == "+" || $0 == "-" }) else { return nil }
        func degrees(_ part: Substring, _ width: Int) -> Double? {
            let digits = part.dropFirst()
            guard digits.count >= width + 2, let d = Double(digits.prefix(width)), let m = Double(digits.dropFirst(width).prefix(2)) else { return nil }
            let value = d + m / 60 + (Double(digits.dropFirst(width + 2)) ?? 0) / 3600
            return part.first == "-" ? -value : value
        }
        guard let latitude = degrees(text[..<split], 2), let longitude = degrees(text[split...], 3) else { return nil }
        return (latitude, longitude)
    }
}
