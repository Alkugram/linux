import AlkuTheme
import Foundation
import LoomCore

/// Settings ▸ Appearance ▸ Skin.
extension SettingsLibrary {
    var skins: SkinStore { SkinStore(settings) }
    /// The skin this run is drawn in.
    private var wornSkin: String { Skin.current?.id ?? Skin.builtInID }

    func skinData() -> Value {
        let all = skins.all
        func item(_ id: String, _ title: String, own: Bool) -> Value { .record(["id": .string(id), "title": .string(title), "own": .bool(own)]) }
        return .record(["current": .string(wornSkin), "name": .string(Skin.current?.name ?? "macOS"),
                        "items": .list([item(Skin.builtInID, "macOS", own: false)] + all.map { item($0.id, $0.name, own: !$0.isBundled) })])
    }

    func installSkins(_ libraries: LoomLibraries) {
        source(libraries, "skins.state") { [weak self] _ in self?.skinData() ?? .null }
        action(libraries, "skins.pick") { [weak self] args in
            guard let self, let id = args.first?.asString, id != self.wornSkin, id == Skin.builtInID || (try? self.skins.skin(id)) != nil else { return }
            self.settings.set(SkinStore.settingsKey, id == Skin.builtInID ? nil : id)
            // Every document is compiled with the skin, so the window is made anew.
            self.onRestart?()
        }
        action(libraries, "skins.add") { [weak self] _ in
            self?.pickSkin? { [weak self] path in
                guard let self, let path else { return }
                do {
                    let skin = try self.skins.add(URL(fileURLWithPath: path, isDirectory: true))
                    self.modals?.toast(self.strings("AlkuGram.Linux.Skin.Added", fallback: "Added: %@").replacingOccurrences(of: "%@", with: skin.name))
                } catch {
                    self.modals?.info(text: self.strings("AlkuGram.Linux.Skin.Failed", fallback: "This folder is not a skin AlkuGram can use: %@").replacingOccurrences(of: "%@", with: "\(error)"))
                }
                self.publish(["skins.state"])
            }
        }
        action(libraries, "skins.remove") { [weak self] args in
            guard let self, let id = args.first?.asString, id != self.wornSkin else { return }
            self.skins.remove(id)
            self.publish(["skins.state"])
        }
    }
}
