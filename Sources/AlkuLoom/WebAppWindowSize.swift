import Foundation

/// The two sizes of a mini app's window (Mac: WebappBrowser.setBrowserSize): a phone's, and a desktop browser's.
public enum WebAppWindowSize {
    /// The size chosen last, as the Mac keeps it.
    public static let key = "alkugram.browserWindowLarge"
    public static let compact = CGSize(width: 400, height: 660)

    /// Up to 1280 × 900, within 85 % of the monitor's width and 90 % of its height; without a monitor, the most.
    public static func large(screen: CGSize) -> CGSize {
        guard screen.width > 0, screen.height > 0 else { return CGSize(width: 1280, height: 900) }
        return CGSize(width: max(compact.width, min(1280, (screen.width * 0.85).rounded(.down))),
                      height: max(400, min(900, (screen.height * 0.9).rounded(.down))))
    }
}
