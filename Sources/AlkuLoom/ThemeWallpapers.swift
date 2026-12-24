import AlkuCore
import AlkuTheme
import Foundation
import TDClient

/// Which wallpaper each theme shows. The Mac keeps one for every theme (ThemePaletteSettings.wallpapers) and starts with the
/// palette's own: the stock pattern for Classic, the plain list colour for all others. TDLib knows one for light and one for
/// dark themes only, so what was chosen for a theme is kept in this device's settings, and TDLib is asked as well.
///
/// "wallpaper.themes": theme id → {"kind": "plain" | "stock" | "photo" (path, blurred) | "cloud" (id, name, type)}.
extension SettingsLibrary {
    typealias WallpaperRecord = [String: Any]
    static let themeWallpapersKey = "wallpaper.themes"

    private var records: [String: WallpaperRecord]? { settings.value(Self.themeWallpapersKey) as? [String: WallpaperRecord] }

    /// The theme a light or dark question is about: the one shown, or else the one picked for the other time of day.
    func wallpaperTheme(dark: Bool) -> String { dark == palette?.isDark ? themeName : dark ? appearance.dark : appearance.light }

    /// What a theme shows: chosen for it, or before anything was (an older settings file) for all light or dark ones, or the palette's own.
    func wallpaperRecord(_ theme: String) -> WallpaperRecord {
        if let records { return records[theme] ?? stockRecord(theme) }
        return legacyRecord(dark: appearance.base(theme)?.isDark ?? false) ?? stockRecord(theme)
    }

    private func stockRecord(_ theme: String) -> WallpaperRecord {
        let own = appearance.base(theme)?.ownWallpaper ?? "none"
        if own == "builtin" { return ["kind": "stock"] }
        if let color = RGBA(own) { return ["kind": "cloud", "type": ["@type": "backgroundTypeFill", "fill": ["@type": "backgroundFillSolid", "color": Int(Self.rgb(color))] as [String: Any]] as [String: Any]] }
        if let slug = own.components(separatedBy: "/bg/").dropFirst().first?.split(separator: "?").first { return ["kind": "cloud", "name": String(slug)] }
        return ["kind": "plain"]
    }

    private func legacyRecord(dark: Bool) -> WallpaperRecord? {
        let key = "wallpaper." + (dark ? "dark" : "light")
        switch settings.string(key) {
        case "plain": return ["kind": "plain"]
        case "photo": if let path = settings.string(key + ".path") { return ["kind": "photo", "path": path, "blurred": settings.bool(key + ".blurred")] }
        default: break
        }
        return account.store.defaultBackgrounds[dark].map(Self.record)
    }

    static func record(_ background: ChatBackground) -> WallpaperRecord {
        var record: WallpaperRecord = ["kind": "cloud", "id": String(background.id), "type": backgroundType(background)]
        if !background.name.isEmpty { record["name"] = background.name }
        return record
    }

    /// The first choice for one theme leaves the others with what they have shown. To be called before TDLib is asked: its
    /// update with the new wallpaper comes before its answer.
    func keepShownWallpapers() {
        guard records == nil else { return }
        settings.set(Self.themeWallpapersKey, Dictionary(uniqueKeysWithValues: (AppearanceSettings.themes + appearance.custom.all.map(\.id)).compactMap { theme in
            legacyRecord(dark: appearance.base(theme)?.isDark ?? false).map { (theme, $0) }
        }))
    }

    func setWallpaper(_ record: WallpaperRecord, theme: String) {
        keepShownWallpapers()
        var all = records ?? [:]
        let old = all[theme]?["path"] as? String
        all[theme] = record
        settings.set(Self.themeWallpapersKey, all)
        dropPicture(old, in: all)
    }

    /// A theme that was saved anew or made of another shows the same wallpaper.
    func moveWallpaper(from old: String, to new: String, keepsOld: Bool) {
        guard var all = records else { return }
        all[new] = all[old]
        if !keepsOld { all[old] = nil }
        settings.set(Self.themeWallpapersKey, all)
    }

    func forgetWallpaper(_ theme: String) {
        guard var all = records, let old = all.removeValue(forKey: theme) else { return }
        settings.set(Self.themeWallpapersKey, all)
        dropPicture(old["path"] as? String, in: all)
    }

    private func dropPicture(_ path: String?, in all: [String: WallpaperRecord]) {
        guard let path, path.hasPrefix(wallpaperFolder.path + "/"), !all.values.contains(where: { $0["path"] as? String == path }) else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    var wallpaperFolder: URL { settings.url.deletingLastPathComponent().appendingPathComponent("wallpapers") }

    /// The wallpaper of a theme and its file when it is a picture from this device; nil: the stock pattern.
    public func defaultWallpaper(theme: String) -> (background: ChatBackground?, path: String?) {
        let record = wallpaperRecord(theme), colors = appearance.colors(theme)
        let plain = ChatBackground(id: 0, kind: .fill, colors: [Self.rgb(colors?["listBackground"] ?? .white)])
        switch record["kind"] as? String {
        case "stock": return (nil, nil)
        case "photo":
            guard let path = record["path"] as? String, FileManager.default.fileExists(atPath: path) else { return (plain, nil) }
            return (ChatBackground(id: 1, kind: .image(blurred: record["blurred"] as? Bool ?? false)), path)
        case "cloud": return (cloudWallpaper(record, dark: colors?.isDark ?? false) ?? plain, nil)
        default: return (plain, nil)
        }
    }

    /// The cloud wallpaper as it was set: its file comes from TDLib, which is asked for it by name after a restart.
    private func cloudWallpaper(_ record: WallpaperRecord, dark: Bool) -> ChatBackground? {
        let id = (record["id"] as? String).flatMap { Int64($0) } ?? 0, name = record["name"] as? String ?? ""
        var fields: [String: Any] = ["@type": "background", "id": String(id), "name": name]
        if let type = record["type"] { fields["type"] = type }
        if let fill = ChatBackground(TDObject(fields)), fill.kind == .fill { return fill }
        func same(_ raw: TDObject) -> Bool { id != 0 && raw.int("id") == id || !name.isEmpty && raw.string("name") == name }
        if let raw = (wallpapers.found + wallpapers.installed).first(where: same) {
            var fields = raw.fields
            if let type = record["type"] { fields["type"] = type }
            return ChatBackground(TDObject(fields))
        }
        if let kept = account.store.defaultBackgrounds[dark], kept.id == id, id != 0 { return kept }
        if !name.isEmpty, wallpapers.asked.insert(name).inserted {
            account.client.send(TDObject("searchBackground", ["name": name])) { [weak self] result in
                guard let self else { return }
                guard result.type == "background" else { self.wallpapers.asked.remove(name); return }
                self.wallpapers.found.append(result)
                self.onWallpaper?()
            }
        }
        // Its colours until the file is here.
        let colors = ChatBackground.colors(TDObject(record["type"] as? [String: Any] ?? [:]).object("fill"))
        return colors.isEmpty ? nil : ChatBackground(id: 0, kind: .fill, colors: colors)
    }

    /// Draws a theme's wallpaper on its card; nil when it has none, or while the picture is on its way (`onWallpaper` then).
    public func themeWallpaper(_ theme: String, scale: Double) -> Wallpaper? {
        guard wallpaperRecord(theme)["kind"] as? String != "plain", let palette = appearance.colors(theme) else { return nil }
        let shown = defaultWallpaper(theme: theme), path = shown.path ?? shown.background.flatMap { wallpaperPath($0) }
        if let background = shown.background, background.kind != .fill, path == nil { wallpapers.cardWaits = true; return nil }
        let painter = Wallpaper(palette: palette, scale: scale)
        painter.layout = .thumbnail
        painter.set(shown.background, path: path)
        return painter
    }

    /// The palette with the wallpaper it is shown on, for its file (`withUpdatedWallpaper(theme.wallpaper.paletteWallpaper)`).
    func withWallpaper(_ palette: Palette, of theme: String) -> Palette {
        var palette = palette
        let record = wallpaperRecord(theme)
        switch record["kind"] as? String {
        case "stock": palette.ownWallpaper = "builtin"
        case "cloud":
            let shown = defaultWallpaper(theme: theme).background
            if let shown, shown.kind == .fill, shown.colors.count == 1 { palette.ownWallpaper = String(format: "#%06x", shown.colors[0]) }
            else if let name = record["name"] as? String { palette.ownWallpaper = "https://t.me/bg/" + name }
            else { palette.ownWallpaper = "none" }
        default: palette.ownWallpaper = "none"
        }
        return palette
    }
}
