import Foundation
import TDClient

/// A chat wallpaper as TDLib describes it (`background`, `chatBackground`), in the terms the Mac draws it with.
public struct ChatBackground: Equatable {
    public enum Kind: Equatable {
        /// A picture over the whole chat; `document` is its file.
        case image(blurred: Bool)
        /// A pattern (a PNG or a gzipped SVG) over a fill, at 0 to 100% intensity.
        case pattern(intensity: Int, inverted: Bool)
        case fill
        /// The chat theme with this name (an emoji) draws its own.
        case theme(String)
    }
    public var id: Int64
    /// What its link ends with.
    public var name = ""
    public var kind: Kind
    /// 0xRRGGBB, one to four: one is solid, two a linear gradient, more a freeform one.
    public var colors: [UInt32] = []
    /// Clockwise degrees of a linear gradient, 0 from top to bottom.
    public var rotation = 0
    /// The wallpaper's file (`file` of its document).
    public var file: TDObject?
    public var mimeType = ""
    /// How much a chat's own wallpaper is dimmed in a dark theme, in percent.
    public var dimming = 0

    public static func == (a: ChatBackground, b: ChatBackground) -> Bool {
        a.id == b.id && a.kind == b.kind && a.colors == b.colors && a.rotation == b.rotation && a.dimming == b.dimming
    }

    public init(id: Int64, kind: Kind, colors: [UInt32] = [], rotation: Int = 0) {
        self.id = id
        self.kind = kind
        self.colors = colors
        self.rotation = rotation
    }

    /// A `BackgroundFill`'s colours.
    public static func colors(_ fill: TDObject?) -> [UInt32] {
        func color(_ value: Int64?) -> UInt32 { UInt32(truncatingIfNeeded: value ?? 0) & 0xffffff }
        switch fill?.type {
        case "backgroundFillSolid": return [color(fill?.int("color"))]
        case "backgroundFillGradient": return [color(fill?.int("top_color")), color(fill?.int("bottom_color"))]
        case "backgroundFillFreeformGradient": return ((fill?["colors"] as? [Any]) ?? []).compactMap { ($0 as? NSNumber)?.int64Value }.map { color($0) }
        default: return []
        }
    }

    /// From a `background`.
    public init?(_ background: TDObject?) {
        guard let background, let type = background.object("type") else { return nil }
        id = background.int("id") ?? 0
        name = background.string("name") ?? ""
        switch type.type {
        case "backgroundTypeWallpaper": kind = .image(blurred: type.bool("is_blurred"))
        case "backgroundTypePattern": kind = .pattern(intensity: Int(type.int("intensity") ?? 50), inverted: type.bool("is_inverted"))
        case "backgroundTypeFill": kind = .fill
        case "backgroundTypeChatTheme": kind = .theme(type.string("theme_name") ?? "")
        default: return nil
        }
        if let document = background.object("document") {
            file = document.object("document")
            mimeType = document.string("mime_type") ?? ""
        }
        if let fill = type.object("fill") {
            colors = Self.colors(fill)
            rotation = Int(fill.int("rotation_angle") ?? 0)
        }
        switch kind {
        case .image: if file == nil { return nil }
        case .pattern: if file == nil || colors.isEmpty { return nil }
        case .fill: if colors.isEmpty { return nil }
        case .theme: break
        }
    }

    /// From a chat's `chatBackground`.
    public init?(chat: TDObject?) {
        guard let chat, let value = ChatBackground(chat.object("background")) else { return nil }
        self = value
        dimming = Int(chat.int("dark_theme_dimming") ?? 0)
    }
}
