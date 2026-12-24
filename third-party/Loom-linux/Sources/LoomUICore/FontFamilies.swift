#if canImport(LoomWindows)
import Foundation
import LoomGeometry

enum LoomFontFamilies {
    static func text(_ size: CGFloat) -> String { "Segoe UI" }
    static let monospaced = "Consolas"
    static let serif = "Cambria"
}
#elseif canImport(LoomLinux)
import Foundation
import LoomGeometry

enum LoomFontFamilies {
    private static let environment = ProcessInfo.processInfo.environment
    private static let textFamily = environment["LOOM_TEXT_FONT"] ?? "Inter"
    static func text(_ size: CGFloat) -> String { textFamily }
    static let monospaced = environment["LOOM_MONOSPACED_FONT"] ?? "DejaVu Sans Mono"
    static let serif = environment["LOOM_SERIF_FONT"] ?? "DejaVu Serif"
}
#endif
