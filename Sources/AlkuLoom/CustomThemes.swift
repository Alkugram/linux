import AlkuTheme
import Foundation
import LoomCore
import LoomUI

/// The user's own themes. The Mac keeps them in the cloud; TDLib has no requests for that, so here they are `.palette` files
/// (the Mac's format) beside the settings, and are shared by exporting one. A theme that was changed is a new file with a new
/// id: nothing drawn from the old one is shown by mistake.
public struct CustomThemes {
    public struct Theme { public var id: String, palette: Palette }
    public static let prefix = "own:"
    let folder: URL

    init(_ settings: LocalSettings) { folder = settings.url.deletingLastPathComponent().appendingPathComponent("themes", isDirectory: true) }

    private func url(_ id: String) -> URL? {
        let name = String(id.dropFirst(Self.prefix.count))
        guard id.hasPrefix(Self.prefix), UUID(uuidString: name) != nil else { return nil }
        return folder.appendingPathComponent(name + ".palette")
    }

    /// The oldest first.
    public var all: [Theme] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return files.filter { $0.pathExtension == "palette" }.sorted { (date($0), $0.path) < (date($1), $1.path) }.compactMap { file in
            let id = Self.prefix + file.deletingPathExtension().lastPathComponent
            return palette(id).map { Theme(id: id, palette: $0) }
        }
    }

    public func palette(_ id: String) -> Palette? { url(id).flatMap { Self.read($0.path) } }

    /// A palette file, no larger than one can be.
    static func read(_ path: String) -> Palette? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue, size <= 1 << 20,
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return Palette(exported: text)
    }

    func add(_ palette: Palette) throws -> String {
        let id = Self.prefix + UUID().uuidString
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try palette.exported.write(to: url(id)!, atomically: true, encoding: .utf8)
        return id
    }

    func remove(_ id: String) { if let url = url(id) { try? FileManager.default.removeItem(at: url) } }
}

extension AppearanceSettings {
    public var custom: CustomThemes { CustomThemes(settings) }

    /// A theme's palette as it comes: the app's own or the user's.
    public func base(_ theme: String) -> Palette? { theme.hasPrefix(CustomThemes.prefix) ? custom.palette(theme) : Palette.builtIn(theme) }

    /// Wherever `old` was picked `new` is now; without one, the app's own of that kind.
    func replace(_ old: String, with new: String?) {
        let dark = base(old)?.isDark ?? false
        for (key, plain) in [("theme", dark ? "nightAccent" : Self.firstLight), ("theme.light", Self.firstLight), ("theme.dark", "nightAccent"), ("autonight.theme", "nightAccent")] where settings.string(key) == old {
            settings.set(key, new ?? plain)
        }
    }
}

/// New Theme and Edit Theme over the Mac's documents.
extension SettingsLibrary {
    struct ThemeDraft {
        let id: String
        var palette: Palette
        var revision = 0
    }

    func openNewTheme() {
        guard let palette = appearance.colors(themeName).map({ withWallpaper($0, of: themeName) }), let modals else { return }
        func component(_ value: Double) -> Value { .int(Int((value * 255).rounded())) }
        func color(_ c: RGBA, _ more: LoomRecord = [:]) -> Value {
            var record = more
            record["r"] = component(c.r); record["g"] = component(c.g); record["b"] = component(c.b)
            return .record(record)
        }
        modals.open("settings.newtheme", libraries: ["newTheme"], implement: { libraries in
            libraries.implementSource("newTheme.suggestedName") { _, _, emit in
                emit(.record(["adjective": .string(ThemeNames.adjectives.randomElement() ?? ""), "accent": color(palette.accent),
                              "colors": .list(ThemeNames.colors.map { color(RGBA(hex: $0.color), ["name": .string($0.name)]) })]))
                return {}
            }
            libraries.implementSource("newTheme.create") { [weak self] args, _, emit in
                guard let self, let name = args.first?.asString, !name.isEmpty else { emit(.string("idle")); return {} }
                do {
                    let id = try self.appearance.custom.add(palette.named(name))
                    self.moveWallpaper(from: self.themeName, to: id, keepsOld: true)
                    emit(.string("created"))
                    DispatchQueue.main.async { self.show(theme: id) }
                } catch {
                    FileHandle.standardError.write(Data("alkugram: new theme: \(error)\n".utf8))
                    emit(.string("failed"))
                }
                return {}
            }
            self.action(libraries, "newTheme.export") { [weak self] args in
                if let name = args.first?.asString { self?.export(palette.named(name)) }
            }
        }) { _ in }
    }

    /// Asks where to put a palette file.
    func export(_ palette: Palette) {
        let name = palette.name.replacingOccurrences(of: "/", with: "-") + ".palette"
        guard let pickSaveFile else { return }
        pickSaveFile(name) { [weak self] path in
            guard let path else { return }
            do { try palette.exported.write(toFile: path, atomically: true, encoding: .utf8) } catch { self?.modals?.info(text: error.localizedDescription) }
        }
    }

    func openEditTheme(_ id: String) {
        guard let palette = appearance.custom.palette(id), let modals else { return }
        themeDraft = ThemeDraft(id: id, palette: palette)
        var emit: ((Value) -> Void)?
        func state() -> Value {
            guard let draft = themeDraft else { return .record(["ready": .bool(false)]) }
            return .record(["ready": .bool(true), "title": .string(palette.name), "slug": .string(""), "linkPrefix": .string(""), "hasFile": .bool(true),
                            "revision": .int(draft.revision), "dark": .bool(draft.palette.isDark), "backdrop": .string(draft.palette["chatBackground"].hex)])
        }
        modals.open("appearance.edittheme", libraries: ["editTheme"], implement: { libraries in
            libraries.implementSource("editTheme.state") { _, _, update in
                emit = update
                update(state())
                return { emit = nil }
            }
            libraries.implementSource("editTheme.preparePreview") { args, _, update in update(.bool(args.first?.isNull == false)); return {} }
            libraries.implementSource("editTheme.checkSlug") { _, _, update in update(.null); return {} }
            libraries.implementAction("editTheme.choosePalette") { [weak self] args, call in
                defer { call.reply() }
                let event = args.first?.asString ?? ""
                guard let self, let pickPalette = self.pickPalette else { return call.send(event, [.string("cancelled")]) }
                pickPalette { path in
                    guard let path else { return call.send(event, [.string("cancelled")]) }
                    guard let read = CustomThemes.read(path), self.themeDraft != nil else { return call.send(event, [.string("generic")]) }
                    self.themeDraft?.palette = read
                    self.themeDraft?.revision += 1
                    emit?(state())
                    call.send(event, [.string("applied")])
                }
            }
            libraries.implementAction("editTheme.save") { [weak self] args, call in
                defer { call.reply() }
                guard let self, args.count > 1, let event = args[0].asString, let draft = self.themeDraft else { return }
                call.send(event, [.string(self.saveTheme(draft, name: args[1].text) ? "saved" : "generic")])
            }
        }) { [weak self] _ in self?.themeDraft = nil }
    }

    func saveTheme(_ draft: ThemeDraft, name: String) -> Bool {
        guard let id = try? appearance.custom.add(draft.palette.named(name)) else { return false }
        moveWallpaper(from: draft.id, to: id, keepsOld: false)
        let shown = themeName == draft.id
        appearance.replace(draft.id, with: id)
        appearance.custom.remove(draft.id)
        if shown { show(theme: id) } else { publish(["appearance.state", "autoNight.themes"]) }
        return true
    }

    func removeTheme(_ id: String) {
        let shown = themeName == id
        forgetWallpaper(id)
        appearance.replace(id, with: nil)
        appearance.custom.remove(id)
        if shown { show(theme: settings.string("theme") ?? AppearanceSettings.firstLight) } else { publish(["appearance.state", "autoNight.themes"]) }
    }

    /// The user's themes as the page's cloud themes.
    func customThemeRecords() -> [Value] {
        appearance.custom.all.map { .record(["id": .string($0.id), "title": .string($0.palette.name), "creator": .bool(true), "cached": .bool(true), "hasFile": .bool(true),
                                             "image": .string("theme:" + $0.id), "dark": .bool($0.palette.isDark)]) }
    }
}
