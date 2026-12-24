import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation

/// Puts on the skin picked in Settings ▸ Appearance, or the one `--skin <id or folder>` names, before anything is drawn.
func wearSkin() {
    let asked = option("--skin")
    let settings = demo ? LocalSettings(url: URL(fileURLWithPath: directory).appendingPathComponent("settings.json")) : LocalSettings.shared
    guard let id = asked ?? settings.string(SkinStore.settingsKey), id != Skin.builtInID else { return }
    // The run before crashed right after its start: whatever it was, the skin must not be what keeps the user out.
    if asked == nil, !demo, CrashRecovery.isMarked(AccountsDirectory.defaultRoot().standardizedFileURL.deletingLastPathComponent()) {
        settings.set(SkinStore.settingsKey, nil)
        print("alkugram: the run before crashed, so the skin \(id) is off")
        return
    }
    do {
        let store = SkinStore(settings)
        let skin = try id.contains("/") ? store.skin(at: URL(fileURLWithPath: id, isDirectory: true)) : store.skin(id)
        Skin.current = skin
        PaletteSkin.current = skin.colors
        if let family = skin.fontFamily { setenv("LOOM_TEXT_FONT", family, 0) }
        print("alkugram: skin \(skin.id) \(skin.version)")
    } catch { FileHandle.standardError.write(Data("alkugram: skin \(id): \(error)\n".utf8)) }
}
