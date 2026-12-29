import Foundation
import PlatformServices

/// The size that wallpapers are cropped to and previewed at: the main screen's shape, 1920 on its long side.
public var WallpaperDimensions: NSSize { wallpaperDimensions(screen: Platform.current.screens.main?.frame.size) }

func wallpaperDimensions(screen: CGSize?) -> NSSize {
    let longSide: CGFloat = 1920
    guard let screen, screen.width > 0, screen.height > 0 else { return NSMakeSize(longSide, 1200) }
    let aspect = min(max(screen.width / screen.height, 0.5), 2.4)
    return aspect >= 1 ? NSMakeSize(longSide, (longSide / aspect).rounded()) : NSMakeSize((longSide * aspect).rounded(), longSide)
}
