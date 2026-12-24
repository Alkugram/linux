import CAlkuMedia
import AlkuCore
import Foundation
import LoomLinux

/// Where a picture or a video lies on a story's upright canvas (the Mac's StoryCreationMediaRenderer.cropRect and
/// StoryCreationFraming), and what is drawn over it.
public struct StoryPlace: Equatable, Codable {
    /// What is sent: a photo and a video. The drawings are kept in the photo's pixels.
    public static let photo = CGSize(width: 1080, height: 1920), video = CGSize(width: 720, height: 1280)
    static let ratio = 9.0 / 16

    /// 1 to 4; the offset is in canvas sizes.
    public private(set) var zoom = 1.0
    public private(set) var offset = CGPoint.zero
    public var paint = Paint()
    /// Stickers and clickable areas, the lowest first; under the drawings.
    public var elements: [StoryElement] = []
    /// Wider than high: shown whole, over a gradient of its upper and lower colours.
    let fits: Bool
    let top: Paint.Ink, bottom: Paint.Ink

    /// A draft written before there were elements has none.
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        zoom = try box.decode(Double.self, forKey: .zoom)
        offset = try box.decode(CGPoint.self, forKey: .offset)
        paint = try box.decode(Paint.self, forKey: .paint)
        elements = try box.decodeIfPresent([StoryElement].self, forKey: .elements) ?? []
        fits = try box.decode(Bool.self, forKey: .fits)
        top = try box.decode(Paint.Ink.self, forKey: .top)
        bottom = try box.decode(Paint.Ink.self, forKey: .bottom)
    }

    init(_ picture: PhotoPicture) {
        fits = picture.width > picture.height
        (top, bottom) = (Self.average(picture, 0), Self.average(picture, 0.8))
    }

    /// The mean colour of a fifth of the picture's height.
    private static func average(_ p: PhotoPicture, _ from: Double) -> Paint.Ink {
        var sum = [0, 0, 0], n = 0
        let y0 = Int(Double(p.height) * from), y1 = max(y0 + 1, y0 + p.height / 5), step = max(1, p.width / 60)
        for y in stride(from: y0, to: min(p.height, y1), by: max(1, p.height / 100)) {
            for x in stride(from: p.width * 2 / 5, to: max(p.width * 2 / 5 + 1, p.width * 3 / 5), by: step) {
                for c in 0..<3 { sum[c] += Int(p.pixels[(y * p.width + x) * 4 + c]) }
                n += 1
            }
        }
        n = max(1, n)
        return Paint.Ink(UInt32(sum[2] / n) << 16 | UInt32(sum[1] / n) << 8 | UInt32(sum[0] / n))
    }

    /// The canvas in a picture's pixels.
    func kept(_ size: CGSize) -> CGRect {
        let w = Double(size.width), h = Double(size.height)
        let width = (fits ? w : min(w, h * Self.ratio)) / zoom, height = width / Self.ratio
        func origin(_ v: Double, _ room: Double) -> Double { min(max(min(0, room), v), max(0, room)) }
        return CGRect(x: origin((w - width) / 2 + Double(offset.x) * width, w - width), y: origin((h - height) / 2 + Double(offset.y) * height, h - height), width: width, height: height)
    }

    /// Moves the picture by a part of the canvas, no further than it reaches.
    mutating func move(_ dx: Double, _ dy: Double, _ size: CGSize) {
        let now = kept(size)
        offset = CGPoint(x: (now.midX - size.width / 2) / now.width - dx, y: (now.midY - size.height / 2) / now.height - dy)
        settle(size)
    }

    /// Zooms around a point of the canvas (0 to 1 each way).
    mutating func zoom(by factor: Double, at point: CGPoint, _ size: CGSize) {
        let before = kept(size), x = before.minX + point.x * before.width, y = before.minY + point.y * before.height
        zoom = min(4, max(1, zoom * factor))
        let new = kept(size)
        offset = CGPoint(x: (x - point.x * new.width - (size.width - new.width) / 2) / new.width, y: (y - point.y * new.height - (size.height - new.height) / 2) / new.height)
        settle(size)
    }

    private mutating func settle(_ size: CGSize) {
        let now = kept(size)
        offset = CGPoint(x: (now.midX - size.width / 2) / now.width, y: (now.midY - size.height / 2) / now.height)
    }

    /// As it is sent: without what the viewer draws itself.
    var posted: StoryPlace {
        var place = self
        place.elements.removeAll(where: \.isDrawnByViewer)
        return place
    }

    func backdrop(_ width: Int, _ height: Int) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let t = height > 1 ? Double(y) / Double(height - 1) : 0
            func mix(_ a: Double, _ b: Double) -> UInt8 { UInt8(min(255, max(0, ((a + (b - a) * t) * 255).rounded()))) }
            let (b, g, r) = (mix(top.blue, bottom.blue), mix(top.green, bottom.green), mix(top.red, bottom.red))
            for x in 0..<width { let i = (y * width + x) * 4; out[i] = b; out[i + 1] = g; out[i + 2] = r }
        }
        return out
    }

    /// The drawings at a size; `picture` makes the canvas under them, asked only for the blur tool.
    func overlay(_ width: Int, _ height: Int, paint drawn: Bool = true, picture: () -> PhotoPicture?) -> [UInt8]? {
        let paint = drawn ? self.paint : Paint()
        guard !paint.isEmpty || !elements.isEmpty, let canvas = Canvas(width: width, height: height) else { return nil }
        let m = Matrix(Double(width) / Double(Self.photo.width), 0, 0, Double(height) / Double(Self.photo.height), 0, 0)
        for element in elements { StoryElementArt.draw(element, in: canvas, m) }
        guard !paint.isEmpty else { return canvas.pixels() }
        let blurs = paint.strokes.contains { $0.tool == .blur }
        guard let still = (blurs ? picture()?.filling(Self.photo) : nil) ?? PhotoPicture(pixels: [0, 0, 0, 0], width: 1, height: 1) else { return nil }
        PaintRenderer.draw(paint, in: canvas, m, picture: still)
        return canvas.pixels()
    }
}

extension PhotoPicture {
    /// Stretched to a size.
    func filling(_ size: CGSize) -> PhotoPicture? {
        let w = Int(size.width), h = Int(size.height)
        guard w != width || h != height else { return self }
        guard let canvas = Canvas(width: w, height: h) else { return nil }
        canvas.drawBitmap(bitmap, Matrix(Double(w) / Double(width), 0, 0, Double(h) / Double(height), 0, 0), alpha: 1, smooth: true)
        return PhotoPicture(pixels: canvas.pixels(), width: w, height: h)
    }

    /// The picture as a story: placed on the canvas, coloured, drawn on.
    func story(_ edit: VideoEdit, levels: VideoEdit.Levels?, width: Int = Int(StoryPlace.photo.width), height: Int = Int(StoryPlace.photo.height), paint: Bool = true) -> PhotoPicture? {
        guard let place = edit.story, let canvas = Canvas(width: width, height: height) else { return nil }
        let kept = place.kept(edit.photo.turned(size)), k = Double(width) / Double(kept.width)
        let m = edit.photo.turning(size).then(Matrix(1, 0, 0, 1, -Double(kept.minX), -Double(kept.minY))).then(Matrix(k, 0, 0, k, 0, 0))
        if place.fits, let under = PhotoPicture(pixels: place.backdrop(width, height), width: width, height: height) { canvas.drawBitmap(under.bitmap, .identity, alpha: 1, smooth: false) }
        else { canvas.clear(Color(r: 0, g: 0, b: 0, a: 1)) }
        canvas.drawBitmap(bitmap, m, alpha: 1, smooth: true)
        // The colours over the whole canvas: the backdrop is made of the picture's.
        var colors = VideoEdit(duration: 1)
        colors.tools = edit.tools
        colors.tint = edit.tint
        let plan = VideoPlan(colors, turned: 0, display: CGSize(width: width, height: height), width: width, height: height, still: nil, colors: colors.colors(levels: levels))
        guard let base = PhotoPicture(pixels: plan.compose(canvas.pixels()), width: width, height: height) else { return nil }
        guard let over = place.overlay(width, height, paint: paint, picture: { base }).flatMap({ PhotoPicture(pixels: $0, width: width, height: height) }), let both = Canvas(width: width, height: height) else { return base }
        both.drawBitmap(base.bitmap, .identity, alpha: 1, smooth: false)
        both.drawBitmap(over.bitmap, .identity, alpha: 1, smooth: false)
        return PhotoPicture(pixels: both.pixels(), width: width, height: height)
    }
}

extension StoryDraft.Media {
    /// A video being written.
    convenience init(video render: VideoRender, duration: Double, isAnimation: Bool) {
        self.init(video: render.path, duration: duration, isAnimation: isAnimation, wait: { render.wait() }, progress: { render.progress })
    }
}
