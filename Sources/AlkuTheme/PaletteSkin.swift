/// The colours a skin brings, by day and by night, over those of the coloured themes. The monochrome themes and the user's own stay
/// as they are.
public struct PaletteSkin: Equatable {
    public struct Pair: Equatable {
        public var day: RGBA, night: RGBA
        public init(day: RGBA, night: RGBA) { self.day = day; self.night = night }
    }
    /// The names Loom documents use (`Palette.loomColors`) and the palette's own fields.
    public var loom: [String: Pair], native: [String: Pair]

    public init(loom: [String: Pair] = [:], native: [String: Pair] = [:]) { self.loom = loom; self.native = native }

    /// The one worn by this run; set once at the start.
    nonisolated(unsafe) public static var current: PaletteSkin?

    /// A document's colour is kept among the palette's fields under this prefix, so that it goes wherever the palette goes.
    static let loomKey = "loom."

    /// The user's own accent wins over the skin's.
    static func followsAccent(_ key: String) -> Bool {
        key.hasPrefix(loomKey) && (key.lowercased().contains("accent") || ["loom.link", "loom.blue", "loom.indicator", "loom.chatBadge", "loom.listSelection"].contains(key))
    }

    func over(_ palette: Palette) -> Palette {
        guard !palette.isMonochrome else { return palette }
        var fields = palette.fields, gradients = palette.gradients
        for (key, pair) in native where fields[key] != nil { fields[key] = palette.isDark ? pair.night : pair.day }
        if let bubble = native["bubbleBackground_outgoing"] { gradients["bubbleBackground_outgoing"] = [palette.isDark ? bubble.night : bubble.day] }
        for (key, pair) in loom { fields[Self.loomKey + key] = palette.isDark ? pair.night : pair.day }
        var result = Palette(name: palette.name, isDark: palette.isDark, parent: palette.parent, fields: fields, gradients: gradients, bubbled: palette.bubbled)
        result.ownWallpaper = palette.ownWallpaper
        return result
    }
}
