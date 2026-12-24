import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The small pictures in front of a message's words in the chat list (ChatListMediaPreview.swift): photos, videos and
/// GIFs, up to three of an album. TDLib names only an album's last message, so the others are read once.
public final class ChatListPreviews {
    public static let key = "chatlist-preview"
    static let limit = 3
    private let account: Account
    private let scale: Double
    /// Off for invented data: nothing is asked of TDLib then, albums aside.
    public var loadsFromServer = true
    public var onChange: (() -> Void)?
    private var paths: [Int64: String] = [:]
    private var requested = Set<Int64>()
    private var albums: [String: (last: Int64, messages: [TDObject])] = [:]
    private var images: [String: LoomCGImage] = [:]

    public init(account: Account, scale: Double) {
        self.account = account
        self.scale = scale
    }

    /// The album `last` ends, in its order; the message alone otherwise or until the rest is here.
    func messages(_ last: TDObject) -> [TDObject] {
        guard let chat = last.int("chat_id"), let id = last.int("id"), let album = last.int("media_album_id"), album != 0 else { return [last] }
        let key = "\(chat):\(album)"
        // The last one itself may have been edited since.
        if let known = albums[key], known.last == id { return known.messages.isEmpty ? [last] : known.messages.dropLast() + [last] }
        if albums.count > 400 { albums.removeAll() }
        albums[key] = (id, [])
        account.client.send(TDObject("getChatHistory", ["chat_id": chat, "from_message_id": id, "offset": 0, "limit": 10, "only_local": false])) { [weak self] result in
            guard let self, self.albums[key]?.last == id else { return }
            let found = result.objects("messages").filter { $0.int("media_album_id") == album && ($0.int("id") ?? 0) < id }.sorted { ($0.int("id") ?? 0) < ($1.int("id") ?? 0) }
            guard !found.isEmpty else { return }
            self.albums[key] = (id, found + [last])
            self.onChange?()
        }
        return [last]
    }

    private static let pictured: Set<String> = ["messagePhoto", "messageVideo", "messageAnimation", "messagePaidMedia"]

    /// chatListPreviewMedia's records.
    func records(_ messages: [TDObject]) -> [Value] {
        var result: [Value] = []
        func add(_ media: TDObject?, play: Bool, protected: Bool, spoiler: Bool = false) {
            guard result.count < Self.limit, let media, let name = name(media) else { return }
            result.append(.record(["image": .string(name), "play": .bool(play), "protected": .bool(protected), "spoiler": .bool(spoiler)]))
        }
        let mayWait = Lockdown.mayWait
        for message in messages {
            guard let content = message.object("content"), Self.pictured.contains(content.type), !mayWait || !Lockdown.waits(HistoryMessage(message), account.store) else { continue }
            let kept = !message.bool("can_be_saved") && message["can_be_saved"] != nil
            switch content.type {
            case "messagePhoto", "messageVideo", "messageAnimation":
                guard !content.bool("has_spoiler"), !content.bool("is_secret"), message.object("self_destruct_type") == nil else { continue }
                if content.type == "messagePhoto" { add(content.object("photo"), play: false, protected: kept) }
                else if content.type == "messageVideo" { add(content.object("cover") ?? content.object("video"), play: true, protected: kept) }
                else { add(content.object("animation"), play: false, protected: kept) }
            case "messagePaidMedia":
                for item in content.objects("media") {
                    switch item.type {
                    case "paidMediaPhoto": add(item.object("photo"), play: false, protected: true)
                    case "paidMediaVideo": add(item.object("cover") ?? item.object("video"), play: true, protected: true)
                    case "paidMediaPreview": add(item, play: false, protected: true, spoiler: true)
                    default: break
                    }
                }
            default: break
            }
        }
        return result
    }

    /// The picture's name: a small file once it is here (asked for otherwise), the tiny picture inside the message until then.
    private func name(_ media: TDObject) -> String? {
        var files: [TDObject] = []
        if media.type == "photo" {
            // The smallest that fills 16 points.
            let sizes = media.objects("sizes").sorted { ($0.int("width") ?? 0) * ($0.int("height") ?? 0) < ($1.int("width") ?? 0) * ($1.int("height") ?? 0) }
            let need = Int64(16 * scale)
            let fit = sizes.filter { min($0.int("width") ?? 0, $0.int("height") ?? 0) >= need }
            files = (fit.isEmpty ? sizes.suffix(1) : fit).compactMap { $0.object("photo") }
        } else if let thumbnail = media.object("thumbnail"), ["thumbnailFormatJpeg", "thumbnailFormatPng", "thumbnailFormatWebp"].contains(thumbnail.object("format")?.type ?? "") {
            files = [thumbnail.object("file")].compactMap { $0 }
        }
        for file in files { if let path = path(file) { return "\(Self.key):f:\(path)" } }
        if let first = files.first { download(first) }
        if let mini = media.object("minithumbnail")?.string("data"), !mini.isEmpty { return "\(Self.key):m:\(mini)" }
        return files.isEmpty ? nil : "\(Self.key):wait"
    }

    private func path(_ file: TDObject) -> String? {
        if let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty { return path }
        return file.int("id").flatMap { paths[$0] }
    }

    private func download(_ file: TDObject) {
        guard loadsFromServer, let id = file.int("id"), requested.insert(id).inserted else { return }
        account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 1, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
            guard let self, let path = self.path(file) else { return }
            self.paths[id] = path
            self.onChange?()
        }
    }

    /// The picture, filling a square of 16 points.
    public func image(_ name: String) -> LoomCGImage? {
        if let image = images[name] { return image }
        let source = name.dropFirst(Self.key.count + 1)
        let data = source.hasPrefix("f:") ? FileManager.default.contents(atPath: String(source.dropFirst(2))) : source.hasPrefix("m:") ? Data(base64Encoded: String(source.dropFirst(2))) : nil
        guard let data, let decoded = StickerPixels.decode([UInt8](data)), decoded.1 > 0, decoded.2 > 0,
              let bitmap = Bitmap(bgra: decoded.0, width: decoded.1, height: decoded.2, stride: decoded.1 * 4) else { return nil }
        let side = Int((16 * scale).rounded())
        guard let canvas = Canvas(width: side, height: side) else { return nil }
        let k = Double(side) / Double(min(decoded.1, decoded.2))
        canvas.drawBitmap(bitmap, Matrix(k, 0, 0, k, (Double(side) - Double(decoded.1) * k) / 2, (Double(side) - Double(decoded.2) * k) / 2), alpha: 1, smooth: true)
        guard let image = LoomCGImage.bgra(canvas.pixels(), width: side, height: side) else { return nil }
        if images.count > 300 { images.removeAll() }
        images[name] = image
        return image
    }
}

/// `Media("chatlist-call:…")`: the disc of an active video chat on a chat's picture, its three bars moving while the row is
/// on screen (ChatListCallLayer, GCChatListIndicator).
public final class ChatListCallLayer: LoomHostedLayer {
    public static let prefix = "chatlist-call:"
    public struct Colors: Equatable {
        var disc: RGBA, ring: RGBA, bars: RGBA
        public init(_ palette: Palette, selected: Bool, compact: Bool) {
            disc = selected ? palette.underSelectedColor : palette["accent"]
            ring = palette[selected ? "accent" : compact ? "listBackground" : "background"]
            bars = selected ? palette["accent"] : palette.underSelectedColor
        }
        public static func == (a: Colors, b: Colors) -> Bool { a.disc.hex == b.disc.hex && a.ring.hex == b.ring.hex && a.bars.hex == b.bars.hex }
    }

    public let layer = LoomCALayer()
    private let ring = LoomCoreShapeLayer(), disc = LoomCoreShapeLayer(), bars = LoomCoreShapeLayer()
    private let palette: () -> Palette
    private var shown: (Colors, CGSize, CGFloat)?
    private var last: CFTimeInterval = 0
    private var size = CGSize.zero

    public init(palette: @escaping () -> Palette) {
        self.palette = palette
        for shape in [ring, disc, bars] { layer.addSublayer(shape) }
    }

    deinit { MediaClock.shared.remove(self) }

    public var playsMedia: Bool { true }

    public func setPlayable(_ playable: Bool) {
        if playable, PowerSaving.allows("animations") { MediaClock.shared.add(self, quiet: true) { [weak self] now in self?.tick(now) } } else { MediaClock.shared.remove(self); draw(8, 0.5) }
    }

    public func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        let colors = Colors(palette(), selected: element.style.value == 1, compact: element.style.image.hasSuffix(":compact"))
        if let shown, shown == (colors, size, scale) { return }
        shown = (colors, size, scale)
        self.size = size
        for shape in [ring, disc, bars] { shape.contentsScale = scale }
        let rect = CGRect(origin: .zero, size: size)
        ring.path = LoomCGPath(ellipseIn: rect, transform: nil)
        ring.fillColor = colors.ring.loom
        disc.path = LoomCGPath(ellipseIn: rect.insetBy(dx: 2, dy: 2), transform: nil)
        disc.fillColor = colors.disc.loom
        bars.fillColor = colors.bars.loom
        draw(8, 0.5)
    }

    /// GCChatListIndicator: eight stages, the middle bar and the outer two growing and shrinking.
    static func heights(_ stage: Int, _ t: CGFloat) -> (middle: CGFloat, sides: CGFloat) {
        switch stage {
        case 0, 4: return (2 + 8 * t, 6 - 4 * t)
        case 1, 5: return (10 - 8 * t, 2 + 8 * t)
        case 2: return (2 + 4 * t, 10 - 8 * t)
        case 3: return (6 - 4 * t, 2 + 4 * t)
        case 6: return (2 + 8 * t, 10 - 8 * t)
        default: return (10 - 8 * t, 2 + 4 * t)
        }
    }

    private func draw(_ stage: Int, _ t: CGFloat) {
        let (middle, sides) = Self.heights(stage, t)
        let path = LoomCGMutablePath(), x = (size.width - 10) / 2, y = size.height / 2
        for (at, height) in [(CGFloat(0), sides), (4, middle), (8, sides)] {
            path.addPath(LoomCGPath(roundedRect: CGRect(x: x + at, y: y - height / 2, width: 2, height: height), cornerWidth: 1, cornerHeight: 1, transform: nil))
        }
        bars.path = path
    }

    private func tick(_ now: CFTimeInterval) {
        guard shown != nil, now - last >= MediaClock.shared.markInterval else { return }
        last = now
        let at = now.truncatingRemainder(dividingBy: Self.stage * 8) / Self.stage
        LoomTransaction.begin()
        LoomTransaction.setDisableActions(true)
        let t = at - floor(at)
        draw(Int(at), CGFloat(t * (2 - t))) // eased out
        LoomTransaction.commit()
        MediaClock.shared.changed()
    }

    /// Seconds a stage takes.
    static let stage = 0.4
}
