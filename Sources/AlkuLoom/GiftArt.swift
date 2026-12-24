import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore
import TDClient

/// Pictures the gift, Stars and Premium documents name and the host draws:
///
/// - `giftArt:…` a collectible's backdrop: its two colours in a radial gradient with the symbol in circles around the
///   gift (GiftBackdrop), in a card, a window's header or a message;
/// - `giftRibbon:<colour>-<colour>` and `giftLettering:<text>`, a card's corner ribbon and its words;
/// - `starArt:<star|ton|premium|business>`, the still scene over the Stars and Premium pages;
/// - `premium-boarding-perk:<palette>:<index>:<id>`, the Premium page's icons.
public final class GiftArt {
    private let emoji: CustomEmoji
    private let icons: IconStore
    private let scale: Double
    /// A symbol arrived: pages that name backdrops draw again (the names change with it).
    public var onChange: () -> Void = {}
    private var cache: [String: LoomCGImage] = [:], cached = 0
    /// An upgrade's window goes through a hundred backdrops of a megabyte.
    private static let cacheLimit = 48 << 20
    private var looks: [String: Look] = [:]
    private var glyphs: [Int64: [UInt8]] = [:]
    private var asked = Set<Int64>()

    /// The names' prefixes, for `AppTheme.generated`.
    public static let prefixes = ["giftArt", "giftRibbon", "giftLettering", "giftRibbonOutline", "starArt", "premium-boarding-perk", "premium-boarding", "premium-features", "starGiftNft", "starGiftNftIcon"]

    public init(emoji: CustomEmoji, icons: IconStore, scale: Double) {
        self.emoji = emoji
        self.icons = icons
        self.scale = scale
    }

    /// The colours and the symbol of an upgradedGift.
    struct Look {
        var center: RGBA, edge: RGBA, pattern: RGBA, text: RGBA
        var symbol: TDObject?

        init?(_ gift: TDObject?) {
            guard let gift, let colors = gift.object("backdrop")?.object("colors") else { return nil }
            func color(_ name: String) -> RGBA { RGBA(hex: UInt32(truncatingIfNeeded: colors.int(name) ?? 0) & 0xffffff) }
            center = color("center_color"); edge = color("edge_color"); pattern = color("symbol_color"); text = color("text_color")
            symbol = gift.object("symbol")?.object("sticker")
        }
    }

    enum Style: String { case item, header, message }

    /// The name of a collectible's backdrop of this size; "" when it has none. `centerY`: the gift's middle.
    func backdrop(_ gift: TDObject?, _ style: Style, width: Double, height: Double, centerY: Double, radius: Double = 0) -> String {
        guard let gift, let look = Look(gift) else { return "" }
        let id = gift.string("id") ?? String(gift.int("id") ?? 0)
        looks[id] = look
        let file = look.symbol?.object("sticker")
        let ready = file.map { glyph($0) != nil } ?? false
        return "giftArt:\(style.rawValue):\(id):\(Int(width)):\(Int(height)):\(Int(centerY)):\(Int(radius)):\(ready ? 1 : 0)"
    }

    private func glyph(_ file: TDObject) -> [UInt8]? {
        guard let id = file.int("id") else { return nil }
        if let ready = glyphs[id] { return ready }
        guard let path = emoji.path(file, then: { [weak self] in _ = self?.glyph(file) }), asked.insert(id).inserted else { return nil }
        let side = GiftBackdrop.glyphSide
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let pixels = Self.frame(path, side) else { return }
            let mark = StickerPixels.repaint(pixels, .white)
            DispatchQueue.main.async {
                self?.glyphs[id] = mark
                self?.onChange()
            }
        }
        return nil
    }

    /// A sticker's first picture in a square of pixels.
    static func frame(_ path: String, _ side: Int) -> [UInt8]? {
        if let source = FrameSource(path: path) {
            if source.isLottie { return source.render(frame: 0, width: side, height: side) }
            if let next = source.next(width: side, height: side) { return next.pixels }
        }
        guard let data = FileManager.default.contents(atPath: path), let (pixels, w, h) = StickerPixels.decode([UInt8](data)) else { return nil }
        let (fitted, fw, fh) = StickerPixels.fit(pixels, w, h, into: (side, side))
        var out = [UInt8](repeating: 0, count: side * side * 4)
        let x = (side - fw) / 2, y = (side - fh) / 2
        for row in 0..<fh where y + row >= 0 && y + row < side {
            for i in 0..<(fw * 4) where x * 4 + i < side * 4 { out[(y + row) * side * 4 + x * 4 + i] = fitted[row * fw * 4 + i] }
        }
        return out
    }

    public func image(_ name: String) -> LoomCGImage? {
        if let image = cache[name] { return image }
        let parts = name.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let image: LoomCGImage?
        switch parts[0] {
        case "giftArt":
            guard parts.count == 8, let look = looks[parts[2]], let w = Double(parts[3]), let h = Double(parts[4]), let cy = Double(parts[5]), let r = Double(parts[6]) else { return nil }
            image = drawBackdrop(look, Style(rawValue: parts[1]) ?? .item, w, h, cy, r)
        case "giftRibbon": image = ribbon(parts.dropFirst().joined().split(separator: "-").compactMap { RGBA(String($0)) })
        case "giftLettering": image = lettering(String(name.dropFirst(14)))
        case "starArt": image = scene(parts.last ?? "")
        case "premium-boarding-perk": image = perk(parts)
        case "premium-boarding": return icons.image(name.hasSuffix("on") ? "icon.chatToggleSelected" : "icon.chatToggleUnselected")
        case "premium-features":
            switch parts.last {
            case "phone": return icons.image("icon.premiumPhone")
            case "gray", "white": image = repainted("icon.chatNavigationBack", parts.last == "white" ? .white : icons.palette["grayIcon"])
            default: return icons.image("icon.extra." + (parts.last ?? ""))
            }
        case "giftBuilderIcon": return icons.image(parts.last == "play" ? "icon.videoPlayerPlay" : "icon.videoPlayerPause")
        case "starGiftNftIcon" where parts.last?.hasPrefix("wear") == true: return icons.image("icon.nft." + (parts.last ?? ""))
        case "starGiftNftIcon":
            let kind = parts.count > 1 ? parts[1] : ""
            image = repainted(kind == "delete" ? "icon.menu.menu_delete" : "icon.nft." + kind, kind == "delete" ? icons.palette["accent"] : parts.last == "dark" ? .black : .white)
        case "starGiftNft": image = name == "starGiftNft:messageBubble" ? bubble() : nil
        default: image = nil
        }
        if let image {
            if cache.count > 300 || cached > Self.cacheLimit { reset() }
            cache[name] = image
            cached += image.width * image.height * 4
        }
        return image
    }

    /// Another palette: the icons are tinted again.
    var phoneSize: CGSize { CGSize(width: 236, height: 486) }

    private func repainted(_ name: String, _ color: RGBA) -> LoomCGImage? {
        icons.pixels(name).flatMap { LoomCGImage.bgra(StickerPixels.repaint($0.pixels, color), width: $0.width, height: $0.height) }
    }

    /// The bubble around what a gift's giver wrote: white at 15 %, its tail at the left foot.
    private func bubble() -> LoomCGImage? {
        draw(120, 40) { canvas, s in canvas.fillPath(SettingsImages.rounded(6 * s, 0, 114 * s, 40 * s, 14 * s), false, RGBA.white.withAlpha(0.15).canvas) }
    }

    public func reset() { cache.removeAll(); cached = 0 }

    private func draw(_ w: Double, _ h: Double, _ body: (Canvas, Double) -> Void) -> LoomCGImage? {
        let pw = Int((w * scale).rounded()), ph = Int((h * scale).rounded())
        guard pw > 0, ph > 0, let canvas = Canvas(width: pw, height: ph) else { return nil }
        body(canvas, scale)
        return LoomCGImage.bgra(canvas.pixels(), width: pw, height: ph)
    }

    // MARK: - A collectible's backdrop

    private func drawBackdrop(_ look: Look, _ style: Style, _ w: Double, _ h: Double, _ cy: Double, _ r: Double) -> LoomCGImage? {
        let glyph = look.symbol?.object("sticker")?.int("id").flatMap { glyphs[$0] }
        return draw(w, h) { GiftBackdrop(style, width: w, height: h, centerY: cy, radius: r).draw($0, scale: $1, center: look.center, edge: look.edge, pattern: look.pattern, glyph: glyph) }
    }

    /// Whether its symbol can be drawn; asks for it otherwise.
    func hasSymbol(_ gift: TDObject) -> Bool { gift.object("symbol")?.object("sticker")?.object("sticker").map { glyph($0) != nil } ?? true }

    /// A header's backdrop and, apart from it, its symbols.
    func parts(_ look: Look, width: Double, height: Double, centerY: Double) -> (back: LoomCGImage?, marks: LoomCGImage?)? {
        let drop = GiftBackdrop(.header, width: width, height: height, centerY: centerY)
        let back = draw(width, height) { drop.draw($0, scale: $1, center: look.center, edge: look.edge, pattern: look.pattern, glyph: nil) }
        let glyph = look.symbol?.object("sticker")?.int("id").flatMap { glyphs[$0] }
        return (back, glyph.flatMap { glyph in draw(width, height) { drop.drawSymbols($0, scale: $1, pattern: look.pattern, glyph: glyph) } })
    }

    // MARK: - Ribbons

    /// The two colours of the Mac's ribbon palettes (StarGiftRibbon).
    static func ribbonColors(_ kind: String, dark: Bool) -> [RGBA] {
        let hex: (UInt32, UInt32)
        switch kind {
        case "red": hex = dark ? (0x522124, 0x653634) : (0xed1c26, 0xff5c55)
        case "blue": hex = dark ? (0x142e42, 0x354f5b) : (0x34a4fc, 0x6fd3ff)
        case "purple": hex = (0x747bf6, 0xe367d8)
        case "green": hex = (0x4bb121, 0x53d654)
        default: hex = (0xea8b01, 0xfab625)
        }
        return [RGBA(hex: hex.0), RGBA(hex: hex.1)]
    }

    /// A collectible's: its edge colour made stronger and lighter.
    static func ribbonColors(edge: RGBA) -> [RGBA] {
        [edge.scaledHSB(0.97, 1.45, 0.89), edge.scaledHSB(1.01, 1.22, 1.04)]
    }

    /// The record a GiftCard's `ribbon` takes.
    static func ribbon(_ text: String, _ colors: [RGBA]) -> Value {
        .record(["art": .string("giftRibbon:" + colors.map { String($0.hex.dropFirst().prefix(6)) }.joined(separator: "-")), "outline": .bool(false), "text": .string("giftLettering:" + text)])
    }

    private func ribbon(_ colors: [RGBA]) -> LoomCGImage? {
        guard colors.count == 2, let mask = icons.pixels("icon.giftRibbon") else { return nil }
        return gradient(mask, colors, diagonal: true)
    }

    /// A mask in a gradient (premultiplied BGRA in and out).
    private func gradient(_ mask: (pixels: [UInt8], width: Int, height: Int), _ colors: [RGBA], diagonal: Bool) -> LoomCGImage? {
        var pixels = mask.pixels
        for y in 0..<mask.height {
            for x in 0..<mask.width {
                let i = (y * mask.width + x) * 4, a = Double(pixels[i + 3])
                guard a > 0 else { continue }
                let across = Double(x) / Double(max(1, mask.width - 1)), t = diagonal ? (across + Double(y) / Double(max(1, mask.height - 1))) / 2 : across
                let c = Self.mix(colors, t)
                pixels[i] = UInt8(c.b * a); pixels[i + 1] = UInt8(c.g * a); pixels[i + 2] = UInt8(c.r * a)
            }
        }
        return LoomCGImage.bgra(pixels, width: mask.width, height: mask.height)
    }

    static func mix(_ colors: [RGBA], _ t: Double) -> RGBA {
        guard colors.count > 1 else { return colors.first ?? .clear }
        let place = min(max(t, 0), 1) * Double(colors.count - 1), i = min(Int(place), colors.count - 2), k = place - Double(i)
        let a = colors[i], b = colors[i + 1]
        return RGBA(a.r + (b.r - a.r) * k, a.g + (b.g - a.g) * k, a.b + (b.b - a.b) * k)
    }

    private func lettering(_ text: String) -> LoomCGImage? {
        guard !text.isEmpty, let layout = try? FontSystem.createTextLayout(text) else { return nil }
        try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(11 * scale), 600, false, 0, 0, 0)
        guard let line = try? layout.createLine(0, layout.length) else { return nil }
        return draw(58, 58) { canvas, s in
            let width = Double(line.width), k = min(1, 54 * s / max(1, width)) * 0.7071
            let ink = LoomLinux.Color(r: 1, g: 1, b: 1, a: 0.88), dx = -width / 2, dy = Double(line.ascent - line.descent) / 2
            // Around (w/2 + 7, h/2 − 7), turned by 45°.
            let cx = 36 * s, cy = 22 * s
            let m = Matrix(k, k, -k, k, cx + k * dx - k * dy, cy + k * dx + k * dy)
            for run in 0..<8 { canvas.drawRun(line, run, m, ink) }
        }
    }

    // MARK: - Scenes

    /// The Mac turns a 3D star here; this is it still, with the sparks around it.
    private func scene(_ kind: String) -> LoomCGImage? {
        let w = 380.0, h = 150.0
        let colors: [RGBA], size: Double
        switch kind {
        case "ton": colors = [RGBA(hex: 0x54A9EB), RGBA(hex: 0x3B86E8)]; size = 84
        case "premium": colors = [RGBA(hex: 0x6B93FF), RGBA(hex: 0x976FFF), RGBA(hex: 0xE46ACE)]; size = 104
        case "business": colors = [RGBA(hex: 0x007AFF), RGBA(hex: 0xAC64F3), RGBA(hex: 0xEF6922)]; size = 104
        default: colors = [RGBA(hex: 0xFFDF5C), RGBA(hex: 0xFFB22E), RGBA(hex: 0xF08A12)]; size = 104
        }
        return draw(w, h) { canvas, s in
            var seed: UInt64 = 77
            func random() -> Double {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Double(seed >> 40) / Double(1 << 24)
            }
            for i in 0..<34 {
                let angle = Double(i) * 2.399963, far = 62 + random() * 100
                let x = w / 2 + cos(angle) * far * 1.15, y = 68 + sin(angle) * far * 0.62, side = 3 + random() * 5
                let color = Self.mix(colors, random()).withAlpha(max(0.08, 0.7 - far / 210))
                canvas.fillPath(Self.spark(x * s, y * s, side * s), false, color.canvas)
            }
            guard kind != "sparks" else { return }
            let shape = kind == "ton" ? Self.gem(w / 2 * s, 68 * s, size / 2 * s) : Self.star(w / 2 * s, 70 * s, size / 2 * s)
            canvas.pushClip(shape, false)
            for (i, color) in colors.enumerated() { canvas.addStop(Double(i) / Double(colors.count - 1), color.canvas) }
            canvas.fillLinearGradient((w / 2 - size / 2) * s, 20 * s, (w / 2 + size / 2) * s, 120 * s)
            canvas.addStop(0, RGBA(1, 1, 1, 0.55).canvas)
            canvas.addStop(1, RGBA(1, 1, 1, 0).canvas)
            canvas.fillRadialGradient(center: 0, 0, radius: 1, origin: 0, 0, Matrix(size * 0.5 * s, 0, 0, size * 0.34 * s, (w / 2 - size * 0.12) * s, 44 * s))
            canvas.popClip()
            let edge = Canvas.StrokeStyle(width: 2 * s, cap: .round, join: .round, miter: 4, dashes: [], phase: 0)
            canvas.strokePath(shape, RGBA(1, 1, 1, 0.28).canvas, edge, .identity)
        }
    }

    /// A star with round points.
    static func star(_ cx: Double, _ cy: Double, _ r: Double) -> PathBuilder {
        let points = (0..<10).map { i -> (Double, Double) in
            let angle = -Double.pi / 2 + Double(i) * .pi / 5, d = i % 2 == 0 ? r : r * 0.52
            return (cx + cos(angle) * d, cy + sin(angle) * d)
        }
        let path = PathBuilder()
        for i in 0..<10 {
            let at = points[i], before = points[(i + 9) % 10], after = points[(i + 1) % 10], k = i % 2 == 0 ? 0.28 : 0.12
            let a = (at.0 + (before.0 - at.0) * k, at.1 + (before.1 - at.1) * k), b = (at.0 + (after.0 - at.0) * k, at.1 + (after.1 - at.1) * k)
            if i == 0 { path.moveTo(a.0, a.1) } else { path.lineTo(a.0, a.1) }
            path.quadTo(at.0, at.1, b.0, b.1)
        }
        path.close()
        return path
    }

    private static func gem(_ cx: Double, _ cy: Double, _ r: Double) -> PathBuilder {
        let path = PathBuilder()
        path.moveTo(cx - r * 0.72, cy - r * 0.72); path.lineTo(cx + r * 0.72, cy - r * 0.72)
        path.quadTo(cx + r * 1.02, cy - r * 0.7, cx + r * 0.9, cy - r * 0.35)
        path.lineTo(cx + r * 0.12, cy + r * 0.92)
        path.quadTo(cx, cy + r * 1.06, cx - r * 0.12, cy + r * 0.92)
        path.lineTo(cx - r * 0.9, cy - r * 0.35)
        path.quadTo(cx - r * 1.02, cy - r * 0.7, cx - r * 0.72, cy - r * 0.72)
        path.close()
        return path
    }

    static func spark(_ x: Double, _ y: Double, _ r: Double) -> PathBuilder {
        let path = PathBuilder(), k = 0.18
        path.moveTo(x, y - r)
        path.quadTo(x + r * k, y - r * k, x + r, y); path.quadTo(x + r * k, y + r * k, x, y + r)
        path.quadTo(x - r * k, y + r * k, x - r, y); path.quadTo(x - r * k, y - r * k, x, y - r)
        path.close()
        return path
    }

    // MARK: - Marks

    /// A Star or a TON sign in a text: `starTx.star`, `starTx.ton[.<colour>]`, `lottie:star_currency_new:…`.
    public func mark(_ name: String, side: Int, tint: LoomCGColor) -> LoomCGImage? {
        // The diamond in a sentence (LocalBundleResource brilliant_static).
        if name == "brilliant_static", side > 0 {
            let key = "mark:brilliant:\(side)"
            if cache[key] == nil, let path = AuthAnimationLayer.path("brilliant_static"), let pixels = Self.frame(path, side) { cache[key] = LoomCGImage.bgra(pixels, width: side, height: side) }
            return cache[key]
        }
        // The star on a button (Icon_Peer_Premium), in the text's colour.
        if name == "image:Icon_Peer_Premium" {
            guard side > 0, let c = tint.components, c.count >= 3, let star = icons.pixels("icon.starReactionCount") else { return nil }
            let (small, w, h) = StickerPixels.fit(star.pixels, star.width, star.height, into: (side, side))
            return LoomCGImage.bgra(StickerPixels.repaint(small, RGBA(Double(c[0]), Double(c[1]), Double(c[2]), 1)), width: w, height: h)
        }
        let ton = name.hasPrefix("starTx.ton") || name.hasPrefix("lottie:ton_logo")
        guard ton || name == "starTx.star" || name.hasPrefix("lottie:star_currency_new"), side > 0 else { return still(name, side: side) }
        let color = ton ? (tint.components ?? []).map { String(format: "%.2f", Double($0)) }.joined(separator: ",") : ""
        let key = "mark:\(ton):\(side):\(color)"
        if let image = cache[key] { return image }
        guard let path = AuthAnimationLayer.path(ton ? "ton_logo" : "star_currency_new"), let pixels = Self.frame(path, side) else { return nil }
        var ink = RGBA.black
        if let c = tint.components, c.count >= 3 { ink = RGBA(Double(c[0]), Double(c[1]), Double(c[2]), c.count > 3 ? Double(c[3]) : 1) }
        let image = LoomCGImage.bgra(ton ? StickerPixels.repaint(pixels, ink) : pixels, width: side, height: side)
        cache[key] = image
        return image
    }

    /// Any other animation in a text, standing on its first picture: `lottie:<name>[:still|once]`.
    private func still(_ name: String, side: Int) -> LoomCGImage? {
        let parts = name.split(separator: ":").map(String.init)
        guard side > 0, parts.count >= 2, parts[0] == "lottie", let path = AuthAnimationLayer.path(parts[1]) else { return nil }
        let key = "mark:\(parts[1]):\(side)"
        if cache[key] == nil, let pixels = Self.frame(path, side) { cache[key] = LoomCGImage.bgra(pixels, width: side, height: side) }
        return cache[key]
    }

    /// The icons the Mac composes: the Star at the foot of a subscription's photo and "NEW".
    public func addIcons(_ strings: Strings) {
        icons.drawn["icon.avatarStarBadgeLarge"] = { [icons] palette in
            guard let star = icons.pixels("icon.starBig"), let ring = icons.pixels("icon.starBigOutline"), let canvas = Canvas(width: ring.width, height: ring.height),
                  let below = Bitmap(bgra: StickerPixels.repaint(ring.pixels, palette["listBackground"]), width: ring.width, height: ring.height, stride: ring.width * 4),
                  let above = Bitmap(bgra: star.pixels, width: star.width, height: star.height, stride: star.width * 4) else { return nil }
            canvas.drawBitmap(below, .identity, alpha: 1, smooth: false)
            canvas.drawBitmap(above, Matrix(1, 0, 0, 1, Double((ring.width - star.width) / 2), Double((ring.height - star.height) / 2)), alpha: 1, smooth: false)
            return LoomCGImage.bgra(canvas.pixels(), width: ring.width, height: ring.height)
        }
        icons.drawn["icon.newBadge"] = { [weak self] palette in
            guard let self, let layout = try? FontSystem.createTextLayout(strings("Badge.New", fallback: "NEW")) else { return nil }
            try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(9 * self.scale), 600, false, 0, 0, 0)
            guard let line = try? layout.createLine(0, layout.length) else { return nil }
            let w = (Double(line.width) / self.scale + 8).rounded(.up)
            return self.draw(w, 14) { canvas, s in
                canvas.fillPath(SettingsImages.rounded(0, 0, w * s, 14 * s, 4 * s), false, palette["accent"].canvas)
                for run in 0..<4 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, (w * s - Double(line.width)) / 2, (14 * s + Double(line.ascent) * 0.76) / 2), palette.underSelectedColor.canvas) }
            }
        }
    }

    // MARK: - Premium

    static let perkColors: [UInt32] = [
        0xef6922, 0xd6593e, 0xe95a2c, 0xe74e33, 0xe54837, 0xe3433c, 0xdb374b, 0xcb3e6d, 0xbc4395, 0xab4ac4, 0x9b4fed, 0x7861ff,
        0x8958ff, 0x676bff, 0x4e8aea, 0x5b79ff, 0x4492ff, 0x4397ea, 0x429bd5, 0x41a6a5, 0x3eb26d, 0x3dbd4a, 0x51c736, 0x5ed429,
    ]
    static let businessColors: [UInt32] = [0x007aff, 0xac64f3, 0xef6922, 0xe95d44, 0xf2822a, 0xe79519, 0x676bff, 0x5a78ff]

    /// PremiumValue.icon: the coloured asset over a white square inset by 2, so that its sign shows white.
    private func perk(_ parts: [String]) -> LoomCGImage? {
        guard let id = parts.last, let index = parts.dropLast().last.flatMap({ Int($0) }), let mask = icons.pixels("icon.perk." + id) else { return nil }
        let business = id.hasPrefix("business_") || ["quick_replies", "greeting_message", "away_message", "folder_tags"].contains(id)
        let list = business ? Self.businessColors : Self.perkColors
        return plate(mask, [RGBA(hex: list[min(max(index, 0), list.count - 1)])], inset: 2)
    }

    /// Settings' rows: Premium (the star on Telegram's three colours), Send a Gift and the gift market.
    public func settingsIcon(_ key: String, monochrome: Bool) -> LoomCGImage? {
        let name = "settings:\(key):\(monochrome)"
        if let image = cache[name] { return image }
        func gray(_ colors: [RGBA]) -> [RGBA] { monochrome ? colors.map { RGBA($0.lightness, $0.lightness, $0.lightness) } : colors }
        let image: LoomCGImage?
        if key == "settingsPremium" {
            guard let mask = icons.pixels("icon.perk.settingsPremium"), let bitmap = Bitmap(bgra: mask.pixels, width: mask.width, height: mask.height, stride: mask.width * 4) else { return nil }
            image = draw(24, 24) { canvas, s in
                canvas.pushClip(SettingsImages.rounded(3 * s, 3 * s, 18 * s, 18 * s, 5 * s), false)
                for (i, color) in gray([RGBA(hex: 0x6B93FF), RGBA(hex: 0x976FFF), RGBA(hex: 0xE46ACE)]).enumerated() { canvas.addStop(Double(i) / 2, color.canvas) }
                canvas.fillLinearGradient(3 * s, 0, 21 * s, 0)
                canvas.popClip()
                let k = min(1, 18 * s / Double(mask.width))
                canvas.drawBitmap(bitmap, Matrix(k, 0, 0, k, (24 * s - Double(mask.width) * k) / 2, (24 * s - Double(mask.height) * k) / 2), alpha: 1, smooth: true)
            }
        } else if let mask = icons.pixels("icon.perk.settingsGift") {
            image = plate(mask, gray(key == "settingsGiftMarket" ? [RGBA(hex: 0x01A0EC), RGBA(hex: 0x01D29A)] : [RGBA(hex: 0xFE5D0A)]), inset: 3)
        } else {
            image = nil
        }
        cache[name] = image
        return image
    }

    private func plate(_ mask: (pixels: [UInt8], width: Int, height: Int), _ colors: [RGBA], inset: Double) -> LoomCGImage? {
        guard let canvas = Canvas(width: mask.width, height: mask.height) else { return nil }
        let w = Double(mask.width), h = Double(mask.height), i = inset * scale
        canvas.fillPath(SettingsImages.rounded(i, i, w - 2 * i, h - 2 * i, 2 * scale), false, RGBA.white.canvas)
        var pixels = mask.pixels
        for y in 0..<mask.height {
            for x in 0..<mask.width {
                let p = (y * mask.width + x) * 4, a = Double(pixels[p + 3])
                guard a > 0 else { continue }
                let c = Self.mix(colors, (Double(x) / w + Double(y) / h) / 2)
                pixels[p] = UInt8(c.b * a); pixels[p + 1] = UInt8(c.g * a); pixels[p + 2] = UInt8(c.r * a)
            }
        }
        guard let bitmap = Bitmap(bgra: pixels, width: mask.width, height: mask.height, stride: mask.width * 4) else { return nil }
        canvas.drawBitmap(bitmap, .identity, alpha: 1, smooth: false)
        return LoomCGImage.bgra(canvas.pixels(), width: mask.width, height: mask.height)
    }
}

extension RGBA {
    /// NSColor.withMultiplied(hue:saturation:brightness:).
    func scaledHSB(_ hue: Double, _ saturation: Double, _ brightness: Double) -> RGBA {
        let high = max(r, g, b), low = min(r, g, b), d = high - low
        var h = 0.0
        if d > 0 {
            if high == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) } else if high == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        h = min(1, h * hue)
        let s = min(1, (high == 0 ? 0 : d / high) * saturation), v = min(1, high * brightness)
        let i = (h * 6).rounded(.down), f = h * 6 - i, p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch Int(i) % 6 {
        case 0: return RGBA(v, t, p, a)
        case 1: return RGBA(q, v, p, a)
        case 2: return RGBA(p, v, t, a)
        case 3: return RGBA(p, q, v, a)
        case 4: return RGBA(t, p, v, a)
        default: return RGBA(v, p, q, a)
        }
    }
}
