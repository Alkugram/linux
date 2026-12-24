import CPango
import Foundation

public struct Color: Equatable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(r: Double, g: Double, b: Double, a: Double) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }
}

public struct Matrix: Equatable {
    public var a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double

    public init(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ tx: Double, _ ty: Double) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    public static let identity = Matrix(1, 0, 0, 1, 0, 0)

    var cairo: cairo_matrix_t { cairo_matrix_t(xx: a, yx: b, xy: c, yy: d, x0: tx, y0: ty) }
}

public enum Blend: Int {
    case over, copy, clear, multiply, screen, overlay, darken, lighten, colorDodge, colorBurn, softLight, hardLight, difference, exclusion, hue, saturation, color, luminosity
    case sourceIn, sourceOut, sourceAtop, destinationOver, destinationIn, destinationOut, destinationAtop, xor, add, saturate

    var cairo: cairo_operator_t {
        switch self {
        case .over: return CAIRO_OPERATOR_OVER
        case .copy: return CAIRO_OPERATOR_SOURCE
        case .clear: return CAIRO_OPERATOR_CLEAR
        case .multiply: return CAIRO_OPERATOR_MULTIPLY
        case .screen: return CAIRO_OPERATOR_SCREEN
        case .overlay: return CAIRO_OPERATOR_OVERLAY
        case .darken: return CAIRO_OPERATOR_DARKEN
        case .lighten: return CAIRO_OPERATOR_LIGHTEN
        case .colorDodge: return CAIRO_OPERATOR_COLOR_DODGE
        case .colorBurn: return CAIRO_OPERATOR_COLOR_BURN
        case .softLight: return CAIRO_OPERATOR_SOFT_LIGHT
        case .hardLight: return CAIRO_OPERATOR_HARD_LIGHT
        case .difference: return CAIRO_OPERATOR_DIFFERENCE
        case .exclusion: return CAIRO_OPERATOR_EXCLUSION
        case .hue: return CAIRO_OPERATOR_HSL_HUE
        case .saturation: return CAIRO_OPERATOR_HSL_SATURATION
        case .color: return CAIRO_OPERATOR_HSL_COLOR
        case .luminosity: return CAIRO_OPERATOR_HSL_LUMINOSITY
        case .sourceIn: return CAIRO_OPERATOR_IN
        case .sourceOut: return CAIRO_OPERATOR_OUT
        case .sourceAtop: return CAIRO_OPERATOR_ATOP
        case .destinationOver: return CAIRO_OPERATOR_DEST_OVER
        case .destinationIn: return CAIRO_OPERATOR_DEST_IN
        case .destinationOut: return CAIRO_OPERATOR_DEST_OUT
        case .destinationAtop: return CAIRO_OPERATOR_DEST_ATOP
        case .xor: return CAIRO_OPERATOR_XOR
        case .add: return CAIRO_OPERATOR_ADD
        case .saturate: return CAIRO_OPERATOR_SATURATE
        }
    }
}

public enum LineCap: Int { case butt, round, square }
public enum LineJoin: Int { case miter, round, bevel }

public final class PathBuilder {
    package enum Element {
        case move(Double, Double)
        case line(Double, Double)
        case quad(Double, Double, Double, Double)
        case cubic(Double, Double, Double, Double, Double, Double)
        case close
    }

    package var elements: [Element] = []

    public init() {}

    public var isEmpty: Bool { elements.isEmpty }

    public func moveTo(_ x: Double, _ y: Double) { elements.append(.move(x, y)) }
    public func lineTo(_ x: Double, _ y: Double) { elements.append(.line(x, y)) }
    public func quadTo(_ cx: Double, _ cy: Double, _ x: Double, _ y: Double) { elements.append(.quad(cx, cy, x, y)) }
    public func cubicTo(_ c1x: Double, _ c1y: Double, _ c2x: Double, _ c2y: Double, _ x: Double, _ y: Double) { elements.append(.cubic(c1x, c1y, c2x, c2y, x, y)) }
    public func close() { elements.append(.close) }

    public func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) {
        moveTo(x, y)
        lineTo(x + w, y)
        lineTo(x + w, y + h)
        lineTo(x, y + h)
        close()
    }

    func apply(_ cr: OpaquePointer) {
        cairo_new_path(cr)
        var current = (0.0, 0.0)
        for element in elements {
            switch element {
            case let .move(x, y):
                cairo_move_to(cr, x, y)
                current = (x, y)
            case let .line(x, y):
                cairo_line_to(cr, x, y)
                current = (x, y)
            case let .quad(cx, cy, x, y):
                let c1 = (current.0 + 2 / 3 * (cx - current.0), current.1 + 2 / 3 * (cy - current.1))
                let c2 = (x + 2 / 3 * (cx - x), y + 2 / 3 * (cy - y))
                cairo_curve_to(cr, c1.0, c1.1, c2.0, c2.1, x, y)
                current = (x, y)
            case let .cubic(a, b, c, d, x, y):
                cairo_curve_to(cr, a, b, c, d, x, y)
                current = (x, y)
            case .close:
                cairo_close_path(cr)
                var px = 0.0, py = 0.0
                cairo_get_current_point(cr, &px, &py)
                current = (px, py)
            }
        }
    }
}

public final class Bitmap {
    package let surface: OpaquePointer
    public let width: Int
    public let height: Int

    public init?(bgra pixels: [UInt8], width: Int, height: Int, stride: Int) {
        guard width > 0, height > 0, stride >= width * 4, pixels.count >= stride * height,
              let surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, Int32(width), Int32(height)),
              cairo_surface_status(surface) == CAIRO_STATUS_SUCCESS else { return nil }
        cairo_surface_flush(surface)
        let destination = cairo_image_surface_get_data(surface)!
        let rowBytes = Int(cairo_image_surface_get_stride(surface))
        pixels.withUnsafeBufferPointer { source in
            for y in 0..<height {
                (destination + y * rowBytes).update(from: source.baseAddress! + y * stride, count: width * 4)
            }
        }
        cairo_surface_mark_dirty(surface)
        self.surface = surface
        self.width = width
        self.height = height
    }

    package init(owning surface: OpaquePointer) {
        self.surface = surface
        width = Int(cairo_image_surface_get_width(surface))
        height = Int(cairo_image_surface_get_height(surface))
    }

    deinit { cairo_surface_destroy(surface) }
}

public final class Canvas {
    private enum Pushed {
        case clip
        case opacity(Double)
        case mask(OpaquePointer, Matrix)
    }

    private struct Shadow {
        var dx: Double, dy: Double, blur: Double, color: Color
    }

    public let width: Int
    public let height: Int
    package let surface: OpaquePointer
    private var contexts: [OpaquePointer]
    private var pushed: [Pushed] = []
    private var maskSurfaces: [(OpaquePointer, Int)] = []
    private var stops: [(Double, Color)] = []
    private var blend: Blend = .over
    private var shadow: Shadow?

    public init?(width: Int, height: Int) {
        guard width > 0, height > 0, width <= 16384, height <= 16384,
              let surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, Int32(width), Int32(height)),
              cairo_surface_status(surface) == CAIRO_STATUS_SUCCESS else { return nil }
        self.width = width
        self.height = height
        self.surface = surface
        contexts = [cairo_create(surface)]
    }

    deinit {
        for cr in contexts { cairo_destroy(cr) }
        for (mask, _) in maskSurfaces { cairo_surface_destroy(mask) }
        for case let .mask(mask, _) in pushed { cairo_surface_destroy(mask) }
        cairo_surface_destroy(surface)
    }

    private var cr: OpaquePointer { contexts[contexts.count - 1] }

    private func source(_ color: Color) {
        cairo_set_source_rgba(cr, color.r, color.g, color.b, color.a)
    }

    private func prepare() {
        cairo_identity_matrix(cr)
        cairo_set_operator(cr, blend.cairo)
    }

    public func clear(_ color: Color) {
        cairo_save(cr)
        cairo_identity_matrix(cr)
        cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE)
        source(color)
        cairo_paint(cr)
        cairo_restore(cr)
    }

    public func setBlend(_ blend: Blend) { self.blend = blend }

    public func setShadow(_ dx: Double, _ dy: Double, _ blur: Double, _ color: Color?) {
        if let color, color.a > 0 {
            shadow = Shadow(dx: dx, dy: dy, blur: blur, color: color)
        } else {
            shadow = nil
        }
    }

    public func pushClip(_ path: PathBuilder, _ evenOdd: Bool) {
        cairo_save(cr)
        cairo_identity_matrix(cr)
        path.apply(cr)
        cairo_set_fill_rule(cr, evenOdd ? CAIRO_FILL_RULE_EVEN_ODD : CAIRO_FILL_RULE_WINDING)
        cairo_clip(cr)
        pushed.append(.clip)
    }

    public func popClip() {
        guard let last = pushed.popLast() else { return }
        switch last {
        case .clip:
            cairo_restore(cr)
        case let .opacity(alpha):
            cairo_pop_group_to_source(cr)
            cairo_identity_matrix(cr)
            cairo_set_operator(cr, blend.cairo)
            cairo_paint_with_alpha(cr, alpha)
            cairo_restore(cr)
        case let .mask(mask, m):
            let group = cairo_pop_group(cr)
            cairo_set_source(cr, group)
            cairo_set_operator(cr, CAIRO_OPERATOR_OVER)
            let pattern = cairo_pattern_create_for_surface(mask)!
            var inverse = m.cairo
            if cairo_matrix_invert(&inverse) == CAIRO_STATUS_SUCCESS {
                cairo_pattern_set_matrix(pattern, &inverse)
                cairo_identity_matrix(cr)
                cairo_mask(cr, pattern)
            }
            cairo_pattern_destroy(pattern)
            cairo_pattern_destroy(group)
            cairo_restore(cr)
            cairo_surface_destroy(mask)
        }
    }

    public func pushOpacity(_ alpha: Double) {
        cairo_save(cr)
        cairo_push_group(cr)
        pushed.append(.opacity(min(max(alpha, 0), 1)))
    }

    public func popOpacity() { popClip() }

    public func beginMask(_ width: Int, _ height: Int) {
        let mask = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, Int32(max(width, 1)), Int32(max(height, 1)))!
        maskSurfaces.append((mask, pushed.count))
        contexts.append(cairo_create(mask))
    }

    public func endMask(_ m: Matrix) {
        guard let (mask, _) = maskSurfaces.popLast(), contexts.count > 1 else { return }
        cairo_destroy(contexts.removeLast())
        cairo_surface_flush(mask)
        cairo_save(cr)
        cairo_push_group(cr)
        pushed.append(.mask(mask, m))
    }

    public var depth: Int { pushed.count }

    public func fillPath(_ path: PathBuilder, _ evenOdd: Bool, _ color: Color) {
        prepare()
        castShadow { cr in
            path.apply(cr)
            cairo_set_fill_rule(cr, evenOdd ? CAIRO_FILL_RULE_EVEN_ODD : CAIRO_FILL_RULE_WINDING)
            cairo_fill(cr)
        }
        path.apply(cr)
        cairo_set_fill_rule(cr, evenOdd ? CAIRO_FILL_RULE_EVEN_ODD : CAIRO_FILL_RULE_WINDING)
        source(color)
        cairo_fill(cr)
    }

    public struct StrokeStyle {
        public var width: Double
        public var cap: LineCap
        public var join: LineJoin
        public var miter: Double
        public var dashes: [Double]
        public var phase: Double

        public init(width: Double, cap: LineCap, join: LineJoin, miter: Double, dashes: [Double], phase: Double) {
            self.width = width
            self.cap = cap
            self.join = join
            self.miter = miter
            self.dashes = dashes
            self.phase = phase
        }

        func apply(_ cr: OpaquePointer) {
            cairo_set_line_width(cr, width)
            cairo_set_line_cap(cr, cap == .round ? CAIRO_LINE_CAP_ROUND : cap == .square ? CAIRO_LINE_CAP_SQUARE : CAIRO_LINE_CAP_BUTT)
            cairo_set_line_join(cr, join == .round ? CAIRO_LINE_JOIN_ROUND : join == .bevel ? CAIRO_LINE_JOIN_BEVEL : CAIRO_LINE_JOIN_MITER)
            cairo_set_miter_limit(cr, miter)
            cairo_set_dash(cr, dashes, Int32(dashes.count), phase)
        }
    }

    public func strokePath(_ path: PathBuilder, _ color: Color, _ style: StrokeStyle, _ m: Matrix) {
        prepare()
        var matrix = m.cairo
        cairo_set_matrix(cr, &matrix)
        castShadow { cr in
            path.apply(cr)
            style.apply(cr)
            cairo_stroke(cr)
        }
        path.apply(cr)
        style.apply(cr)
        source(color)
        cairo_stroke(cr)
        cairo_set_dash(cr, nil, 0, 0)
        cairo_identity_matrix(cr)
    }

    public func pushStrokeClip(_ path: PathBuilder, _ style: StrokeStyle, _ m: Matrix) {
        let mask = cairo_image_surface_create(CAIRO_FORMAT_A8, Int32(width), Int32(height))!
        let mcr = cairo_create(mask)!
        var matrix = m.cairo
        cairo_set_matrix(mcr, &matrix)
        path.apply(mcr)
        style.apply(mcr)
        cairo_stroke(mcr)
        cairo_destroy(mcr)
        cairo_surface_flush(mask)
        cairo_save(cr)
        cairo_push_group(cr)
        pushed.append(.mask(mask, .identity))
    }

    public func clearRect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) {
        cairo_save(cr)
        cairo_identity_matrix(cr)
        cairo_set_operator(cr, CAIRO_OPERATOR_CLEAR)
        cairo_rectangle(cr, x, y, w, h)
        cairo_fill(cr)
        cairo_restore(cr)
    }

    public func clearPath(_ path: PathBuilder) {
        cairo_save(cr)
        cairo_identity_matrix(cr)
        cairo_set_operator(cr, CAIRO_OPERATOR_CLEAR)
        path.apply(cr)
        cairo_fill(cr)
        cairo_restore(cr)
    }

    public func addStop(_ offset: Double, _ color: Color) {
        stops.append((offset, color))
    }

    private func takeStops(_ pattern: OpaquePointer) {
        for (offset, color) in stops {
            cairo_pattern_add_color_stop_rgba(pattern, min(max(offset, 0), 1), color.r, color.g, color.b, color.a)
        }
        stops.removeAll()
        cairo_pattern_set_extend(pattern, CAIRO_EXTEND_PAD)
    }

    public func fillLinearGradient(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
        prepare()
        let pattern = cairo_pattern_create_linear(x0, y0, x1, y1)!
        takeStops(pattern)
        cairo_set_source(cr, pattern)
        cairo_paint(cr)
        cairo_pattern_destroy(pattern)
    }

    public func fillRadialGradient(center cx: Double, _ cy: Double, radius: Double, origin ox: Double, _ oy: Double, _ m: Matrix) {
        prepare()
        var matrix = m.cairo
        cairo_set_matrix(cr, &matrix)
        let pattern = cairo_pattern_create_radial(ox, oy, 0, cx, cy, radius)!
        takeStops(pattern)
        cairo_set_source(cr, pattern)
        cairo_paint(cr)
        cairo_pattern_destroy(pattern)
        cairo_identity_matrix(cr)
    }

    public func drawBitmap(_ bitmap: Bitmap, _ m: Matrix, alpha: Double, smooth: Bool) {
        prepare()
        cairo_save(cr)
        var matrix = m.cairo
        cairo_set_matrix(cr, &matrix)
        castShadow { cr in
            cairo_rectangle(cr, 0, 0, Double(bitmap.width), Double(bitmap.height))
            cairo_clip(cr)
            cairo_set_source_surface(cr, bitmap.surface, 0, 0)
            cairo_paint(cr)
        }
        cairo_set_source_surface(cr, bitmap.surface, 0, 0)
        let pattern = cairo_get_source(cr)
        cairo_pattern_set_filter(pattern, smooth ? CAIRO_FILTER_GOOD : CAIRO_FILTER_NEAREST)
        cairo_pattern_set_extend(pattern, CAIRO_EXTEND_PAD)
        cairo_rectangle(cr, 0, 0, Double(bitmap.width), Double(bitmap.height))
        cairo_clip(cr)
        cairo_paint_with_alpha(cr, min(max(alpha, 0), 1))
        cairo_restore(cr)
    }

    public func drawRun(_ line: TextLine, _ run: Int, _ m: Matrix, _ color: Color?) {
        guard run >= 0, run < line.drawn.count else { return }
        let glyphs = line.drawn[run]
        guard let font = glyphs.font else { return }
        prepare()
        var matrix = m.cairo
        cairo_set_matrix(cr, &matrix)
        let shared = PangoShared.shared
        shared.lock.lock()
        defer { shared.lock.unlock() }
        castShadow { cr in
            cairo_move_to(cr, Double(glyphs.x), 0)
            pango_cairo_show_glyph_string(cr, font, glyphs.glyphs)
        }
        cairo_move_to(cr, Double(glyphs.x), 0)
        if let color { source(color) }
        pango_cairo_show_glyph_string(cr, font, glyphs.glyphs)
        cairo_identity_matrix(cr)
    }

    private func castShadow(_ draw: (OpaquePointer) -> Void) {
        guard let shadow else { return }
        var matrix = cairo_matrix_t()
        cairo_get_matrix(cr, &matrix)
        let pad = Int(ceil(shadow.blur * 1.5)) + 2
        let deviceW = Int(cairo_image_surface_get_width(surface)) + 2 * pad
        let deviceH = Int(cairo_image_surface_get_height(surface)) + 2 * pad
        guard let mask = cairo_image_surface_create(CAIRO_FORMAT_A8, Int32(deviceW), Int32(deviceH)) else { return }
        defer { cairo_surface_destroy(mask) }
        let mcr = cairo_create(mask)!
        cairo_translate(mcr, Double(pad), Double(pad))
        cairo_transform(mcr, &matrix)
        draw(mcr)
        cairo_destroy(mcr)
        cairo_surface_flush(mask)
        Self.blur(mask, radius: shadow.blur / 2)
        cairo_save(cr)
        cairo_identity_matrix(cr)
        source(shadow.color)
        cairo_mask_surface(cr, mask, shadow.dx - Double(pad), shadow.dy - Double(pad))
        cairo_restore(cr)
    }

    /// A backdrop filter: blurs (Gaussian, `sigma` in device pixels) what is drawn under `path` in the current
    /// group, sampling only inside the path's bounds with their edges extended, as Core Animation's backdrops do, scales its saturation and adds `brightness`, and puts the result back inside the path. This is the
    /// frosted part of materials and glass; their tint is drawn over it afterwards.
    public func backdrop(_ path: PathBuilder, sigma: Double, saturation: Double, brightness: Double) {
        cairo_save(cr)
        cairo_identity_matrix(cr)
        path.apply(cr)
        var x1 = 0.0, y1 = 0.0, x2 = 0.0, y2 = 0.0
        cairo_path_extents(cr, &x1, &y1, &x2, &y2)
        let x0 = max(0, Int(floor(x1))), y0 = max(0, Int(floor(y1)))
        let xe = min(width, Int(ceil(x2))), ye = min(height, Int(ceil(y2)))
        guard xe > x0, ye > y0, let region = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, Int32(xe - x0), Int32(ye - y0)) else {
            cairo_new_path(cr)
            cairo_restore(cr)
            return
        }
        defer { cairo_surface_destroy(region) }
        let rcr = cairo_create(region)!
        cairo_set_source_surface(rcr, cairo_get_group_target(cr), Double(-x0), Double(-y0))
        cairo_set_operator(rcr, CAIRO_OPERATOR_SOURCE)
        cairo_paint(rcr)
        cairo_destroy(rcr)
        cairo_surface_flush(region)
        Self.frost(region, sigma: sigma, saturation: saturation, brightness: brightness)
        cairo_clip(cr)
        cairo_set_source_surface(cr, region, Double(x0), Double(y0))
        cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE)
        cairo_paint(cr)
        cairo_restore(cr)
    }

    static func frost(_ surface: OpaquePointer, sigma: Double, saturation: Double, brightness: Double) {
        let width = Int(cairo_image_surface_get_width(surface))
        let height = Int(cairo_image_surface_get_height(surface))
        let stride = Int(cairo_image_surface_get_stride(surface))
        guard let data = cairo_image_surface_get_data(surface) else { return }
        let count = width * height
        // Premultiplied BGRA, one plane per channel.
        var planes = [[Double]](repeating: [Double](repeating: 0, count: count), count: 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = y * stride + x * 4, i = y * width + x
                for c in 0..<4 { planes[c][i] = Double(data[o + c]) }
            }
        }
        if sigma > 0.3 {
            let boxes = boxSizes(sigma)
            for c in 0..<4 {
                var a = planes[c], b = a
                for box in boxes {
                    let r = (box - 1) / 2
                    boxBlur(&a, &b, width, height, r, horizontal: true)
                    boxBlur(&b, &a, width, height, r, horizontal: false)
                }
                planes[c] = a
            }
        }
        for y in 0..<height {
            for x in 0..<width {
                let o = y * stride + x * 4, i = y * width + x
                var b = planes[0][i], g = planes[1][i], r = planes[2][i]
                let alpha = planes[3][i]
                if saturation != 1 {
                    let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    r = luma + (r - luma) * saturation
                    g = luma + (g - luma) * saturation
                    b = luma + (b - luma) * saturation
                }
                if brightness != 0 {
                    r += brightness * alpha; g += brightness * alpha; b += brightness * alpha
                }
                func byte(_ v: Double) -> UInt8 { UInt8(min(alpha, max(0, v)).rounded()) }
                data[o] = byte(b); data[o + 1] = byte(g); data[o + 2] = byte(r)
                data[o + 3] = UInt8(min(255, max(0, alpha.rounded())))
            }
        }
        cairo_surface_mark_dirty(surface)
    }

    static func blur(_ surface: OpaquePointer, radius sigma: Double) {
        guard sigma > 0.3 else { return }
        let width = Int(cairo_image_surface_get_width(surface))
        let height = Int(cairo_image_surface_get_height(surface))
        let stride = Int(cairo_image_surface_get_stride(surface))
        guard let data = cairo_image_surface_get_data(surface) else { return }
        let boxes = boxSizes(sigma)
        var a = [Double](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { a[y * width + x] = Double(data[y * stride + x]) } }
        var b = a
        for box in boxes {
            let r = (box - 1) / 2
            boxBlur(&a, &b, width, height, r, horizontal: true)
            boxBlur(&b, &a, width, height, r, horizontal: false)
        }
        for y in 0..<height { for x in 0..<width { data[y * stride + x] = UInt8(min(255, max(0, a[y * width + x].rounded()))) } }
        cairo_surface_mark_dirty(surface)
    }

    private static func boxSizes(_ sigma: Double) -> [Int] {
        let n = 3.0
        let ideal = (12 * sigma * sigma / n + 1).squareRoot()
        var lower = Int(ideal.rounded(.down))
        if lower % 2 == 0 { lower -= 1 }
        let upper = lower + 2
        let m = ((12 * sigma * sigma - n * Double(lower * lower) - 4 * n * Double(lower) - 3 * n) / Double(-4 * lower - 4)).rounded()
        return (0..<3).map { Double($0) < m ? lower : upper }
    }

    private static func boxBlur(_ source: inout [Double], _ target: inout [Double], _ width: Int, _ height: Int, _ r: Int, horizontal: Bool) {
        guard r > 0 else {
            target = source
            return
        }
        let lines = horizontal ? height : width
        let length = horizontal ? width : height
        let scale = 1 / Double(2 * r + 1)
        for line in 0..<lines {
            func at(_ i: Int) -> Int { horizontal ? line * width + i : i * width + line }
            var sum = 0.0
            for i in -r...r { sum += source[at(min(max(i, 0), length - 1))] }
            for i in 0..<length {
                target[at(i)] = sum * scale
                let add = min(i + r + 1, length - 1), drop = max(i - r, 0)
                sum += source[at(add)] - source[at(drop)]
            }
        }
    }

    public func snapshot() -> Bitmap {
        cairo_surface_flush(surface)
        let copy = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, Int32(width), Int32(height))!
        let cr = cairo_create(copy)!
        cairo_set_source_surface(cr, surface, 0, 0)
        cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE)
        cairo_paint(cr)
        cairo_destroy(cr)
        return Bitmap(owning: copy)
    }

    public func pixels() -> [UInt8] {
        cairo_surface_flush(surface)
        let stride = Int(cairo_image_surface_get_stride(surface))
        guard let data = cairo_image_surface_get_data(surface) else { return [] }
        var out = [UInt8](repeating: 0, count: width * height * 4)
        out.withUnsafeMutableBufferPointer { target in
            for y in 0..<height {
                (target.baseAddress! + y * width * 4).update(from: data + y * stride, count: width * 4)
            }
        }
        return out
    }

    public func png() -> [UInt8] {
        cairo_surface_flush(surface)
        return PNGWriter.encode(surface)
    }

    public func paint(_ bitmap: Bitmap, at x: Double, _ y: Double) {
        cairo_save(cr)
        cairo_identity_matrix(cr)
        cairo_set_source_surface(cr, bitmap.surface, x, y)
        cairo_paint(cr)
        cairo_restore(cr)
    }

    package func withCairo(_ body: (OpaquePointer) -> Void) { body(cr) }
}

enum PNGWriter {
    final class Sink {
        var bytes: [UInt8] = []
    }

    static func encode(_ surface: OpaquePointer) -> [UInt8] {
        let sink = Sink()
        let context = Unmanaged.passRetained(sink)
        cairo_surface_write_to_png_stream(surface, { closure, data, length in
            guard let closure, let data else { return CAIRO_STATUS_WRITE_ERROR }
            let sink = Unmanaged<Sink>.fromOpaque(closure).takeUnretainedValue()
            sink.bytes.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(length)))
            return CAIRO_STATUS_SUCCESS
        }, context.toOpaque())
        context.release()
        return sink.bytes
    }
}
