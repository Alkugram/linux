import CGtk
import Foundation
import LoomLinux

/// A picture uploaded once and drawn by the GPU as often as it is used: the contents of a layer.
public final class Texture {
    let texture: OpaquePointer
    /// Told apart by number, since a new texture can lie where a freed one did.
    let serial: Int
    public let width: Int
    public let height: Int

    nonisolated(unsafe) private static var made = 0

    private static func next() -> Int {
        made += 1
        return made
    }

    public convenience init?(canvas: Canvas) {
        self.init(surface: canvas.surface)
    }

    public convenience init?(bitmap: Bitmap) {
        self.init(surface: bitmap.surface)
    }

    private init?(surface: OpaquePointer) {
        cairo_surface_flush(surface)
        let width = Int(cairo_image_surface_get_width(surface)), height = Int(cairo_image_surface_get_height(surface))
        let stride = Int(cairo_image_surface_get_stride(surface))
        guard width > 0, height > 0, let data = cairo_image_surface_get_data(surface),
              let bytes = g_bytes_new(data, gsize(stride * height)) else { return nil }
        defer { g_bytes_unref(bytes) }
        guard let texture = gdk_memory_texture_new(Int32(width), Int32(height), GDK_MEMORY_B8G8R8A8_PREMULTIPLIED, bytes, gsize(stride)) else { return nil }
        self.texture = texture
        serial = Self.next()
        self.width = width
        self.height = height
    }

    init(owning texture: OpaquePointer) {
        self.texture = texture
        serial = Self.next()
        width = Int(gdk_texture_get_width(texture))
        height = Int(gdk_texture_get_height(texture))
    }

    /// Bytes the picture takes, on the GPU or off it.
    public var bytes: Int { width * height * 4 }

    deinit { g_object_unref(UnsafeMutableRawPointer(texture)) }
}

public struct Rect: Equatable {
    public var x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(_ r: graphene_rect_t) {
        self.init(x: Double(r.origin.x), y: Double(r.origin.y), width: Double(r.size.width), height: Double(r.size.height))
    }

    func touches(_ other: Rect) -> Bool {
        x <= other.x + other.width && other.x <= x + width && y <= other.y + other.height && other.y <= y + height
    }

    /// What two touching rectangles share, or an empty rectangle beside both.
    func common(_ other: Rect) -> Rect {
        let left = max(x, other.x), top = max(y, other.y)
        return Rect(x: left, y: top, width: max(0, min(x + width, other.x + other.width) - left), height: max(0, min(y + height, other.y + other.height) - top))
    }

    var values: [Double] { [x, y, width, height] }

    var graphene: graphene_rect_t {
        graphene_rect_t(origin: graphene_point_t(x: Float(x), y: Float(y)), size: graphene_size_t(width: Float(width), height: Float(height)))
    }
}

/// A rectangle with its corners rounded, each by its own radius: top left, top right, bottom right, bottom left.
public struct RoundedRect: Equatable {
    public var rect: Rect
    public var radii: (Double, Double, Double, Double)

    public init(_ rect: Rect, radii: (Double, Double, Double, Double) = (0, 0, 0, 0)) {
        self.rect = rect
        self.radii = radii
    }

    public static func == (a: RoundedRect, b: RoundedRect) -> Bool {
        a.rect == b.rect && a.radii == b.radii
    }

    var gsk: GskRoundedRect {
        func size(_ r: Double) -> graphene_size_t { graphene_size_t(width: Float(r), height: Float(r)) }
        return GskRoundedRect(bounds: rect.graphene, corner: (size(radii.0), size(radii.1), size(radii.2), size(radii.3)))
    }
}

/// One node of the tree GTK hands its GPU renderer each frame. Nodes are immutable and shared: the same node can
/// sit in several places of a tree, or of the next frame's tree.
public final class Node {
    let node: OpaquePointer
    private let made: Int
    private let parts: [Node]
    private let reach: Reach
    private let isMask: Bool

    /// How the area a node is looked at through carries over to what it is made of.
    private enum Reach {
        case same
        case moved(Flat)
        case inside(Rect)
        case everything
    }

    private init?(_ node: OpaquePointer?, _ kind: Kind, _ values: [Double], _ parts: [Node] = [], _ reach: Reach = .same) {
        guard let node else { return nil }
        self.node = node
        self.parts = parts
        self.reach = reach
        isMask = kind == .mask
        var hasher = Hasher()
        hasher.combine(kind)
        hasher.combine(values)
        made = hasher.finalize()
    }

    private enum Kind { case color, texture, nearest, group, transform, opacity, clip, mask, fill, stroke, linear, radial, shadow, border, blur, matrix }

    /// A number that stays the same from one tree to the next while what the tree draws inside `area` does, and nil
    /// when it draws nothing there: a picture of the area can then be kept instead of being drawn again.
    public func signature(in area: Rect) -> Int? { signature(area) }

    private func signature(_ area: Rect?) -> Int? {
        if let area {
            var bounds = graphene_rect_t()
            gsk_render_node_get_bounds(node, &bounds)
            guard area.touches(Rect(bounds)) else { return nil }
        }
        var below = area
        switch reach {
        case .same: break
        case .moved(let flat): below = area.map(flat.back)
        case .inside(let rect):
            below = area.map { $0.common(rect) } ?? rect
        case .everything: below = nil
        }
        if parts.isEmpty { return made }
        var hasher = Hasher()
        hasher.combine(made)
        var empty = true
        for (index, part) in parts.enumerated() {
            guard let seen = part.signature(below) else { continue }
            empty = false
            if isMask { hasher.combine(index) }
            hasher.combine(seen)
        }
        return empty ? nil : hasher.finalize()
    }

    deinit { gsk_render_node_unref(node) }

    private static func values(_ c: Color) -> [Double] { [c.r, c.g, c.b, c.a].map { Double($0) } }

    private static func values(_ stops: [(Double, Color)]) -> [Double] { stops.flatMap { [$0.0] + values($0.1) } }

    private static func values(_ s: RoundedRect) -> [Double] { s.rect.values + [s.radii.0, s.radii.1, s.radii.2, s.radii.3] }

    private static func values(_ path: PathBuilder) -> [Double] {
        path.elements.flatMap { element -> [Double] in
            switch element {
            case let .move(x, y): return [0, x, y]
            case let .line(x, y): return [1, x, y]
            case let .quad(cx, cy, x, y): return [2, cx, cy, x, y]
            case let .cubic(ax, ay, bx, by, x, y): return [3, ax, ay, bx, by, x, y]
            case .close: return [4]
            }
        }
    }

    private static func rgba(_ c: Color) -> GdkRGBA {
        GdkRGBA(red: Float(c.r), green: Float(c.g), blue: Float(c.b), alpha: Float(c.a))
    }

    public static func color(_ color: Color, _ rect: Rect) -> Node? {
        var rgba = rgba(color), bounds = rect.graphene
        return Node(gsk_color_node_new(&rgba, &bounds), .color, values(color) + rect.values)
    }

    /// The texture stretched over `rect`. Smooth textures are sampled by the GPU where they are drawn, so a
    /// picture stretched far past what a clip shows (a nine-slice piece) costs nothing extra; nearest-neighbour
    /// scaling goes through an offscreen the size of `rect`, so it is used only where that is small.
    public static func texture(_ texture: Texture, _ rect: Rect, smooth: Bool = true) -> Node? {
        var bounds = rect.graphene
        if smooth || rect.width * rect.height > 4096 * 4096 {
            return Node(gsk_texture_node_new(texture.texture, &bounds), .texture, [Double(texture.serial)] + rect.values)
        }
        return Node(gsk_texture_scale_node_new(texture.texture, &bounds, GSK_SCALING_FILTER_NEAREST), .nearest, [Double(texture.serial)] + rect.values)
    }

    public static func group(_ children: [Node]) -> Node? {
        if children.count == 1 { return children[0] }
        guard !children.isEmpty else { return nil }
        var nodes: [OpaquePointer?] = children.map(\.node)
        return nodes.withUnsafeMutableBufferPointer { Node(gsk_container_node_new($0.baseAddress, UInt32($0.count)), .group, [], children) }
    }

    /// A transform that stays in the plane, told to GTK as the moves, turns and scales it is made of. GTK does not
    /// look into a bare matrix: it takes one for a perspective and draws what is under it into a picture of its own
    /// first, once more for every layer nested in another.
    private struct Flat {
        let x: Double, y: Double
        let a: Double, b: Double, c: Double, d: Double

        /// Mirrored layers stay bare matrices: GTK 4.14 misplaces clips under a negative scale.
        init?(_ m: [Double]) {
            guard m[2] == 0, m[3] == 0, m[6] == 0, m[7] == 0, m[15] == 1 else { return nil }
            (a, b, c, d, x, y) = (m[0], m[1], m[4], m[5], m[12], m[13])
            guard b == 0 && c == 0 ? a > 0 && d > 0 : a * d - b * c > 0 else { return nil }
        }

        /// The smallest upright rectangle around `rect` before the transform.
        func back(_ rect: Rect) -> Rect {
            let det = a * d - b * c
            var xs: [Double] = [], ys: [Double] = []
            for (px, py) in [(rect.x, rect.y), (rect.x + rect.width, rect.y), (rect.x, rect.y + rect.height), (rect.x + rect.width, rect.y + rect.height)] {
                xs.append((d * (px - x) - c * (py - y)) / det)
                ys.append((a * (py - y) - b * (px - x)) / det)
            }
            return Rect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }

        var isIdentity: Bool { x == 0 && y == 0 && a == 1 && b == 0 && c == 0 && d == 1 }

        var transform: OpaquePointer? {
            var made: OpaquePointer?
            if x != 0 || y != 0 {
                var point = graphene_point_t(x: Float(x), y: Float(y))
                made = gsk_transform_translate(made, &point)
            }
            if b == 0, c == 0 { return a == 1 && d == 1 ? made : gsk_transform_scale(made, Float(a), Float(d)) }
            let length = (a * a + b * b).squareRoot(), degrees = 180 / Double.pi
            let height = (a * d - b * c) / length
            made = gsk_transform_rotate(made, Float(atan2(b, a) * degrees))
            made = gsk_transform_skew(made, Float(atan((a * c + b * d) / (length * height)) * degrees), 0)
            return gsk_transform_scale(made, Float(length), Float(height))
        }
    }

    /// `matrix` holds the 16 values of a Core Animation style transform, row by row, translation in the last row.
    public static func transform(_ child: Node, _ matrix: [Double]) -> Node? {
        guard matrix.count == 16 else { return nil }
        if let flat = Flat(matrix) {
            if flat.isIdentity { return child }
            let transform = flat.transform
            defer { gsk_transform_unref(transform) }
            return Node(gsk_transform_node_new(child.node, transform), .transform, matrix, [child], .moved(flat))
        }
        let m = graphene_matrix_alloc()
        defer { graphene_matrix_free(m) }
        let values = matrix.map(Float.init)
        values.withUnsafeBufferPointer { _ = graphene_matrix_init_from_float(m, $0.baseAddress) }
        guard let transform = gsk_transform_matrix(nil, m) else { return child }
        defer { gsk_transform_unref(transform) }
        return Node(gsk_transform_node_new(child.node, transform), .transform, matrix, [child], .everything)
    }

    public static func opacity(_ child: Node, _ alpha: Double) -> Node? {
        Node(gsk_opacity_node_new(child.node, Float(alpha)), .opacity, [alpha], [child])
    }

    public static func clip(_ child: Node, _ rect: Rect) -> Node? {
        var bounds = rect.graphene
        return Node(gsk_clip_node_new(child.node, &bounds), .clip, rect.values, [child], .inside(rect))
    }

    public static func clip(_ child: Node, _ shape: RoundedRect) -> Node? {
        var rounded = shape.gsk
        return Node(gsk_rounded_clip_node_new(child.node, &rounded), .clip, values(shape), [child], .inside(shape.rect))
    }

    public static func mask(_ source: Node, by mask: Node) -> Node? {
        Node(gsk_mask_node_new(source.node, mask.node, GSK_MASK_MODE_ALPHA), .mask, [], [source, mask])
    }

    private static func path(_ builder: PathBuilder) -> OpaquePointer? {
        let path = gsk_path_builder_new()
        for element in builder.elements {
            switch element {
            case let .move(x, y): gsk_path_builder_move_to(path, Float(x), Float(y))
            case let .line(x, y): gsk_path_builder_line_to(path, Float(x), Float(y))
            case let .quad(cx, cy, x, y): gsk_path_builder_quad_to(path, Float(cx), Float(cy), Float(x), Float(y))
            case let .cubic(ax, ay, bx, by, x, y): gsk_path_builder_cubic_to(path, Float(ax), Float(ay), Float(bx), Float(by), Float(x), Float(y))
            case .close: gsk_path_builder_close(path)
            }
        }
        return gsk_path_builder_free_to_path(path)
    }

    /// `child` where the path covers it.
    public static func fill(_ child: Node, _ path: PathBuilder, evenOdd: Bool) -> Node? {
        guard let made = Self.path(path) else { return nil }
        defer { gsk_path_unref(made) }
        return Node(gsk_fill_node_new(child.node, made, evenOdd ? GSK_FILL_RULE_EVEN_ODD : GSK_FILL_RULE_WINDING), .fill, [evenOdd ? 1 : 0] + values(path), [child])
    }

    /// `child` where a line along the path covers it.
    public static func stroke(_ child: Node, _ path: PathBuilder, _ style: Canvas.StrokeStyle) -> Node? {
        guard style.width > 0, let made = Self.path(path), let stroke = gsk_stroke_new(Float(style.width)) else { return nil }
        defer {
            gsk_path_unref(made)
            gsk_stroke_free(stroke)
        }
        gsk_stroke_set_line_cap(stroke, style.cap == .round ? GSK_LINE_CAP_ROUND : style.cap == .square ? GSK_LINE_CAP_SQUARE : GSK_LINE_CAP_BUTT)
        gsk_stroke_set_line_join(stroke, style.join == .round ? GSK_LINE_JOIN_ROUND : style.join == .bevel ? GSK_LINE_JOIN_BEVEL : GSK_LINE_JOIN_MITER)
        gsk_stroke_set_miter_limit(stroke, Float(style.miter))
        if !style.dashes.isEmpty, style.dashes.contains(where: { $0 > 0 }) {
            let dashes = style.dashes.map(Float.init)
            dashes.withUnsafeBufferPointer { gsk_stroke_set_dash(stroke, $0.baseAddress, gsize($0.count)) }
            gsk_stroke_set_dash_offset(stroke, Float(style.phase))
        }
        return Node(gsk_stroke_node_new(child.node, made, stroke), .stroke,
                    [style.width, style.cap == .round ? 1 : style.cap == .square ? 2 : 0, style.join == .round ? 1 : style.join == .bevel ? 2 : 0, style.miter, style.phase, Double(style.dashes.count)] + style.dashes + values(path), [child])
    }

    private static func stops(_ stops: [(Double, Color)]) -> [GskColorStop] {
        var last = 0.0
        return stops.map { offset, color in
            last = max(last, min(max(offset, 0), 1))
            return GskColorStop(offset: Float(last), color: rgba(color))
        }
    }

    public static func linearGradient(_ rect: Rect, from: (Double, Double), to: (Double, Double), _ stops: [(Double, Color)]) -> Node? {
        guard stops.count >= 2 else { return stops.first.flatMap { color($0.1, rect) } }
        var bounds = rect.graphene
        var start = graphene_point_t(x: Float(from.0), y: Float(from.1)), end = graphene_point_t(x: Float(to.0), y: Float(to.1))
        if start.x == end.x, start.y == end.y { end.x += 0.001 }
        var made = Self.stops(stops)
        return Node(gsk_linear_gradient_node_new(&bounds, &start, &end, &made, gsize(made.count)), .linear, rect.values + [from.0, from.1, to.0, to.1] + values(stops))
    }

    public static func radialGradient(_ rect: Rect, center: (Double, Double), radii: (Double, Double), _ stops: [(Double, Color)]) -> Node? {
        guard stops.count >= 2, radii.0 > 0, radii.1 > 0 else { return stops.first.flatMap { color($0.1, rect) } }
        var bounds = rect.graphene
        var middle = graphene_point_t(x: Float(center.0), y: Float(center.1))
        var made = Self.stops(stops)
        return Node(gsk_radial_gradient_node_new(&bounds, &middle, Float(radii.0), Float(radii.1), 0, 1, &made, gsize(made.count)), .radial, rect.values + [center.0, center.1, radii.0, radii.1] + values(stops))
    }

    /// `child` with a shadow of its own shape under it: `sigma` is the Gaussian's standard deviation.
    public static func shadow(_ child: Node, _ color: Color, dx: Double, dy: Double, sigma: Double) -> Node? {
        var shadow = GskShadow(color: rgba(color), dx: Float(dx), dy: Float(dy), radius: Float(max(0, sigma * 2)))
        return Node(gsk_shadow_node_new(child.node, &shadow, 1), .shadow, [dx, dy, sigma] + values(color), [child], .everything)
    }

    /// A line `width` wide along the inside of `shape`.
    public static func border(_ shape: RoundedRect, width: Double, _ color: Color) -> Node? {
        var outline = shape.gsk
        var widths: [Float] = [Float(width), Float(width), Float(width), Float(width)]
        var colors = [rgba(color), rgba(color), rgba(color), rgba(color)]
        return Node(gsk_border_node_new(&outline, &widths, &colors), .border, [width] + values(shape) + values(color))
    }

    public static func blur(_ child: Node, sigma: Double) -> Node? {
        guard sigma > 0 else { return child }
        return Node(gsk_blur_node_new(child.node, Float(sigma * 2)), .blur, [sigma], [child], .everything)
    }

    /// Scales saturation around Rec. 709 luma and adds `brightness` to each channel.
    public static func color(_ child: Node, saturation s: Double, brightness: Double) -> Node? {
        guard s != 1 || brightness != 0 else { return child }
        let r = 0.2126 * (1 - s), g = 0.7152 * (1 - s), b = 0.0722 * (1 - s)
        let values: [Float] = [
            Float(r + s), Float(r), Float(r), 0,
            Float(g), Float(g + s), Float(g), 0,
            Float(b), Float(b), Float(b + s), 0,
            0, 0, 0, 1,
        ]
        let m = graphene_matrix_alloc(), offset = graphene_vec4_alloc()
        defer {
            graphene_matrix_free(m)
            graphene_vec4_free(offset)
        }
        values.withUnsafeBufferPointer { _ = graphene_matrix_init_from_float(m, $0.baseAddress) }
        graphene_vec4_init(offset, Float(brightness), Float(brightness), Float(brightness), 0)
        return Node(gsk_color_matrix_node_new(child.node, m, offset), .matrix, [s, brightness], [child])
    }

    /// Writes the tree in GTK's text format, for inspecting with gtk4-rendernode-tool.
    public func write(to path: String) {
        _ = gsk_render_node_write_to_file(node, path, nil)
    }

    /// Draws the tree into pixels on the GPU when GTK has one, as a window would show it: tests compare this
    /// with what the software canvas draws.
    public func render(width: Int, height: Int, scale: Double = 1) -> Bitmap? {
        guard width > 0, height > 0, let renderer = Self.offscreen else { return nil }
        guard let root = scale == 1 ? self : Self.transform(self, [scale, 0, 0, 0, 0, scale, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]) else { return nil }
        var viewport = Rect(x: 0, y: 0, width: Double(width), height: Double(height)).graphene
        guard let texture = gsk_renderer_render_texture(renderer, root.node, &viewport) else { return nil }
        defer { g_object_unref(UnsafeMutableRawPointer(texture)) }
        guard let surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, Int32(width), Int32(height)) else { return nil }
        cairo_surface_flush(surface)
        gdk_texture_download(texture, cairo_image_surface_get_data(surface), gsize(cairo_image_surface_get_stride(surface)))
        cairo_surface_mark_dirty(surface)
        return Bitmap(owning: surface)
    }

    /// `area` of the tree, drawn at `scale` into a texture by `renderer`, or by an offscreen GPU renderer when
    /// there is none: what a backdrop blurs, drawn once instead of being nested in the tree again.
    func texture(of area: Rect, scale: Double, renderer: OpaquePointer?) -> Texture? {
        guard area.width > 0, area.height > 0, let renderer = renderer ?? Self.offscreen,
              let root = Self.transform(self, [scale, 0, 0, 0, 0, scale, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]) else { return nil }
        var viewport = Rect(x: area.x * scale, y: area.y * scale, width: (area.width * scale).rounded(.up), height: (area.height * scale).rounded(.up)).graphene
        return gsk_renderer_render_texture(renderer, root.node, &viewport).map(Texture.init(owning:))
    }

    public func texture(of area: Rect, scale: Double) -> Texture? {
        texture(of: area, scale: scale, renderer: nil)
    }

    nonisolated(unsafe) private static var made = false
    nonisolated(unsafe) private static var renderer: OpaquePointer?

    private static var offscreen: OpaquePointer? {
        if made { return renderer }
        made = true
        guard let display = gdk_display_get_default() else { return nil }
        for create in [gsk_gl_renderer_new, gsk_cairo_renderer_new] {
            guard let candidate = create() else { continue }
            if gsk_renderer_realize_for_display(candidate, display, nil) != 0 {
                renderer = candidate
                return candidate
            }
            g_object_unref(UnsafeMutableRawPointer(candidate))
        }
        return nil
    }

    /// The kind of renderer `render(width:height:)` uses, such as GskGLRenderer.
    public static var offscreenRenderer: String? {
        offscreen.map { String(cString: g_type_name_from_instance(UnsafeMutablePointer<GTypeInstance>($0))) }
    }
}

/// A drawing area that hands GTK a node tree when it has one and paints its canvas otherwise.
enum Surface {
    nonisolated(unsafe) private static var parentSnapshot: (@convention(c) (UnsafeMutablePointer<GtkWidget>?, OpaquePointer?) -> Void)?
    nonisolated(unsafe) static var scenes: [UnsafeMutableRawPointer: Node] = [:]

    static let type: GType = {
        let parent = gtk_drawing_area_get_type()
        var query = GTypeQuery()
        g_type_query(parent, &query)
        var info = GTypeInfo()
        info.class_size = UInt16(query.class_size)
        info.instance_size = UInt16(query.instance_size)
        info.class_init = { klass, _ in
            let widget = UnsafeMutableRawPointer(klass!).assumingMemoryBound(to: GtkWidgetClass.self)
            Surface.parentSnapshot = widget.pointee.snapshot
            widget.pointee.snapshot = { widget, snapshot in
                if let widget, let scene = Surface.scenes[UnsafeMutableRawPointer(widget)] {
                    gtk_snapshot_append_node(snapshot, scene.node)
                } else {
                    Surface.parentSnapshot?(widget, snapshot)
                }
            }
        }
        return g_type_register_static(parent, "LoomSurface", &info, GTypeFlags(rawValue: 0))
    }()

    static func make() -> UnsafeMutablePointer<GtkWidget> {
        UnsafeMutableRawPointer(g_object_new_with_properties(type, 0, nil, nil)!).assumingMemoryBound(to: GtkWidget.self)
    }
}
