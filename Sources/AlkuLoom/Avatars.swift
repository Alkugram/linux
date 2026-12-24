import AlkuCore
import AlkuTheme
import Foundation
import LoomLinux
import LoomUICore
import TDClient

/// Round avatars as Telegram for macOS draws them: the photo when TDLib has it, otherwise the initials on the
/// palette's two-colour gradient for the peer's accent colour (`ColorPalette.peerColors`).
public final class Avatars {
    private let account: Account
    private var palette: Palette
    var isMonochrome: Bool { palette.isMonochrome }

    /// Another palette: the placeholder gradients are drawn again.
    public func setPalette(_ palette: Palette) {
        self.palette = palette
        cache.removeAll()
    }
    let scale: Double
    private var cache: [String: LoomCGImage] = [:]
    private var requested = Set<Int64>()
    private var downloaded: [Int64: String] = [:]
    /// Called when a photo finished downloading, so rows can name the new image.
    public var onChange: (() -> Void)?

    public init(account: Account, palette: Palette, scale: Double) {
        self.account = account
        self.palette = palette
        self.scale = scale
    }

    /// The image name a row uses for this chat. It changes when the photo arrives, so Loom asks again.
    public func name(for chat: ChatSummary, size: Int = 50) -> String {
        if chat.id == account.store.myId { return "avatar:saved:\(size)" }
        if let file = chat.photo?.object("small"), let path = path(file) {
            return "avatar:photo:\(size):\(path)"
        }
        let accent = AccountColors(account.store).builtIn(Int(chat.raw.int("accent_color_id") ?? (chat.id % 7)))
        return "avatar:letters:\(size):\(accent):\(Avatars.initials(chat.title))"
    }

    /// The image name for a user, as message senders show them.
    public func name(forUser user: UserSummary?, id: Int64, size: Int = 36) -> String {
        if let file = user?.raw.object("profile_photo")?.object("small"), let path = path(file) {
            return "avatar:photo:\(size):\(path)"
        }
        let accent = AccountColors(account.store).builtIn(Int(user?.raw.int("accent_color_id") ?? (id % 7)))
        return "avatar:letters:\(size):\(accent):\(Avatars.initials(user?.name ?? "?"))"
    }

    /// A round picture from any photo file; nil until it is here.
    public func photoName(_ file: TDObject, size: Int) -> String? { path(file).map { "avatar:photo:\(size):\($0)" } }

    /// The image name for a chat known only by a link: its title, accent colour and chatPhotoInfo.
    public func name(title: String, accent: Int64, photo: TDObject?, size: Int) -> String {
        if let file = photo?.object("small"), let path = path(file) { return "avatar:photo:\(size):\(path)" }
        return "avatar:letters:\(size):\(accent):\(Avatars.initials(title))"
    }

    /// A community's: the same with a forum's rounded corners.
    public func communityName(title: String, photo: TDObject?, size: Int) -> String {
        name(title: title, accent: 0, photo: photo, size: size).replacingFirst(":\(size):", with: ":\(size)r:")
    }

    /// Initials alone, for someone known by name only (a hidden author).
    public func name(letters title: String, size: Int = 36) -> String { "avatar:letters:\(size):0:\(Avatars.initials(title))" }

    /// A kind of chats where peers are listed ("contacts", "newChats", …).
    public static func name(kind: String, size: Int) -> String { "avatar:kind:\(size):\(kind)" }

    /// A photo's file, asked for when it is not here (`onChange` tells).
    func path(_ file: TDObject) -> String? {
        if let path = localPath(file) { return path }
        guard let id = file.int("id") else { return nil }
        if let path = downloaded[id] { return path }
        download(id)
        return nil
    }

    private func localPath(_ file: TDObject) -> String? {
        guard let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty else { return nil }
        return path
    }

    private func download(_ fileId: Int64) {
        guard requested.insert(fileId).inserted else { return }
        account.client.send(TDObject("downloadFile", ["file_id": fileId, "priority": 1, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
            guard let self, let path = self.localPath(file) else { return }
            self.downloaded[fileId] = path
            self.onChange?()
        }
    }

    static func ellipse(_ path: PathBuilder, _ d: Double) {
        let r = d / 2, k = 0.5522847498 * r
        path.moveTo(d, r)
        path.cubicTo(d, r + k, r + k, d, r, d)
        path.cubicTo(r - k, d, 0, r + k, 0, r)
        path.cubicTo(0, r - k, r - k, 0, r, 0)
        path.cubicTo(r + k, 0, d, r - k, d, r)
        path.close()
    }

    static func initials(_ title: String) -> String {
        let words = title.split(whereSeparator: { $0.isWhitespace }).filter { $0.first?.isLetter == true || $0.first?.isNumber == true }
        let letters = words.prefix(2).compactMap { $0.first }.map { String($0).uppercased() }
        return letters.joined()
    }

    public func image(_ name: String) -> LoomCGImage? {
        if let image = cache[name] { return image }
        guard let (canvas, side) = draw(name), let image = LoomCGImage.bgra(canvas.pixels(), width: side, height: side) else { return nil }
        cache[name] = image
        return image
    }

    /// A chat's avatar as a PNG file in `directory` (desktop notifications show it, branch mac4-desktop); written again
    /// when the picture changes.
    public func pngFile(for chat: ChatSummary, in directory: URL, size: Int = 64) -> String? {
        let name = self.name(for: chat, size: size)
        let url = directory.appendingPathComponent("\(chat.id)-\(UInt32(truncatingIfNeeded: name.hashValue)).png")
        if FileManager.default.fileExists(atPath: url.path) { return url.path }
        guard let (canvas, _) = draw(name) else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let old = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            for file in old where file.hasPrefix("\(chat.id)-") { try? FileManager.default.removeItem(at: directory.appendingPathComponent(file)) }
        }
        guard (try? Data(canvas.png()).write(to: url)) != nil else { return nil }
        return url.path
    }

    private func draw(_ name: String) -> (Canvas, Int)? {
        let parts = name.split(separator: ":", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, let points = Double(parts[2].filter { $0 != "r" && $0 != "f" }) else { return nil }
        let side = Int((points * scale).rounded())
        guard let canvas = Canvas(width: side, height: side) else { return nil }
        let circle = PathBuilder()
        // "tile": a file's or link's coloured square (the shared media's rows round it).
        if parts[1] == "tile" {
            Avatars.rounded(circle, Double(side), radius: Double(side) * 0.2)
        } else if parts[2].hasSuffix("r") {
            Avatars.rounded(circle, Double(side), radius: Double(side) * 0.3)
        } else if parts[2].hasSuffix("f") {
            // A forum's in the chat list (PeerAvatarImage: a third of its height).
            Avatars.rounded(circle, Double(side), radius: floor(points / 3) * scale)
        } else { Avatars.ellipse(circle, Double(side)) }
        canvas.pushClip(circle, false)
        switch parts[1] {
        case "photo":
            let path = parts.count > 3 ? parts[3...].joined(separator: ":") : ""
            guard let data = FileManager.default.contents(atPath: path), let decoded = ImageCodec.decode([UInt8](data)),
                  let bitmap = Bitmap(bgra: decoded.bgra, width: decoded.width, height: decoded.height, stride: decoded.width * 4) else {
                canvas.popClip()
                return nil
            }
            let s = Double(side) / Double(min(decoded.width, decoded.height))
            canvas.drawBitmap(bitmap, Matrix(s, 0, 0, s, 0, 0), alpha: 1, smooth: true)
        case "saved":
            gradient(canvas, side, top: palette["peerAvatarBlueTop"], bottom: palette["peerAvatarBlueBottom"])
            bookmark(canvas, side)
        case "repost":
            // TelegramStoryRepostPeerObject: the first row when a story is shared.
            gradient(canvas, side, top: palette["peerAvatarBlueTop"], bottom: palette["peerAvatarBlueBottom"])
            glyph(canvas, side, "icon.story.repost", part: 0.75)
        case "notes", "hidden":
            // Saved Messages by chat: the user's own notes, and authors who hide themselves.
            let name = parts[1] == "notes" ? ("Blue", "icon.avatarMyNotes") : ("Violet", "icon.avatarAuthorHidden")
            gradient(canvas, side, top: palette["peerAvatar\(name.0)Top"], bottom: palette["peerAvatar\(name.0)Bottom"])
            glyph(canvas, side, name.1, points: points)
        case "kind":
            // TelegramFilterCategory.icon: 24 points of 30.
            let name = parts.count > 3 ? parts[3] : "", index = ["contacts": 5, "nonContacts": 1, "channels": 0, "bots": 6][name] ?? 2
            let colors = peerColors(index)
            gradient(canvas, side, top: colors.top, bottom: colors.bottom)
            glyph(canvas, side, "icon.category." + name, points: points, part: 0.8)
        default:
            let accent = Int(parts.count > 3 ? parts[3] : "0") ?? 0
            let text = parts.count > 4 ? parts[4] : ""
            let colors = peerColors(accent)
            gradient(canvas, side, top: colors.top, bottom: colors.bottom)
            letters(canvas, side, text, points: parts[1] == "tile" ? points * (text.count > 3 ? 0.6 : 0.8) : points)
        }
        canvas.popClip()
        return (canvas, side)
    }

    /// A square with round corners.
    static func rounded(_ path: PathBuilder, _ s: Double, radius r: Double) {
        let k = r * 0.4477
        path.moveTo(r, 0); path.lineTo(s - r, 0); path.cubicTo(s - k, 0, s, k, s, r)
        path.lineTo(s, s - r); path.cubicTo(s, s - k, s - k, s, s - r, s)
        path.lineTo(r, s); path.cubicTo(k, s, 0, s - k, 0, s - r)
        path.lineTo(0, r); path.cubicTo(0, k, k, 0, r, 0)
        path.close()
    }

    // MARK: - The auto-delete timer's badge (ChatListTimerBadge.swift)

    /// "chatlist-timer:<chat id>:<text>": a 21-point disc in the avatar's own corner colour, more saturated, with the
    /// time and a ring, solid on the left and dashed on the right.
    public func timerBadge(_ name: String) -> LoomCGImage? {
        let parts = name.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3, let id = Int64(parts[1]), let chat = account.store.chats[id] else { return nil }
        let avatar = self.name(for: chat)
        let key = "timer:\(parts[2]):\(avatar)"
        if let image = cache[key] { return image }
        guard let (source, size) = draw(avatar) else { return nil }
        // The Mac blurs the corner until one colour is left; its average is that colour.
        let bytes = source.pixels()
        var sum = (0.0, 0.0, 0.0, 0.0)
        for y in (size * 6 / 10)..<size { for x in (size * 6 / 10)..<size {
            let i = (y * size + x) * 4
            sum.0 += Double(bytes[i + 2]); sum.1 += Double(bytes[i + 1]); sum.2 += Double(bytes[i]); sum.3 += Double(bytes[i + 3])
        } }
        guard sum.3 > 0 else { return nil }
        let (r, g, b) = (sum.0 / sum.3, sum.1 / sum.3, sum.2 / sum.3)
        let gray = 0.3086 * r + 0.6094 * g + 0.0820 * b
        func vivid(_ v: Double) -> Double { max(0, min(1, (gray + (v - gray) * 1.7) * 0.94)) }
        let points = 21.0, side = Int((points * scale).rounded()), d = Double(side)
        guard let canvas = Canvas(width: side, height: side) else { return nil }
        let circle = PathBuilder()
        Avatars.ellipse(circle, d)
        canvas.fillPath(circle, false, RGBA(vivid(r), vivid(g), vivid(b)).canvas)
        // The largest bold size from 10 down that fits in 11 points.
        var points10 = 10.0
        while let layout = try? FontSystem.createTextLayout(parts[2]) {
            try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(points10 * scale), 700, false, 0, 0, 0)
            guard let line = try? layout.createLine(0, layout.length) else { break }
            if Double(line.width) > (points - 10) * scale, points10 > 2 { points10 -= 1; continue }
            let y = (d + Double(line.ascent) * 0.76) / 2
            for run in 0..<4 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, (d - Double(line.width)) / 2, y), LoomLinux.Color(r: 1, g: 1, b: 1, a: 1)) }
            break
        }
        var pixels = canvas.pixels()
        let radius = (points / 2 - 2.75) * scale, half = 0.75 * scale, section = Double.pi / 11
        for y in 0..<side { for x in 0..<side {
            let dx = Double(x) + 0.5 - d / 2, dy = Double(y) + 0.5 - d / 2
            var cover = max(0, min(1, half + 0.5 - abs((dx * dx + dy * dy).squareRoot() - radius)))
            if dx > 0 {
                // From the bottom round to the top: dashes of three quarters of a section, every other section.
                let angle = Double.pi / 2 - atan2(dy, dx)
                let inside = stride(from: 1.0, to: 10, by: 2).contains { angle >= ($0 + 0.15) * section && angle <= ($0 + 0.9) * section }
                if !inside { cover = 0 }
            }
            guard cover > 0 else { continue }
            let i = (y * side + x) * 4
            for c in 0..<4 { pixels[i + c] = UInt8(min(255, Double(pixels[i + c]) * (1 - cover) + 255 * cover)) }
        } }
        guard let image = LoomCGImage.bgra(pixels, width: side, height: side) else { return nil }
        cache[key] = image
        return image
    }

    private func peerColors(_ index: Int) -> (top: RGBA, bottom: RGBA) {
        let names = ["Red", "Orange", "Violet", "Green", "Cyan", "Blue", "Pink"]
        let name = names[abs(index) % names.count]
        return (palette["peerAvatar\(name)Top"], palette["peerAvatar\(name)Bottom"])
    }

    private func gradient(_ canvas: Canvas, _ side: Int, top: RGBA, bottom: RGBA) {
        canvas.addStop(0, top.canvas)
        canvas.addStop(1, bottom.canvas)
        canvas.fillLinearGradient(0, 0, 0, Double(side))
    }

    private func letters(_ canvas: Canvas, _ side: Int, _ text: String, points: Double) {
        guard !text.isEmpty, let layout = try? FontSystem.createTextLayout(text) else { return }
        let size = Float(points * 0.4 * scale)
        try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", size, 500, false, 0, 0, 0)
        guard let line = try? layout.createLine(0, layout.length) else { return }
        let x = (Double(side) - Double(line.width)) / 2
        let y = (Double(side) + Double(line.ascent) - Double(line.descent)) / 2
        for run in 0..<8 {
            canvas.drawRun(line, run, Matrix(1, 0, 0, 1, x, y), LoomLinux.Color(r: 1, g: 1, b: 1, a: 1))
        }
    }

    /// One of the Mac's white glyphs, as large as the Mac draws them.
    private func glyph(_ canvas: Canvas, _ side: Int, _ name: String, points: Double = 0, part: Double = 0.9) {
        guard let url = Bundle.module.url(forResource: name + "@2x", withExtension: "png", subdirectory: "Icons"), let data = try? Data(contentsOf: url),
              let decoded = ImageCodec.decode([UInt8](data)),
              let bitmap = Bitmap(bgra: decoded.bgra, width: decoded.width, height: decoded.height, stride: decoded.width * 4) else { return }
        let s = Double(side) * part / Double(max(decoded.width, decoded.height))
        canvas.drawBitmap(bitmap, Matrix(s, 0, 0, s, (Double(side) - Double(decoded.width) * s) / 2, (Double(side) - Double(decoded.height) * s) / 2), alpha: 1, smooth: true)
    }

    /// The Saved Messages bookmark, drawn as the Mac's white glyph roughly is.
    private func bookmark(_ canvas: Canvas, _ side: Int) {
        let s = Double(side) / 50
        let path = PathBuilder()
        path.moveTo(18 * s, 14 * s)
        path.lineTo(32 * s, 14 * s)
        path.lineTo(32 * s, 36 * s)
        path.lineTo(25 * s, 30.5 * s)
        path.lineTo(18 * s, 36 * s)
        path.close()
        canvas.fillPath(path, false, LoomLinux.Color(r: 1, g: 1, b: 1, a: 1))
    }
}
