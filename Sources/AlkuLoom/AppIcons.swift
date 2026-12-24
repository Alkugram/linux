import Foundation

/// The app's own icons (branch mac4-desktop): AlkuGram for macOS's app icon as the hicolor theme's
/// org.alkugram.AlkuGram (scripts/linux/export-app-icon.py), shipped with the app so its windows show it before
/// scripts/linux/install-local.sh has put it into ~/.local/share/icons.
public enum AppIcons {
    /// The folder to add to the icon theme's search path (it holds `hicolor/<N>x<N>/apps/org.alkugram.AlkuGram.png`).
    public static var searchPath: String? {
        Bundle.module.resourceURL.map { $0.appendingPathComponent("Linux/icons").path }
            .flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
    }
}
