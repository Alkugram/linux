import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient

/// The colours an account may take (updateAccentColors, updateProfileAccentColors), as the Mac's PeerNameColors: seven the
/// apps know themselves, the others from the server in one to three tones, per light and dark theme.
public struct AccountColors {
    /// PeerNameColors.defaultSingleColors.
    static let base: [UInt32] = [0xcc5049, 0xd67722, 0x955cdb, 0x40a920, 0x309eba, 0x368ad1, 0xc7508b]
    let store: Store
    public init(_ store: Store) { self.store = store }

    private func find(_ update: String, _ id: Int) -> TDObject? {
        store.latest[update]?.objects("colors").first { $0.int("id") == Int64(id) }
    }
    static func numbers(_ object: TDObject?, _ key: String) -> [UInt32] {
        (object?[key] as? [Any] ?? []).compactMap { ($0 as? NSNumber).map { UInt32(truncatingIfNeeded: $0.int64Value) & 0xffffff } }
    }

    /// The one of the seven that stands for a colour (avatars, names).
    public func builtIn(_ id: Int) -> Int {
        if (0..<7).contains(id) { return id }
        return Int(find("updateAccentColors", id)?.int("built_in_accent_color_id") ?? Int64(abs(id) % 7))
    }

    /// A name colour's tones, the main one first.
    public func name(_ id: Int, dark: Bool) -> [UInt32] {
        if (0..<7).contains(id) { return [Self.base[id]] }
        let color = find("updateAccentColors", id)
        let tones = Self.numbers(color, dark ? "dark_theme_colors" : "light_theme_colors")
        return tones.isEmpty ? [Self.base[builtIn(id)]] : tones
    }

    /// A profile colour's swatch tones and its cover's two gradient colours (top, bottom); nil when it is not known.
    public func profile(_ id: Int, dark: Bool) -> (palette: [UInt32], background: [UInt32])? {
        guard id >= 0, let colors = find("updateProfileAccentColors", id)?.object(dark ? "dark_theme_colors" : "light_theme_colors") else { return nil }
        let palette = Self.numbers(colors, "palette_colors"), background = Self.numbers(colors, "background_colors")
        return palette.isEmpty ? nil : (palette, background.isEmpty ? palette : background)
    }

    private func order(_ update: String) -> [Int] {
        (store.latest[update]?["available_accent_color_ids"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue }
    }
    public var names: [Int] {
        let order = order("updateAccentColors")
        return order.isEmpty ? Array(0..<7) : order
    }
    public var profiles: [Int] { order("updateProfileAccentColors") }

    static func hex(_ colors: [UInt32]) -> String { colors.prefix(3).map { String(format: "%06x", $0) }.joined(separator: "-") }

    /// NSColor.accessibilityHueKey: the string that says a colour.
    static func hueKey(_ rgb: UInt32) -> String {
        let r = Double(rgb >> 16 & 0xff) / 255, g = Double(rgb >> 8 & 0xff) / 255, b = Double(rgb & 0xff) / 255
        let high = max(r, g, b), low = min(r, g, b), delta = high - low
        if high == 0 || delta / high < 0.15 { return "VoiceOver.Color." + (high < 0.25 ? "Black" : high > 0.9 ? "White" : "Gray") }
        var hue = high == r ? (g - b) / delta : high == g ? 2 + (b - r) / delta : 4 + (r - g) / delta
        hue = (hue * 60).truncatingRemainder(dividingBy: 360)
        if hue < 0 { hue += 360 }
        let names: [(Double, String)] = [(15, "Red"), (45, "Orange"), (70, "Yellow"), (165, "Green"), (195, "Cyan"), (255, "Blue"), (290, "Violet"), (345, "Pink"), (361, "Red")]
        return "VoiceOver.Color." + (names.first { hue < $0.0 }?.1 ?? "Red")
    }

    /// settings.selectcolor.loom's swatches (images of SettingsImages).
    func swatches(profile: Bool, dark: Bool) -> Value {
        .list((profile ? profiles : names).compactMap { id in
            guard let tones = profile ? self.profile(id, dark: dark)?.palette : name(id, dark: dark) else { return nil }
            return .record(["id": .string(String(id)), "fill": .string("settings:fill:" + Self.hex(tones)), "ring": .string("settings:ring:" + Self.hex([tones[0]])),
                            "hueKeys": .list(tones.prefix(3).map { .string(Self.hueKey($0)) })])
        })
    }
}
