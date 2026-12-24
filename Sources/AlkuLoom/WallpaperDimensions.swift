import Foundation

/// The shape wallpapers are previewed in: the monitor's, not a phone's portrait (AlkuGram for macOS, WallpaperDimensions.swift).
enum WallpaperDimensions {
    /// Before the window tells its size.
    static let usualChat = CGSize(width: 700, height: 500)

    /// The monitor's shape with a long side of 1920; upright on an upright monitor.
    static func screen(_ screen: CGSize?) -> CGSize {
        let long = 1920.0
        guard let screen, screen.width > 0, screen.height > 0 else { return CGSize(width: long, height: 1200) }
        let aspect = min(max(Double(screen.width / screen.height), 0.5), 2.4)
        return aspect >= 1 ? CGSize(width: long, height: (long / aspect).rounded()) : CGSize(width: (long * aspect).rounded(), height: long)
    }

    /// WallpaperPreviewLoomLibrary.defaultModalSize: the monitor's shape fitted into the chat's place, or, for a photo that is
    /// wider than the monitor and is kept whole (`picture`), the photo's own.
    static func preview(chat: CGSize, window: CGSize, screen size: CGSize?, picture: CGSize? = nil) -> CGSize {
        let shape = screen(size), height = max(200, chat.height)
        if let picture, picture.height > 0, picture.width * shape.height > picture.height * shape.width {
            return CGSize(width: min(max(chat.width, window.width - 100), (picture.width * height / picture.height).rounded(.down)), height: height)
        }
        let scale = min(max(chat.width, 280) / shape.width, height / shape.height)
        return CGSize(width: (shape.width * scale).rounded(), height: (shape.height * scale).rounded())
    }
}
