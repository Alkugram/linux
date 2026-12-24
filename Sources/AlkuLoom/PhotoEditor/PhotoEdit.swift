import Foundation
import LoomLinux

/// What the photo editor did to a picture: turned, mirrored, cropped, drawn on. A value, so an edit can be undone, kept
/// next to the file it made and taken up again from the untouched original (the Mac's EditedImageData).
public struct PhotoEdit: Equatable, Codable {
    /// The crop's proportions, by the ids of avatar.editimage.loom (the Mac's SelectionRectDimensions).
    public enum Aspect: String, CaseIterable, Codable {
        case none, original, square
        case x2_3 = "2x3", x3_5 = "3x5", x3_4 = "3x4", x4_5 = "4x5", x5_7 = "5x7", x9_16 = "9x16", x16_9 = "16x9"

        /// The listed proportions nearest to a size's.
        public static func best(_ size: CGSize) -> Aspect {
            guard size.width > 0, size.height > 0 else { return .none }
            let own = size.height / size.width
            return allCases.filter { $0 != .none && $0 != .original }.min { abs($0.ratio(size) - own) < abs($1.ratio(size) - own) } ?? .none
        }

        /// Height over width; 0 for a free crop.
        func ratio(_ size: CGSize) -> CGFloat {
            switch self {
            case .none: return 0
            case .original: return size.height / max(1, size.width)
            case .square: return 1
            case .x2_3: return 3 / 2
            case .x3_5: return 5 / 3
            case .x3_4: return 4 / 3
            case .x4_5: return 5 / 4
            case .x5_7: return 7 / 5
            case .x9_16: return 16 / 9
            case .x16_9: return 9 / 16
            }
        }
    }

    /// Quarter turns clockwise, 0 to 3, then mirrored left to right.
    public private(set) var turns = 0
    public private(set) var mirrored = false
    /// The kept part of the turned and mirrored picture, 0 to 1 each way; nil: all of it.
    public var crop: CGRect?
    public var aspect = Aspect.none
    public var paint = Paint()

    public init() {}
    init(turns: Int, mirrored: Bool, crop: CGRect?, paint: Paint = Paint()) { self.turns = turns; self.mirrored = mirrored; self.crop = crop; self.paint = paint }
    public var isEmpty: Bool { turns == 0 && !mirrored && crop == nil && paint.isEmpty }

    /// A quarter turn clockwise of what is seen (a mirrored picture's own turns run the other way).
    public mutating func rotate() {
        turns = (turns + (mirrored ? 3 : 1)) % 4
        if let c = crop { crop = CGRect(x: 1 - c.minY - c.height, y: c.minX, width: c.height, height: c.width) }
    }

    public mutating func mirror() {
        mirrored.toggle()
        if let c = crop { crop = CGRect(x: 1 - c.minX - c.width, y: c.minY, width: c.width, height: c.height) }
    }

    // MARK: Geometry

    /// The whole picture's size once turned.
    public func turned(_ size: CGSize) -> CGSize { turns % 2 == 0 ? size : CGSize(width: size.height, height: size.width) }

    /// The middle square of what is kept of a picture of this size, as a crop.
    func middleSquare(_ size: CGSize) -> CGRect {
        let all = turned(size), kept = kept(size), side = min(kept.width, kept.height)
        return CGRect(x: (kept.midX - side / 2) / all.width, y: (kept.midY - side / 2) / all.height, width: side / all.width, height: side / all.height)
    }
    /// The kept part in pixels of the turned picture.
    public func kept(_ size: CGSize) -> CGRect {
        let all = turned(size)
        guard let crop else { return CGRect(origin: .zero, size: all) }
        let x = (crop.minX * all.width).rounded(), y = (crop.minY * all.height).rounded()
        return CGRect(x: x, y: y, width: max(1, min(all.width - x, (crop.width * all.width).rounded())), height: max(1, min(all.height - y, (crop.height * all.height).rounded())))
    }

    /// From the original's pixels to the turned and mirrored picture's.
    func turning(_ size: CGSize) -> Matrix {
        let w = Double(size.width), h = Double(size.height)
        var m: Matrix
        switch turns {
        case 1: m = Matrix(0, 1, -1, 0, h, 0)
        case 2: m = Matrix(-1, 0, 0, -1, w, h)
        case 3: m = Matrix(0, -1, 1, 0, 0, w)
        default: m = .identity
        }
        if mirrored { m = m.then(Matrix(-1, 0, 0, 1, Double(turned(size).width), 0)) }
        return m
    }

    /// From the original's pixels to the result's.
    func placing(_ size: CGSize) -> Matrix {
        let kept = kept(size)
        return turning(size).then(Matrix(1, 0, 0, 1, -Double(kept.minX), -Double(kept.minY)))
    }

    // MARK: Drawing

    /// The edited picture; `limit` bounds its longer side.
    public func render(_ picture: PhotoPicture, limit: Int = 2560, paint shows: Bool = true) -> PhotoPicture? {
        let kept = kept(picture.size), scale = min(1, CGFloat(limit) / max(kept.width, kept.height))
        let w = max(1, Int((kept.width * scale).rounded())), h = max(1, Int((kept.height * scale).rounded()))
        guard let canvas = Canvas(width: w, height: h) else { return nil }
        canvas.clear(Color(r: 0, g: 0, b: 0, a: 0))
        let m = placing(picture.size).then(Matrix(Double(w) / Double(kept.width), 0, 0, Double(h) / Double(kept.height), 0, 0))
        canvas.drawBitmap(picture.bitmap, m, alpha: 1, smooth: true)
        if shows, !paint.isEmpty, let layer = Canvas(width: w, height: h) {
            PaintRenderer.draw(paint, in: layer, m, picture: picture)
            canvas.paint(layer.snapshot(), at: 0, 0)
        }
        return PhotoPicture(pixels: canvas.pixels(), width: w, height: h)
    }
}

/// A picture being edited: premultiplied BGRA pixels, upright.
public final class PhotoPicture {
    public let pixels: [UInt8]
    public let width: Int, height: Int
    let bitmap: Bitmap
    public var size: CGSize { CGSize(width: width, height: height) }

    public init?(pixels: [UInt8], width: Int, height: Int) {
        guard let bitmap = Bitmap(bgra: pixels, width: width, height: height, stride: width * 4) else { return nil }
        self.pixels = pixels
        self.width = width
        self.height = height
        self.bitmap = bitmap
    }

    /// What the blur tool shows (editImageCanvasBlurredImage): a small blurred copy, drawn large.
    private(set) lazy var blurred: Bitmap? = {
        let scale = min(1, 256 / Double(max(width, height)))
        let w = max(1, Int(Double(width) * scale)), h = max(1, Int(Double(height) * scale))
        guard let canvas = Canvas(width: w, height: h) else { return nil }
        canvas.drawBitmap(bitmap, Matrix(Double(w) / Double(width), 0, 0, Double(h) / Double(height), 0, 0), alpha: 1, smooth: true)
        let all = PathBuilder()
        all.rect(0, 0, Double(w), Double(h))
        canvas.backdrop(all, sigma: 5, saturation: 1, brightness: 0)
        return canvas.snapshot()
    }()
}

extension Matrix {
    /// This one first, then `next`.
    func then(_ n: Matrix) -> Matrix {
        Matrix(a * n.a + b * n.c, a * n.b + b * n.d, c * n.a + d * n.c, c * n.b + d * n.d, tx * n.a + ty * n.c + n.tx, tx * n.b + ty * n.d + n.ty)
    }
    func callAsFunction(_ p: CGPoint) -> CGPoint { CGPoint(x: a * p.x + c * p.y + tx, y: b * p.x + d * p.y + ty) }
    var determinant: Double { a * d - b * c }
    /// How much lengths grow (the editor's transforms are all uniform).
    var scale: Double { abs(determinant).squareRoot() }
    var inverse: Matrix {
        let k = 1 / (determinant == 0 ? 1 : determinant)
        return Matrix(d * k, -b * k, -c * k, a * k, (c * ty - d * tx) * k, (b * tx - a * ty) * k)
    }
}
