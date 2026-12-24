import AlkuCore
import AlkuTheme
import Foundation
import LoomLinux
import TDClient

/// Something laid on a story's canvas: a sticker, an emoji, or an area people can click (the Mac's EditImageCanvasEntity
/// with its Reaction, Link, Location and Weather). Its own space has the middle at 0 and is measured in `StoryPlace.photo`.
public struct StoryElement: Equatable, Codable, Identifiable {
    public enum Look: String, Codable, CaseIterable { case white, black, clear }

    /// A picture from a sticker's file; an animated one stands still at its first frame.
    public struct Sticker: Equatable, Codable {
        public var path: String
        /// TDLib's id of the file: only in the run of the program it came from, so a draft does not keep it.
        public var file: Int?
        /// Drawn in one colour, as emoji that take the text's.
        public var isMask = false
        private enum CodingKeys: String, CodingKey { case path, isMask }

        public init(path: String, file: Int? = nil, isMask: Bool = false) {
            self.path = path
            self.file = file
            self.isMask = isMask
        }
    }

    public enum Content: Equatable, Codable {
        case sticker(Sticker)
        case emoji(String)
        case link(url: String, title: String)
        case place(latitude: Double, longitude: Double, title: String)
        /// The key of a MessageReactions; a custom one with its picture.
        case reaction(key: String, Sticker?)
        case weather(temperature: Double, emoji: String)
        case message(chat: Int64, message: Int64, title: String, text: String)
        /// `color`: its backdrop's.
        case gift(name: String, title: String, detail: String, color: Int, Sticker?)
    }

    public var id: Int
    public var content: Content
    /// 0 to 1 of the canvas.
    public var center = CGPoint(x: 0.5, y: 0.5)
    public var scale = 1.0
    /// Radians, clockwise.
    public var rotation = 0.0
    public var mirrored = false
    public var look = Look.white

    public init(id: Int, _ content: Content) {
        self.id = id
        self.content = content
    }

    enum Kind { case picture, link, place, reaction, weather, message, gift }
    var kind: Kind {
        switch content {
        case .sticker, .emoji: return .picture
        case .link: return .link
        case .place: return .place
        case .reaction: return .reaction
        case .weather: return .weather
        case .message: return .message
        case .gift: return .gift
        }
    }

    /// The viewer draws these itself: with the number of reactions, moving.
    var isDrawnByViewer: Bool { kind == .reaction || kind == .weather }
    var hasLooks: Bool { [.link, .place, .reaction, .weather, .message].contains(kind) }

    mutating func nextLook() {
        let all: [Look] = kind == .reaction || kind == .message ? [.white, .black] : Look.allCases
        look = all[((all.firstIndex(of: look) ?? 0) + 1) % all.count]
    }

    var sticker: Sticker? {
        get {
            switch content {
            case let .sticker(sticker): return sticker
            case let .reaction(_, sticker): return sticker
            case let .gift(_, _, _, _, sticker): return sticker
            default: return nil
            }
        }
        set {
            switch content {
            case .sticker: if let newValue { content = .sticker(newValue) }
            case let .reaction(key, _): content = .reaction(key: key, newValue)
            case let .gift(name, title, detail, color, _): content = .gift(name: name, title: title, detail: detail, color: color, newValue)
            default: break
            }
        }
    }

    // MARK: Where it is

    private static let canvas = StoryPlace.photo
    /// From its own space to the canvas's pixels.
    var matrix: Matrix {
        let c = cos(rotation) * scale, s = sin(rotation) * scale, f = mirrored ? -1.0 : 1.0
        return Matrix(c * f, s * f, -s, c, Double(center.x) * Double(Self.canvas.width), Double(center.y) * Double(Self.canvas.height))
    }

    var box: CGRect {
        let size = StoryElementArt.size(self)
        return CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    }

    /// Whether a place of the canvas (0 to 1) is on it; `slack` in canvas pixels.
    func contains(_ point: CGPoint, slack: Double = 14) -> Bool {
        let own = matrix.inverse(CGPoint(x: point.x * Self.canvas.width, y: point.y * Self.canvas.height)), grow = slack / max(0.01, scale)
        return box.insetBy(dx: -grow, dy: -grow).contains(own)
    }

    /// TDLib's `inputStoryArea`; nil for pictures.
    var area: [String: Any]? {
        let type: [String: Any]
        switch content {
        case .sticker, .emoji: return nil
        case let .link(url, _): type = ["@type": "inputStoryAreaTypeLink", "url": url]
        case let .place(latitude, longitude, _):
            type = ["@type": "inputStoryAreaTypeLocation", "location": ["@type": "location", "latitude": latitude, "longitude": longitude] as [String: Any]]
        case let .reaction(key, _):
            type = ["@type": "inputStoryAreaTypeSuggestedReaction", "reaction_type": MessageReactions.type(key), "is_dark": look == .black, "is_flipped": mirrored]
        case let .weather(temperature, emoji):
            type = ["@type": "inputStoryAreaTypeWeather", "temperature": temperature, "emoji": emoji, "background_color": Int(Int32(bitPattern: look == .white ? 0xFFFFFFFF : look == .black ? 0xFF000000 : 0x51000000))]
        case let .message(chat, message, _, _): type = ["@type": "inputStoryAreaTypeMessage", "chat_id": chat, "message_id": message]
        case let .gift(name, _, _, _, _): type = ["@type": "inputStoryAreaTypeUpgradedGift", "gift_name": name]
        }
        let size = box.size, w = Double(Self.canvas.width), h = Double(Self.canvas.height)
        return ["@type": "inputStoryArea", "position": [
            "@type": "areaPosition", "x_percentage": Double(center.x) * 100, "y_percentage": Double(center.y) * 100, "width_percentage": size.width * scale / w * 100,
            "height_percentage": size.height * scale / h * 100, "rotation_angle": rotation * 180 / .pi,
            "corner_radius_percentage": kind == .reaction ? 0 : StoryElementArt.radius(self) / size.width * 100,
        ] as [String: Any], "type": type]
    }

    // MARK: Links

    /// An address as a link sticker takes it (EditImageCanvasLink.init), "" for none.
    public static func url(_ address: String) -> String {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return "" }
        let hasScheme = value.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil
        guard let parts = URLComponents(string: hasScheme ? value : "https://" + value), let scheme = parts.scheme?.lowercased(), ["https", "http", "tonsite"].contains(scheme),
              let host = parts.host, !host.isEmpty, host.contains(".") || scheme == "tonsite", parts.user == nil, parts.password == nil, let url = parts.url else { return "" }
        return url.absoluteString
    }
}

/// How the elements look: the Mac's EditImageCanvasBadge, Reaction and Weather with the fonts of Linux.
enum StoryElementArt {
    private static let side = 1920.0

    /// A line of text, cut with "…" at `limit`.
    struct Line {
        let line: TextLine
        var width: Double { Double(line.width) }

        init?(_ text: String, _ size: Double, weight: Int32 = 600, limit: Double = .infinity) {
            guard var line = Self.make(text, size, weight) else { return nil }
            var cut = text
            while Double(line.width) > limit, !cut.isEmpty {
                // Near the end at once, then a letter at a time.
                let over = Double(cut.count) * (1 - limit / Double(line.width))
                cut.removeLast(max(1, min(cut.count, Int(over))))
                guard let shorter = Self.make(cut + "…", size, weight) else { return nil }
                line = shorter
            }
            self.line = line
        }

        private static func make(_ text: String, _ size: Double, _ weight: Int32) -> TextLine? {
            guard let layout = try? FontSystem.createTextLayout(text), (try? layout.addSpan(0, layout.length, PaintText.family, Float(size), weight, false, 0, 0, 0)) != nil else { return nil }
            return (try? layout.createLine(0, layout.length)) ?? nil
        }

        /// `y`: the line's middle.
        func draw(_ canvas: Canvas, _ m: Matrix, x: Double, y: Double, _ color: Color) {
            guard let runs = try? line.runs() else { return }
            let place = Matrix(1, 0, 0, 1, x, y + (Double(line.ascent) - Double(line.descent)) / 2).then(m)
            for run in 0..<runs.count / 5 { canvas.drawRun(line, run, place, color) }
        }
    }

    // MARK: Sizes

    private struct Badge { var size: CGSize, icon: Double, iconX: Double, textX: Double, line: Line? }
    private static func badge(_ title: String, length: Int) -> Badge {
        let low = max(10, side * 0.025), high = side * 0.25
        let font = low + (high - low) * max(0.01, 0.07 - Double(max(0, length - 10)) / 100), height = ceil(font * 1.33)
        let icon = min(side * 76 / 1920, height * 0.6), x = icon * 0.3, text = x + icon + font * 0.18, end = font * 0.25
        let line = Line(title.uppercased(), font, limit: Double(StoryPlace.photo.width) * 0.88 - text - end)
        return Badge(size: CGSize(width: ceil(text + (line?.width ?? 0) + end), height: height), icon: icon, iconX: x, textX: text, line: line)
    }

    private static let weatherHeight = ceil(side * 0.055)
    private static func temperature(_ value: Double) -> Line? { Line("\(Int(value.rounded()))°C", weatherHeight * 0.69) }

    private struct Card { var size: CGSize, title: Line?, lines: [Line] }
    private static let cardWidth = 680.0, cardPad = 34.0
    private static func card(_ title: String, _ text: String) -> Card {
        // Words into lines, six at most.
        var lines: [String] = [], limit = cardWidth - cardPad * 2
        for part in text.split(separator: "\n", omittingEmptySubsequences: true) where lines.count < 7 {
            var now = ""
            for word in part.split(separator: " ") {
                let next = now.isEmpty ? String(word) : now + " " + word
                if !now.isEmpty, (Line(next, 38, weight: 400)?.width ?? 0) > limit { lines.append(now); now = String(word); if lines.count > 6 { break } } else { now = next }
            }
            lines.append(now)
        }
        if lines.count > 6 { lines = Array(lines[..<5]) + [lines[5] + "…"] }
        limit = cardWidth - cardPad * 2
        return Card(size: CGSize(width: cardWidth, height: cardPad * 2 + 46 + Double(lines.count) * 50 + (lines.isEmpty ? 0 : 8)), title: Line(title, 38, limit: limit), lines: lines.compactMap { Line($0, 38, weight: 400, limit: limit) })
    }

    static func size(_ e: StoryElement) -> CGSize {
        switch e.content {
        case let .sticker(sticker):
            guard let picture = StickerStill.picture(sticker) else { return CGSize(width: 420, height: 420) }
            let k = 420 / Double(max(picture.width, picture.height))
            return CGSize(width: Double(picture.width) * k, height: Double(picture.height) * k)
        case .emoji: return CGSize(width: 300, height: 300)
        case .reaction: return CGSize(width: 270, height: 270)
        case let .link(url, title): return badge(title.isEmpty ? shown(url) : title, length: url.count).size
        case let .place(_, _, title): return badge(title, length: title.count).size
        case let .weather(value, _):
            let h = weatherHeight
            return CGSize(width: ceil(h * (0.058 + 0.71 + 0.205 + 0.2) + (temperature(value)?.width ?? 0)), height: h)
        case let .message(_, _, title, text): return card(title, text).size
        case .gift: return CGSize(width: 440, height: 500)
        }
    }

    static func radius(_ e: StoryElement) -> Double {
        switch e.kind {
        case .link, .place: return Double(size(e).height) * 0.2
        case .weather: return weatherHeight * 0.17
        case .message: return 36
        case .gift: return 48
        default: return 0
        }
    }

    static func shown(_ url: String) -> String { url.range(of: "://").map { String(url[$0.upperBound...]) } ?? url }

    // MARK: Drawing

    /// `m` takes the canvas's pixels to those of `canvas`.
    static func draw(_ e: StoryElement, in canvas: Canvas, _ m: Matrix) {
        let own = e.matrix.then(m), box = e.box
        // Words are never mirrored.
        let straight = e.mirrored && e.kind != .picture ? Matrix(-1, 0, 0, 1, 0, 0).then(own) : own
        let white = Color(r: 1, g: 1, b: 1, a: 1), black = Color(r: 0, g: 0, b: 0, a: 1)
        let ink = e.look == .white ? black : white, back = e.look == .white ? white : e.look == .black ? black : Color(r: 0, g: 0, b: 0, a: 0.2)
        func plate(_ color: Color) {
            let out = Outline(straight)
            out.rounded(box, radius(e))
            canvas.fillPath(out.path, false, color)
        }
        switch e.content {
        case let .sticker(sticker): picture(sticker, in: box, canvas, own, tint: white)
        case let .emoji(text): emoji(text, side: Double(box.width), at: .zero, canvas, own)
        case let .link(url, title):
            plate(back)
            let blue = e.look == .white ? Paint.Ink(0x0A84FF).color() : e.look == .black ? Paint.Ink(0x64D2FF).color() : white
            words(badge(title.isEmpty ? shown(url) : title, length: url.count), "link", box, canvas, straight, icon: blue, text: blue)
        case let .place(_, _, title):
            plate(back)
            words(badge(title, length: title.count), "location", box, canvas, straight, icon: e.look == .white ? Paint.Ink(0x1C98E6).color() : e.look == .black ? Paint.Ink(0x4FAAFF).color() : white, text: ink)
        case let .reaction(key, sticker):
            let w = Double(box.width), cover = CGRect(x: -0.55 * w, y: -0.58 * w, width: 1.07 * w, height: 1.09 * w)
            if let bubble = PhotoEditorImages.icons?.pixels("icon.story." + (e.look == .black ? "areaDark" : "areaLight")).flatMap({ Bitmap(bgra: $0.pixels, width: $0.width, height: $0.height, stride: $0.width * 4) }) {
                lay(bubble, in: cover, canvas, own)
            }
            let inner = w * 0.65, at = CGPoint(x: -0.01 * w, y: -0.03 * w)
            if let sticker { picture(sticker, in: CGRect(x: Double(at.x) - inner / 2, y: Double(at.y) - inner / 2, width: inner, height: inner), canvas, straight, tint: e.look == .black ? white : black) }
            else { emoji(key, side: inner, at: at, canvas, straight) }
        case let .weather(value, sign):
            plate(back)
            let h = weatherHeight
            emoji(sign, side: h * 0.71 / CustomEmoji.inkShare, at: CGPoint(x: Double(box.minX) + h * 0.558, y: 0), canvas, straight)
            temperature(value)?.draw(canvas, straight, x: Double(box.minX) + h * (0.058 + 0.71 + 0.205), y: 0, ink)
        case let .message(_, _, title, text):
            plate(back)
            let card = card(title, text), x = Double(box.minX) + cardPad
            var y = Double(box.minY) + cardPad + 23
            card.title?.draw(canvas, straight, x: x, y: y, e.look == .white ? Paint.Ink(0x0A84FF).color() : Paint.Ink(0x64D2FF).color())
            y += 23 + 8 + 25
            for line in card.lines { line.draw(canvas, straight, x: x, y: y, ink); y += 50 }
        case let .gift(_, title, detail, color, sticker):
            plate(Paint.Ink(UInt32(truncatingIfNeeded: color)).color())
            if let sticker { picture(sticker, in: CGRect(x: -150, y: Double(box.minY) + 36, width: 300, height: 300), canvas, straight, tint: white) }
            if let line = Line(title, 42, weight: 700, limit: 392) { line.draw(canvas, straight, x: -line.width / 2, y: Double(box.maxY) - 108, white) }
            if let line = Line(detail, 32, weight: 400, limit: 392) { line.draw(canvas, straight, x: -line.width / 2, y: Double(box.maxY) - 58, Color(r: 1, g: 1, b: 1, a: 0.7)) }
        }
    }

    private static func words(_ badge: Badge, _ icon: String, _ box: CGRect, _ canvas: Canvas, _ m: Matrix, icon tint: Color, text: Color) {
        if let p = PhotoEditorImages.icons?.pixels("photoEditor." + icon),
           let mask = Bitmap(bgra: StickerPixels.repaint(p.pixels, RGBA(tint.r, tint.g, tint.b, tint.a)), width: p.width, height: p.height, stride: p.width * 4) {
            lay(mask, in: CGRect(x: Double(box.minX) + badge.iconX, y: -badge.icon / 2, width: badge.icon, height: badge.icon), canvas, m)
        }
        badge.line?.draw(canvas, m, x: Double(box.minX) + badge.textX, y: 0, text)
    }

    private static func lay(_ bitmap: Bitmap, in r: CGRect, _ canvas: Canvas, _ m: Matrix) {
        canvas.drawBitmap(bitmap, Matrix(Double(r.width) / Double(bitmap.width), 0, 0, Double(r.height) / Double(bitmap.height), Double(r.minX), Double(r.minY)).then(m), alpha: 1, smooth: true)
    }

    private static func picture(_ sticker: StoryElement.Sticker, in r: CGRect, _ canvas: Canvas, _ m: Matrix, tint: Color) {
        guard let still = StickerStill.picture(sticker) else { return }
        let pixels = sticker.isMask ? StickerPixels.repaint(still.pixels, RGBA(tint.r, tint.g, tint.b, tint.a)) : still.pixels
        guard let bitmap = Bitmap(bgra: pixels, width: still.width, height: still.height, stride: still.width * 4) else { return }
        let k = min(Double(r.width) / Double(still.width), Double(r.height) / Double(still.height)), w = Double(still.width) * k, h = Double(still.height) * k
        lay(bitmap, in: CGRect(x: Double(r.midX) - w / 2, y: Double(r.midY) - h / 2, width: w, height: h), canvas, m)
    }

    /// A system emoji whose face fills its square as Telegram's stickers do.
    private static func emoji(_ text: String, side: Double, at p: CGPoint, _ canvas: Canvas, _ m: Matrix) {
        guard let face = CustomEmoji.face else { return }
        let size = side * CustomEmoji.inkShare / Double(face.width)
        var shown = MessageReactions.display(text)
        // Without a selector some are plain signs of the text's font.
        if shown.unicodeScalars.count == 1, shown.unicodeScalars.first?.properties.isEmojiPresentation == false { shown += "\u{FE0F}" }
        guard let layout = try? FontSystem.createTextLayout(shown), (try? layout.addSpan(0, layout.length, PaintText.family, Float(size), 400, false, 0, 0, 0)) != nil,
              let line = (try? layout.createLine(0, layout.length)) ?? nil, let runs = try? line.runs() else { return }
        let place = Matrix(1, 0, 0, 1, Double(p.x) - Double(face.midX) * size, Double(p.y) - Double(face.midY) * size).then(m)
        for run in 0..<runs.count / 5 { canvas.drawRun(line, run, place, Color(r: 1, g: 1, b: 1, a: 1)) }
    }
}

/// First frames of stickers, read once. Any thread.
enum StickerStill {
    struct Picture { var pixels: [UInt8], width: Int, height: Int }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: Picture] = [:]

    static func picture(_ sticker: StoryElement.Sticker) -> Picture? {
        lock.lock()
        defer { lock.unlock() }
        if let picture = known[sticker.path] { return picture }
        guard let picture = read(sticker.path) else { return nil }
        if known.count > 40 { known.removeAll() }
        known[sticker.path] = picture
        return picture
    }

    private static func read(_ path: String) -> Picture? {
        if let data = FileManager.default.contents(atPath: path), !data.starts(with: [0x1f, 0x8b]), data.first != 0x7b, !data.starts(with: [0x1a, 0x45, 0xdf, 0xa3]) {
            return StickerPixels.decode([UInt8](data)).map { Picture(pixels: $0.0, width: $0.1, height: $0.2) }
        }
        guard let source = FrameSource(path: path) else { return nil }
        if source.isLottie {
            // Many begin with nothing on screen.
            for share in [0, 4, 2] {
                let pixels = source.render(frame: share == 0 ? 0 : source.frames / share, width: 512, height: 512)
                if stride(from: 3, to: pixels.count, by: 4).contains(where: { pixels[$0] > 200 }) || share == 2 { return Picture(pixels: pixels, width: 512, height: 512) }
            }
        }
        let k = 512 / Double(max(source.width, source.height)), w = max(1, Int(Double(source.width) * k)), h = max(1, Int(Double(source.height) * k))
        return source.next(width: w, height: h).map { Picture(pixels: $0.pixels, width: w, height: h) }
    }
}
