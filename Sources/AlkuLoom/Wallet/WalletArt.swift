import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore
import TDClient

/// The card's looks (AlkuGramCardDesign on the Mac): "" is the standard one; the choice stays on this computer.
struct WalletCardDesign {
    enum Pattern { case none, lines, glow, waves }
    let id: String, title: String
    var colors: [RGBA] = [], accent = RGBA.white, pattern = Pattern.none, sticker = ""

    static let key = "alkugram.cardDesign"
    static var all: [WalletCardDesign] {
        func colors(_ hex: UInt32...) -> [RGBA] { hex.map { RGBA(hex: $0) } }
        return [
            WalletCardDesign(id: "", title: alkuL("Стандартный", "Standard")),
            WalletCardDesign(id: "midnight", title: alkuL("Полночь", "Midnight"), colors: colors(0x0b1026, 0x1b2450, 0x06070f), accent: RGBA(hex: 0xe9c46a), pattern: .lines),
            WalletCardDesign(id: "aurora", title: alkuL("Аврора", "Aurora"), colors: colors(0x0f9b8e, 0x5b3cc4, 0xd94f9b), pattern: .glow),
            WalletCardDesign(id: "graphite", title: alkuL("Графит", "Graphite"), colors: colors(0x3a3d42, 0x1d1f23, 0x2c2f34), accent: RGBA(hex: 0xc0c4cc), pattern: .waves),
            WalletCardDesign(id: "sunset", title: alkuL("Закат", "Sunset"), colors: colors(0xff7a18, 0xe0315f, 0x7b2ff7), pattern: .glow),
            WalletCardDesign(id: "kurumi", title: alkuL("Куруми", "Kurumi"), colors: colors(0xffb3d9, 0xff6fae, 0xd63d86), pattern: .glow, sticker: "AlkuGramCardKurumi"),
        ]
    }
    static var current: WalletCardDesign { let id = LocalSettings.shared.string(key) ?? ""; return all.first { $0.id == id } ?? all[0] }
}

/// What the card says.
struct WalletCard: Equatable { var balance = "", unit = "", fiat = "", name = "", address = "" }

/// The wallet's pictures: `walletHome:…`, `walletReceive:…`, `walletHero:…`, the card and the NFTs.
public final class WalletArt {
    public static let prefixes = ["walletHome", "walletReceive", "walletHero"]
    private let emoji: CustomEmoji
    private let gifts: GiftArt
    private let icons: IconStore
    private let scale: Double
    private var cache: [String: LoomCGImage] = [:]
    /// Pixels of the NFTs' pictures by address: a square, or nil once it turned out there is none.
    private var pictures: [String: Bitmap?] = [:]
    private var known: [String: WalletNft] = [:]
    private var heroes: [Int: String] = [:]
    private var layers: [() -> WalletPictureLayer?] = []
    /// An NFT's picture came.
    var onChange: () -> Void = {}

    public init(emoji: CustomEmoji, gifts: GiftArt, icons: IconStore, scale: Double) {
        self.emoji = emoji
        self.gifts = gifts
        self.icons = icons
        self.scale = scale
        icons.drawn["icon.walletReceiveClose"] = { [weak self] _ in self?.tinted("icon.wallet.Icon_Pip_Close", .black) }
        icons.drawn["icon.walletReceiveCopy"] = { [weak self] _ in self?.tinted("icon.wallet.Wallet_ReceiveCopy", Self.blue) }
        icons.drawn["icon.walletKeyUpdate"] = { [weak self] _ in self?.keyBadge() }
    }

    static let blue = RGBA(hex: 0x087cff)

    public func reset() {
        cache = [:]
        refresh()
    }

    func refresh() {
        layers = layers.filter { $0() != nil }
        for layer in layers { layer()?.refresh() }
    }

    func layer(_ draw: @escaping (_ width: Double, _ height: Double, _ scale: Double) -> LoomCGImage?) -> WalletPictureLayer {
        let layer = WalletPictureLayer(draw)
        layers.append { [weak layer] in layer }
        return layer
    }

    private func draw(_ w: Double, _ h: Double, _ scale: Double? = nil, _ body: (Canvas, Double) -> Void) -> LoomCGImage? {
        let s = scale ?? self.scale, pw = Int((w * s).rounded()), ph = Int((h * s).rounded())
        guard pw > 0, ph > 0, pw < 8000, ph < 8000, let canvas = Canvas(width: pw, height: ph) else { return nil }
        body(canvas, s)
        return LoomCGImage.bgra(canvas.pixels(), width: pw, height: ph)
    }

    private func tinted(_ name: String, _ color: RGBA?) -> LoomCGImage? {
        icons.pixels(name).flatMap { LoomCGImage.bgra(color.map { [pixels = $0.pixels] in StickerPixels.repaint(pixels, $0) } ?? $0.pixels, width: $0.width, height: $0.height) }
    }

    /// Draws an icon centred at a point, `side` points in its longer side (0: its own size).
    private func icon(_ canvas: Canvas, _ s: Double, _ name: String, _ x: Double, _ y: Double, side: Double = 0, tint: RGBA? = .white, flipped: Bool = false) {
        guard let mark = icons.pixels(name), let bitmap = Bitmap(bgra: tint.map { StickerPixels.repaint(mark.pixels, $0) } ?? mark.pixels, width: mark.width, height: mark.height, stride: mark.width * 4) else { return }
        let k = side > 0 ? side * s / Double(max(mark.width, mark.height)) : s / scale, sign = flipped ? -1.0 : 1
        let w = Double(mark.width) * k, h = Double(mark.height) * k
        canvas.drawBitmap(bitmap, Matrix(sign * k, 0, 0, sign * k, x * s - sign * w / 2, y * s - sign * h / 2), alpha: 1, smooth: true)
    }

    // MARK: - Names

    public func image(_ name: String) -> LoomCGImage? {
        if let image = cache[name] { return image }
        let parts = name.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        var image: LoomCGImage?
        switch (parts.first ?? "", parts.count > 1 ? parts[1] : "") {
        case ("walletHome", "asset"): image = asset(parts.count > 2 ? parts[2] : "", parts.count > 3 ? parts[3] : "")
        case ("walletHome", "avatar"): image = avatar(parts.count > 2 ? parts[2] : "", exchange: parts.last == "exchange")
        case ("walletHome", "nft"): image = parts.count > 2 ? nft(parts[2], side: 40, scale) : nil
        case ("walletReceive", "qr"): image = qr(name.components(separatedBy: ":").last ?? "")
        case ("walletReceive", "ring"): image = ring(name.components(separatedBy: ":").last ?? "", scale)
        case ("walletHero", "art"), ("walletHero", "photo"): image = parts.last.flatMap(Int.init).flatMap { heroes[$0] }.flatMap { nft($0, side: 164, scale, plain: true) }
        case ("walletHero", "backdrop"):
            if parts.count == 4, let nft = Int(parts[2]).flatMap({ heroes[$0] }).flatMap({ known[$0] }), let center = Double(parts[3]) {
                return gifts.image(gifts.backdrop(nft.gift, .header, width: 400, height: 248, centerY: center))
            }
        default: break
        }
        if let image {
            if cache.count > 200 { cache = [:] }
            cache[name] = image
        }
        return image
    }

    private func asset(_ name: String, _ color: String) -> LoomCGImage? {
        let file = ["stakingEarnings": "WalletStakingEarnings", "pendingGram": "Wallet_TransactionGram"][name] ?? name
        let tint: RGBA? = switch color {
        case "": name == "pendingGram" ? icons.palette["grayIcon"] : nil
        case "white": .white
        case "onAccent": icons.palette.underSelectedColor
        case "red": icons.palette.iconTint("red")
        case "green": icons.palette.iconTint("green")
        case "gray": icons.palette.iconTint("secondary")
        default: icons.palette.iconTint(color)
        }
        return tinted("icon.wallet." + file, tint)
    }

    private func disc(_ canvas: Canvas, _ s: Double, _ side: Double, _ top: UInt32, _ bottom: UInt32) {
        canvas.pushClip(SettingsImages.rounded(0, 0, side * s, side * s, side / 2 * s), false)
        canvas.addStop(0, RGBA(hex: top).canvas)
        canvas.addStop(1, RGBA(hex: bottom).canvas)
        canvas.fillLinearGradient(0, 0, 0, side * s)
        canvas.popClip()
    }

    private func avatar(_ kind: String, exchange: Bool) -> LoomCGImage? {
        draw(40, 40) { canvas, s in
            if kind == "incoming" { disc(canvas, s, 40, 0x87d93b, 0x32b83b) } else { disc(canvas, s, 40, 0x72d5fd, 0x2a9ef1) }
            switch kind {
            case "incoming" where !exchange, "outgoing" where !exchange: icon(canvas, s, "icon.wallet.Wallet_TransactionArrow", 20, 20, side: 28, flipped: kind == "incoming")
            case "incoming", "outgoing":
                canvas.fillPath(SettingsImages.rounded(9 * s, 9 * s, 22 * s, 22 * s, 11 * s), false, RGBA.white.canvas)
                let ink = kind == "incoming" ? RGBA(hex: 0x5cc83b) : RGBA(hex: 0x4eb9f7)
                let style = Canvas.StrokeStyle(width: 1.6 * s, cap: .round, join: .round, miter: 4, dashes: [], phase: 0)
                for (x, way) in [(16.25, -1.0), (23.75, 1.0)] {
                    let p = PathBuilder(), tip = 20 + way * 4.4
                    p.moveTo(x * s, (20 - way * 4.4) * s); p.lineTo(x * s, tip * s)
                    p.moveTo((x - 2.5) * s, (tip - way * 2.5) * s); p.lineTo(x * s, tip * s); p.lineTo((x + 2.5) * s, (tip - way * 2.5) * s)
                    canvas.strokePath(p, ink.canvas, style, .identity)
                }
            case "keyChange": icon(canvas, s, "icon.wallet.WalletTransactionKey", 20, 20)
            case "onramp": icon(canvas, s, "icon.wallet.Wallet_TransactionCard", 20, 20)
            default: icon(canvas, s, "icon.wallet.Wallet_TransactionGram", 20, 20, side: 22)
            }
        }
    }

    private func keyBadge() -> LoomCGImage? {
        draw(90, 90) { canvas, s in
            disc(canvas, s, 90, 0x72d5fd, 0x2a9ef1)
            icon(canvas, s, "icon.wallet.WalletTransactionKeyLarge", 45, 45)
        }
    }

    // MARK: - NFTs

    /// The transaction's NFT, for `walletHero:…:<number>`.
    func hero(_ number: Int, _ nft: WalletNft) {
        heroes[number] = nft.address
        known[nft.address] = nft
    }

    /// The name of an NFT's 40-point picture; "" until it is here.
    func name(_ nft: WalletNft) -> String { has(nft) ? "walletHome:nft:" + nft.address : "" }

    /// Whether its picture is here; asks TDLib for the file otherwise.
    func has(_ nft: WalletNft) -> Bool {
        known[nft.address] = nft
        if let kept = pictures[nft.address] { return kept != nil }
        let sticker = nft.gift?.object("model")?.object("sticker") ?? nft.raw.object("sticker")
        let photo = nft.raw.object("image") ?? nft.raw.object("thumbnail")
        let file = sticker?.object("sticker") ?? photo?.object("photo")
        guard let file else { pictures[nft.address] = .some(nil); return false }
        guard let path = emoji.path(file, then: { [weak self] in
            self?.refresh()
            self?.onChange()
        }) else { return false }
        let side = 512
        let picture = GiftArt.frame(path, side).flatMap { Bitmap(bgra: $0, width: side, height: side, stride: side * 4) }
        pictures[nft.address] = .some(picture)
        return picture != nil
    }

    /// An NFT's square with round corners: a gift on its backdrop, another one's picture, else a gray square.
    /// `plain`: the picture alone.
    func nft(_ address: String, side: Double, _ scale: Double, plain: Bool = false) -> LoomCGImage? {
        guard let nft = known[address] else { return nil }
        let ready = has(nft)
        return draw(side, side, scale) { canvas, s in
            let w = side * s
            if !plain { canvas.pushClip(SettingsImages.rounded(0, 0, w, w, min(16, side / 5) * s), false) }
            let look = GiftArt.Look(nft.gift)
            if !plain {
                if let look {
                    canvas.addStop(0, look.center.canvas)
                    canvas.addStop(1, look.edge.canvas)
                    canvas.fillRadialGradient(center: 0, 0, radius: 1, origin: 0, 0, Matrix(w * 0.7, 0, 0, w * 0.7, w / 2, w / 2))
                } else {
                    let box = PathBuilder()
                    box.rect(0, 0, w, w)
                    canvas.fillPath(box, false, (icons.palette.iconTint("surface") ?? icons.palette["grayBackground"]).canvas)
                }
            }
            if ready, let picture = pictures[address] ?? nil {
                let share = look != nil && !plain ? 0.72 : 1, k = w * share / Double(picture.width)
                canvas.drawBitmap(picture, Matrix(k, 0, 0, k, w * (1 - share) / 2, w * (1 - share) / 2), alpha: 1, smooth: true)
            }
            if !plain { canvas.popClip() }
        }
    }

    // MARK: - Text

    private struct Line { var line: TextLine, width: Double }

    private func line(_ text: String, _ size: Double, _ weight: Int32, mono: Bool = false) -> Line? {
        guard !text.isEmpty, let layout = try? FontSystem.createTextLayout(text) else { return nil }
        let family = mono ? LoomShapedFont.monospacedSystemFont(ofSize: 12, weight: .regular).familyName : ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter"
        try? layout.addSpan(0, layout.length, family, Float(size), weight, false, 0, 0, 0)
        guard let made = try? layout.createLine(0, layout.length) else { return nil }
        return Line(line: made, width: Double(made.width))
    }

    private func write(_ canvas: Canvas, _ line: Line, _ x: Double, _ baseline: Double, _ color: RGBA) {
        for run in 0..<8 { canvas.drawRun(line.line, run, Matrix(1, 0, 0, 1, x, baseline), color.canvas) }
    }

    // MARK: - The card (WalletCardView)

    func card(_ card: WalletCard, _ design: WalletCardDesign, width: Double, height: Double, _ scale: Double) -> LoomCGImage? {
        guard width > 40 else { return nil }
        return draw(width, height, scale) { canvas, s in
            let w = width * s, h = height * s, u = w / 370
            canvas.pushClip(SettingsImages.rounded(0, 0, w, h, 20 * width / 336 * s), false)
            background(canvas, design, w, h, u)
            icon(canvas, 1, "icon.wallet.Wallet_CardGram", 38 * u, 94 * u, side: 36 * u)
            // The balance shrinks to fit before the address.
            let (whole, fraction) = WalletMoney.parts(card.balance)
            var big = 48.0
            func pieces() -> [Line?] { [line(whole, big * u, 700), line(fraction, big * 0.66 * u, 700), line(card.unit, big * 0.42 * u, 600)] }
            var text = pieces()
            func total() -> Double { text.reduce(0) { $0 + ($1?.width ?? 0) } + 5 * u }
            while total() > 238 * u, big > 20 { big -= 2; text = pieces() }
            var x = 62 * u
            let baseline = (94 + big * 0.35) * u
            for (i, piece) in text.enumerated() {
                guard let piece else { continue }
                if i == 2 { x += 5 * u }
                write(canvas, piece, x, baseline, RGBA.white.withAlpha(i == 2 ? 0.75 : 1))
                x += piece.width
            }
            if let fiat = line(card.fiat, 16 * u, 500) { write(canvas, fiat, 24 * u, 137 * u, RGBA.white.withAlpha(0.75)) }
            var name = card.name.uppercased(), label = line(name, 13 * u, 600)
            while let width = label?.width, width > 220 * u, name.count > 1 { name = String(name.dropLast(2)) + "…"; label = line(name, 13 * u, 600) }
            if let label { write(canvas, label, 24 * u, 198 * u, RGBA.white.withAlpha(0.9)) }
            address(canvas, card.address, w, h, u)
        }
    }

    /// Two lines of the address down the right edge.
    private func address(_ canvas: Canvas, _ address: String, _ w: Double, _ h: Double, _ u: Double) {
        let groups = Self.groups(address.uppercased())
        let rows = [groups.prefix(6), groups.dropFirst(6)].map { $0.joined(separator: " ") }
        for (i, row) in rows.enumerated() {
            guard let made = line(row, 11 * u, 600, mono: true) else { continue }
            let x = w - (22 - Double(i) * 14 + 7) * u, y = (h - made.width) / 2
            for run in 0..<8 { canvas.drawRun(made.line, run, Matrix(0, 1, -1, 0, x, y), RGBA.white.withAlpha(0.5).canvas) }
        }
    }

    static func groups(_ address: String) -> [String] {
        let letters = Array(address)
        return stride(from: 0, to: letters.count, by: 4).map { String(letters[$0..<min($0 + 4, letters.count)]) }
    }

    private func background(_ canvas: Canvas, _ design: WalletCardDesign, _ w: Double, _ h: Double, _ u: Double) {
        guard !design.colors.isEmpty else {
            canvas.addStop(0, RGBA(hex: 0x0088ff).canvas)
            canvas.addStop(1, RGBA(hex: 0x2aa3ff).canvas)
            canvas.fillLinearGradient(0, 0, w, h)
            for (x, y, r) in [(0.95, 0.05, 210.0), (0.1, 1.05, 170.0)] { glow(canvas, x * w, y * h, r * u, RGBA(hex: 0x6ddcff).withAlpha(0.6)) }
            return
        }
        for (i, color) in design.colors.enumerated() { canvas.addStop(Double(i) / Double(design.colors.count - 1), color.canvas) }
        canvas.fillLinearGradient(0, 0, w, h)
        let thin = Canvas.StrokeStyle(width: u, cap: .butt, join: .miter, miter: 4, dashes: [], phase: 0)
        switch design.pattern {
        case .none: break
        case .lines:
            let path = PathBuilder()
            for x in stride(from: -h, to: w, by: 18 * u) { path.moveTo(x, h); path.lineTo(x + h, 0) }
            canvas.strokePath(path, design.accent.withAlpha(0.22).canvas, thin, .identity)
            canvas.strokePath(SettingsImages.rounded(w - 150 * u, -60 * u, 220 * u, 220 * u, 110 * u), design.accent.withAlpha(0.55).canvas,
                              Canvas.StrokeStyle(width: 1.5 * u, cap: .butt, join: .miter, miter: 4, dashes: [], phase: 0), .identity)
        case .glow:
            for (i, place) in [(0.2, 0.25), (0.85, 0.8), (0.6, 0.1)].enumerated() { glow(canvas, place.0 * w, place.1 * h, 170 * u, design.colors[i % design.colors.count].withAlpha(0.85)) }
        case .waves:
            let path = PathBuilder()
            for y in stride(from: 0, to: h + 20 * u, by: 9 * u) {
                path.moveTo(0, y)
                for x in stride(from: 4 * u, to: w + 4 * u, by: 4 * u) { path.lineTo(x, y + sin(x / (34 * u)) * 6 * u) }
            }
            canvas.strokePath(path, design.accent.withAlpha(0.12).canvas, thin, .identity)
        }
        if !design.sticker.isEmpty, let sticker = Self.sticker(design.sticker) {
            let k = 0.66 * u * 512 / Double(sticker.width)
            canvas.drawBitmap(sticker, Matrix(k, 0, 0, k, 40 * u - 3 * 0.66 * u, 74 * u - 102 * 0.66 * u), alpha: 1, smooth: true)
        }
    }

    private func glow(_ canvas: Canvas, _ x: Double, _ y: Double, _ radius: Double, _ color: RGBA) {
        canvas.addStop(0, color.canvas)
        canvas.addStop(1, color.withAlpha(0).canvas)
        canvas.fillRadialGradient(center: 0, 0, radius: 1, origin: 0, 0, Matrix(radius, 0, 0, radius, x, y))
    }

    private static func sticker(_ name: String) -> Bitmap? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Mac/Images"), let data = try? Data(contentsOf: url),
              let (pixels, w, h) = StickerPixels.decode([UInt8](data)) else { return nil }
        return Bitmap(bgra: pixels, width: w, height: h, stride: w * 4)
    }

    // MARK: - Receiving

    static func payload(_ address: String) -> String { "ton://transfer/" + address }

    /// The code in the card's blue on white, a Gram in its middle.
    private func qr(_ address: String) -> LoomCGImage? {
        guard !address.isEmpty, let code = QRCode.encode(Self.payload(address), correction: .medium) else { return nil }
        return draw(236, 236) { canvas, s in
            let module = floor(212 * s / Double(code.size)), origin = floor((236 * s - module * Double(code.size)) / 2)
            let cut = Int(ceil(Double(code.size) * 0.22)) | 1, start = (code.size - cut) / 2, ink = Self.blue.canvas
            func isFinder(_ x: Int, _ y: Int) -> Bool { (x < 7 && y < 7) || (x >= code.size - 7 && y < 7) || (x < 7 && y >= code.size - 7) }
            let dots = PathBuilder()
            for y in 0..<code.size {
                for x in 0..<code.size where code[x, y] && !isFinder(x, y) && !((start..<start + cut).contains(x) && (start..<start + cut).contains(y)) {
                    dots.rect(origin + Double(x) * module, origin + Double(y) * module, module, module)
                }
            }
            canvas.fillPath(dots, false, ink)
            for (x, y) in [(0, 0), (code.size - 7, 0), (0, code.size - 7)] {
                let px = origin + Double(x) * module, py = origin + Double(y) * module
                canvas.fillPath(SettingsImages.rounded(px, py, 7 * module, 7 * module, 2.2 * module), false, ink)
                canvas.fillPath(SettingsImages.rounded(px + module, py + module, 5 * module, 5 * module, 1.5 * module), false, RGBA.white.canvas)
                canvas.fillPath(SettingsImages.rounded(px + 2 * module, py + 2 * module, 3 * module, 3 * module, module), false, ink)
            }
            icon(canvas, s, "icon.wallet.Wallet_QrGram", 118, 118, side: Double(cut) * module / s * 0.72, tint: Self.blue)
        }
    }

    /// The address twice around the white card.
    func ring(_ address: String, _ scale: Double) -> LoomCGImage? {
        guard !address.isEmpty else { return nil }
        let text = Array(String(repeating: "· " + Self.groups(address.uppercased()).joined(separator: " ") + " ", count: 2))
        return draw(332, 344, scale) { canvas, s in
            // A rounded rectangle 14 points around the card of 256 × 288, clockwise from the middle of its top.
            let w = 284.0, h = 316.0, r = 34.0, x0 = (332 - w) / 2, y0 = (344 - h) / 2
            let arc = Double.pi * r / 2, sides = [w / 2 - r, arc, h - 2 * r, arc, w - 2 * r, arc, h - 2 * r, arc, w / 2 - r]
            let length = sides.reduce(0, +), step = length / Double(text.count)
            let size = max(8, min(11, w / 31)) * 1.2
            var glyphs: [Character: Line] = [:]
            func place(_ at: Double) -> (x: Double, y: Double, angle: Double) {
                var rest = at
                func corner(_ cx: Double, _ cy: Double, _ from: Double) -> (Double, Double, Double) { let a = from + rest / r; return (cx + cos(a) * r, cy + sin(a) * r, a + .pi / 2) }
                for (i, side) in sides.enumerated() {
                    if rest > side, i < sides.count - 1 { rest -= side; continue }
                    switch i {
                    case 0: return (x0 + w / 2 + rest, y0, 0)
                    case 1: return corner(x0 + w - r, y0 + r, -.pi / 2)
                    case 2: return (x0 + w, y0 + r + rest, .pi / 2)
                    case 3: return corner(x0 + w - r, y0 + h - r, 0)
                    case 4: return (x0 + w - r - rest, y0 + h, .pi)
                    case 5: return corner(x0 + r, y0 + h - r, .pi / 2)
                    case 6: return (x0, y0 + h - r - rest, .pi * 1.5)
                    case 7: return corner(x0 + r, y0 + r, .pi)
                    default: return (x0 + r + rest, y0, 0)
                    }
                }
                return (x0, y0, 0)
            }
            for (i, letter) in text.enumerated() where letter != " " {
                if glyphs[letter] == nil { glyphs[letter] = line(String(letter), size * s, 600, mono: true) }
                guard let glyph = glyphs[letter] else { continue }
                let at = place((Double(i) + 0.5) * step), c = cos(at.angle), n = sin(at.angle), dx = -glyph.width / 2, dy = size * 0.35 * s
                for run in 0..<4 { canvas.drawRun(glyph.line, run, Matrix(c, n, -n, c, at.x * s + c * dx - n * dy, at.y * s + n * dx + c * dy), RGBA(hex: 0x0052b3).withAlpha(0.48).canvas) }
            }
        }
    }
}

/// A `Media` place that shows a picture drawn for its size, again when the wallet or the theme changes.
final class WalletPictureLayer: LoomHostedLayer {
    let layer = LoomCALayer()
    private let draw: (Double, Double, Double) -> LoomCGImage?
    private var size = CGSize.zero, scale: CGFloat = 1

    init(_ draw: @escaping (Double, Double, Double) -> LoomCGImage?) { self.draw = draw }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        guard size != self.size || scale != self.scale else { return }
        self.size = size
        self.scale = scale
        refresh()
    }

    func refresh() {
        guard size.width > 0, size.height > 0 else { return }
        layer.contentsGravity = .resize
        layer.contentsScale = scale
        layer.contents = draw(Double(size.width), Double(size.height), Double(scale))
    }
}
