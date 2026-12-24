import AlkuTheme
import Foundation

/// What AI tools may change of the settings once the user agreed (docs/mcp.md), with everything the pages do after a change.
extension SettingsLibrary {
    /// Keys and their new values; NSNull takes one back to its default.
    public func apply(_ values: [String: Any]) {
        for (key, value) in values { settings.set(key, value is NSNull ? nil : value) }
        let keys = values.keys
        if keys.contains(where: { $0.hasPrefix("power.") }) { powerChanged() }
        for (name, key) in Self.generalKeys where values[key] != nil { onGeneral?(name) }
        if keys.contains(where: { $0.hasPrefix("storage.") }) { enforceStorage() }
        setNeedsUpdate()
    }

    /// `theme`, `mode` (day, night, system), `font_size`, `bubbles`, `accent`, `accent_color` with `bubble_colors`, `night_from` with
    /// `night_to`, `night_theme`: only what is there changes. False: nothing was done, a value doesn't fit.
    public func apply(look fields: [String: Any]) -> Bool {
        let theme = fields["theme"] as? String, mode = fields["mode"] as? String, night = fields["night_theme"] as? String
        guard theme.map({ appearance.base($0) != nil }) ?? true, night.map({ appearance.base($0)?.isDark == true }) ?? true else { return false }
        let shown = theme ?? (mode == "day" ? appearance.light : mode == "night" ? appearance.dark : themeName)
        var accent: PaletteAccent??
        if let index = fields["accent"] as? Int {
            let list = Palette.accents(shown)
            guard list.indices.contains(index) else { return false }
            // The first is the theme's own.
            accent = .some(index == 0 ? nil : list[index])
        } else if let color = (fields["accent_color"] as? String).flatMap(RGBA.init) {
            accent = .some(PaletteAccent(color, (fields["bubble_colors"] as? [String] ?? []).compactMap(RGBA.init)))
        }
        if let night { appearance.nightTheme = night }
        if theme != nil || mode == "day" || mode == "night" {
            appearance.schedule = .off
            appearance.keep(shown)
            themeName = shown
        }
        if mode == "system" { appearance.schedule = .system }
        if let from = fields["night_from"] as? Int, let to = fields["night_to"] as? Int { appearance.schedule = .hours(from: from, to: to) }
        if let size = fields["font_size"] as? Int { appearance.fontSize = Double(size) }
        if let bubbles = fields["bubbles"] as? Bool { appearance.bubbled = bubbles }
        if let accent { appearance.setAccent(accent, for: shown) }
        redraw()
        followSchedule()
        return true
    }
}
