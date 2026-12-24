import AlkuCore
import AlkuTheme
import CAlkuMedia
import Foundation
import LoomLinux
import LoomPlatform

/// A new photo of an account, a group or a channel: a square JPEG, or a square video without sound.
public struct PhotoFile {
    public var path: String
    /// What is shown of it while it uploads.
    public var still: String
    public var isVideo = false

    public init(path: String) { (self.path, still) = (path, path) }
    public init(video path: String, still: String) { (self.path, self.still, isVideo) = (path, still, true) }

    /// An `InputChatPhoto` with this file, or with one TDLib has uploaded already.
    public func input(uploaded id: Int64? = nil) -> [String: Any] {
        let file: [String: Any] = id.map { ["@type": "inputFileId", "id": $0] } ?? ["@type": "inputFileLocal", "path": path]
        return isVideo ? ["@type": "inputChatPhotoAnimation", "animation": file, "main_frame_timestamp": 0.0] : ["@type": "inputChatPhotoStatic", "photo": file]
    }
    var fileType: String { isVideo ? "fileTypeAnimation" : "fileTypeProfilePhoto" }
    static func temporary(_ suffix: String) -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-photo-\(UUID().uuidString).\(suffix)").path
    }
}

/// What the avatar constructor makes: an emoji, a sticker or one or two letters over a gradient or a pattern. The window's
/// preview and the finished file are drawn by the same rules, so the photo is what was seen.
struct AvatarScene: Equatable {
    enum Front: Equatable {
        /// `white`: a one-colour emoji (`needs_repainting`).
        case sticker(path: String, size: CGSize, white: Bool)
        case glyph(String)
        case text(String)
    }
    enum Back: Equatable {
        case gradient(top: UInt32, bottom: UInt32)
        case pattern(ChatBackground, path: String?, dark: Bool)
    }
    var front: Front
    var back: Back
    var zoom = 1.0, x = 0.0, y = 0.0

    /// AvatarConstructorPreview: a circle of 150 points, the sticker in 120 of them, half as large at zoom 0.
    static let preview = 150.0, box = 120.0
    static func scale(_ zoom: Double) -> Double { 0.5 + min(1, max(0, zoom)) * 0.5 }

    /// Where the sticker lies in a square of `side`; the offsets are shares of the gap round it.
    static func frame(_ size: CGSize, side: Double, zoom: Double, x: Double, y: Double) -> CGRect {
        let fit = box / preview * side * scale(zoom) / Double(max(1, max(size.width, size.height)))
        let w = Double(size.width) * fit, h = Double(size.height) * fit, left = (side - w) / 2, top = (side - h) / 2
        return CGRect(x: left + left * x, y: top + top * y, width: w, height: h)
    }
    var size: CGSize { if case let .sticker(_, size, _) = front { return size }; return CGSize(width: 1, height: 1) }
    func frame(side: Double) -> CGRect { Self.frame(size, side: side, zoom: zoom, x: x, y: y) }

    // MARK: Drawing

    /// The background alone, BGRA.
    static func background(_ back: Back, side: Int) -> [UInt8] {
        switch back {
        case let .gradient(top, bottom):
            guard let canvas = Canvas(width: side, height: side) else { return [] }
            canvas.addStop(0, RGBA(hex: top).canvas)
            canvas.addStop(1, RGBA(hex: bottom).canvas)
            canvas.fillLinearGradient(0, 0, 0, Double(side))
            return canvas.pixels()
        case let .pattern(background, path, dark):
            guard let palette = Palette.builtIn(dark ? "nightAccent" : "day") else { return [] }
            // The pattern as it is over 300 points, of which the avatar shows the middle 150.
            let painter = Wallpaper(palette: palette, scale: 1), whole = side * 2
            painter.layout = .thumbnail
            var shown = background
            if path == nil { shown.kind = .fill }
            painter.set(shown, path: path)
            guard let pixels = painter.pixels(whole, whole) else { return [] }
            var out = [UInt8](repeating: 255, count: side * side * 4)
            for y in 0..<side {
                let from = ((y + side / 2) * whole + side / 2) * 4
                out.replaceSubrange(y * side * 4..<(y + 1) * side * 4, with: pixels[from..<from + side * 4])
            }
            return out
        }
    }

    /// The letters or the emoji of the font over nothing, as they lie in a square of `side`.
    func still(side: Int) -> [UInt8]? {
        guard let canvas = Canvas(width: side, height: side) else { return nil }
        drawStill(canvas, side: side)
        return canvas.pixels()
    }

    private func drawStill(_ canvas: Canvas, side: Int) {
        let frame = frame(side: Double(side))
        switch front {
        case .sticker: break
        case let .glyph(emoji):
            let box = max(4, Int(frame.width.rounded()))
            guard let pixels = CustomEmoji.glyphPixels(emoji, width: box, height: box), let bitmap = Bitmap(bgra: pixels, width: box, height: box, stride: box * 4) else { return }
            canvas.drawBitmap(bitmap, Matrix(1, 0, 0, 1, Double(frame.minX), Double(frame.minY)), alpha: 1, smooth: true)
        case let .text(text):
            guard !text.isEmpty, let layout = try? FontSystem.createTextLayout(text) else { return }
            // The avatars' font, 80 of the preview's 150 points.
            let points = Float(80 / Self.preview * Double(side) * Self.scale(zoom))
            try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", points, 600, false, 0, 0, 0)
            guard let line = try? layout.createLine(0, layout.length) else { return }
            let x = Double(frame.midX) - Double(line.width) / 2, y = Double(frame.midY) + (Double(line.ascent) - Double(line.descent)) / 2
            for run in 0..<8 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, x, y), Color(r: 1, g: 1, b: 1, a: 1)) }
        }
    }

    // MARK: Files

    static let side = 640
    /// The most of an animation a video photo holds (Telegram's own limit is ten seconds).
    static let longest = 9.9

    /// Writes the photo: a JPEG, or a video when the sticker moves. Not on the main thread.
    func write() -> PhotoFile? {
        let side = Self.side, frame = frame(side: Double(side))
        guard let back = Bitmap(bgra: Self.background(back, side: side), width: side, height: side, stride: side * 4) else { return nil }
        func picture(_ front: (pixels: [UInt8], width: Int, height: Int)?) -> [UInt8]? {
            guard let canvas = Canvas(width: side, height: side) else { return nil }
            canvas.drawBitmap(back, Matrix(1, 0, 0, 1, 0, 0), alpha: 1, smooth: false)
            if let front {
                guard let bitmap = Bitmap(bgra: front.pixels, width: front.width, height: front.height, stride: front.width * 4) else { return nil }
                canvas.drawBitmap(bitmap, Matrix(Double(frame.width) / Double(front.width), 0, 0, Double(frame.height) / Double(front.height), Double(frame.minX), Double(frame.minY)),
                                  alpha: 1, smooth: true)
            } else {
                drawStill(canvas, side: side)
            }
            return canvas.pixels()
        }
        func jpeg(_ pixels: [UInt8]?) -> String? {
            guard let pixels else { return nil }
            let path = PhotoFile.temporary("jpg")
            return am_write_jpeg(path, pixels, Int32(side), Int32(side), 90) == 0 ? path : nil
        }
        guard case let .sticker(path, _, white) = front else { return jpeg(picture(nil)).map { PhotoFile(path: $0) } }
        func painted(_ pixels: [UInt8]) -> [UInt8] { white ? StickerPixels.repaint(pixels, .white) : pixels }
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let bytes = [UInt8](data), moves = bytes.prefix(2) == [0x1f, 0x8b] || bytes.first == 0x7b || bytes.prefix(4) == [0x1a, 0x45, 0xdf, 0xa3]
        guard moves else {
            guard let (pixels, w, h) = StickerPixels.decode(bytes) else { return nil }
            let (fitted, fw, fh) = StickerPixels.fit(pixels, w, h, into: (max(1, Int(frame.width.rounded(.up))), max(1, Int(frame.height.rounded(.up)))))
            return jpeg(picture((painted(fitted), fw, fh))).map { PhotoFile(path: $0) }
        }
        guard let source = FrameSource(path: path) else { return nil }
        let w = max(1, Int(frame.width.rounded())), h = max(1, Int(frame.height.rounded())), video = PhotoFile.temporary("mp4")
        guard let round = am_round_create(video, Int32(side), 1_500_000, 0) else { return nil }
        var still: String?, ok = true, count = 0
        func add(_ pixels: [UInt8], _ seconds: Double) {
            guard let shown = picture((painted(pixels), w, h)) else { ok = false; return }
            if still == nil { still = jpeg(shown) }
            if am_round_picture(round, shown, seconds) < 0 { ok = false }
            count += 1
        }
        if source.isLottie {
            let rate = min(30, source.fps), frames = max(1, Int(min(Self.longest, Double(source.frames) / source.fps) * rate))
            for i in 0..<frames where ok { add(source.render(frame: Int(Double(i) * source.fps / rate), width: w, height: h), Double(i) / rate) }
        } else {
            while ok, let next = source.next(width: w, height: h), next.time <= Self.longest { add(next.pixels, next.time) }
        }
        guard am_round_finish(round) == 0, ok, count > 0, let still else {
            for path in [video, still ?? ""] where !path.isEmpty { try? FileManager.default.removeItem(atPath: path) }
            return nil
        }
        // A sticker of one picture is no video.
        if count == 1 { try? FileManager.default.removeItem(atPath: video); return PhotoFile(path: still) }
        return PhotoFile(video: video, still: still)
    }
}
