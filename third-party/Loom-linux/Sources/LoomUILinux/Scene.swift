import Foundation
import LoomGeometry
import LoomLinux
import LoomLinuxGtk
import LoomUICore

/// Turns a layer tree into the node tree GTK's GPU renderer draws, the way Core Animation hands its render server
/// a layer tree: what a layer shows is uploaded once as a texture and kept while its contents stay the same, and
/// placing, clipping, fading, masking, shadows and blurs are composited on the GPU each frame.
final class LoomLinuxScene {
    private final class Entry {
        weak var key: AnyObject?
        let texture: Texture
        var frame: Int

        init(_ key: AnyObject, _ texture: Texture, _ frame: Int) {
            self.key = key
            self.texture = texture
            self.frame = frame
        }
    }

    private final class Group {
        var nodes: [Node] = []
        let wrap: (Node) -> Node?

        init(_ wrap: @escaping (Node) -> Node?) { self.wrap = wrap }
    }

    private var textures: [ObjectIdentifier: Entry] = [:]
    private var frame = 0
    private var scale: CGFloat = 1
    private var groups: [Group] = []
    private var size = CGSize.zero
    private var render: (Node, Rect, Double) -> Texture? = { _, _, _ in nil }
    private var bytes = 0
    private static let budget = 256 << 20

    private(set) var uploads = 0

    /// What lies behind a backdrop, kept for the next frame: most of a window stands still while one part moves.
    private struct Behind: Hashable {
        let signature: Int
        let box: CGRect
        let scale: CGFloat
    }

    private var kept: [Behind: Texture] = [:]
    private var used: [Behind: Texture] = [:]
    private(set) var backdropsDrawn = 0
    private(set) var backdropsKept = 0

    /// `render` draws an area of a tree into a texture, once per backdrop whose surroundings changed, on the GPU that draws the
    /// window: a backdrop then blurs a picture of what is behind it instead of holding that tree again.
    func build(_ root: LoomCoreLayer, scale: CGFloat, size: CGSize, render: @escaping (Node, Rect, Double) -> Texture?) -> Node? {
        frame += 1
        self.scale = scale
        self.size = size
        self.render = render
        root.prepareToRender()
        groups = [Group { $0 }]
        let shown = shown(root)
        body(shown, model: root, absolute: .identity)
        let node = close()
        self.render = { _, _, _ in nil }
        kept = used
        used = [:]
        if frame % 60 == 0 { trim(keepingFrames: 600) }
        return node
    }

    private func shown(_ layer: LoomCoreLayer) -> LoomCoreLayer {
        guard layer.animationKeys() != nil else { return layer }
        return layer.presentation() ?? layer
    }

    private func open(_ wrap: @escaping (Node) -> Node?) { groups.append(Group(wrap)) }

    private func add(_ node: Node?) {
        if let node { groups[groups.count - 1].nodes.append(node) }
    }

    @discardableResult
    private func close() -> Node? {
        let group = groups.removeLast()
        let node = Node.group(group.nodes).flatMap(group.wrap)
        if !groups.isEmpty { add(node) }
        return node
    }

    /// Everything drawn so far, in the root's space, as each open group would end up.
    private func behind() -> Node? {
        var carry: Node?
        for group in groups.reversed() {
            carry = Node.group(group.nodes + (carry.map { [$0] } ?? [])).flatMap(group.wrap)
        }
        return carry
    }

    private static func values(_ m: LoomTransform3D) -> [Double] {
        [m.m11, m.m12, m.m13, m.m14, m.m21, m.m22, m.m23, m.m24, m.m31, m.m32, m.m33, m.m34, m.m41, m.m42, m.m43, m.m44].map(Double.init)
    }

    private static func rect(_ r: CGRect) -> Rect {
        Rect(x: Double(r.minX), y: Double(r.minY), width: Double(r.width), height: Double(r.height))
    }

    private func child(_ sublayer: LoomCoreLayer, under parent: LoomCoreLayer, extra: LoomTransform3D?, absolute: LoomTransform3D) {
        let shown = shown(sublayer)
        guard !shown.isHidden, shown.opacity > 0 else { return }
        var matrix = shown.layerGeometry.matrix(under: parent.layerGeometry)
        if let extra { matrix = matrix.concatenating(extra) }
        guard shown.isDoubleSided || matrix.inverted().m33 > 0 else { return }
        open { Node.transform($0, Self.values(matrix)) }
        body(shown, model: sublayer, absolute: matrix.concatenating(absolute))
        close()
    }

    private func body(_ layer: LoomCoreLayer, model: LoomCoreLayer, absolute: LoomTransform3D) {
        var opened = 0
        if let mask = model.mask {
            let outer = groups
            groups = [Group { $0 }]
            child(mask, under: layer, extra: nil, absolute: absolute)
            let stencil = close()
            groups = outer
            guard let stencil else { return }
            open { Node.mask($0, by: stencil) }
            opened += 1
        }
        if layer.opacity < 1 {
            let alpha = Double(layer.opacity)
            open { Node.opacity($0, alpha) }
            opened += 1
        }
        if let radius = layer.blurRadius, radius > 0 {
            open { Node.blur($0, sigma: Double(radius)) }
            opened += 1
        }
        let outline = outline(layer.bounds, layer)
        shadow(layer, outline)
        if layer.masksToBounds {
            open { Node.clip($0, outline) }
        }
        if let filter = layer.backdropFilter, !filter.behindWindow, filter.radius > 0 || filter.saturation != 1 || filter.brightness != 0 {
            backdrop(filter, outline, absolute)
        }
        if let background = layer.backgroundColor, let color = LoomDrawingReplay.color(background), color.a > 0 {
            add(fill(color, outline))
        }
        if let gradient = layer as? LoomCoreGradientLayer { add(self.gradient(gradient, outline)) }
        if let image = layer.contents as? LoomCoreImage {
            contents(image, key: image, layer, absolute)
        } else if let drawing = layer.contents as? LoomDrawing {
            contents(LoomCoreImage(drawing: drawing), key: drawing, layer, absolute)
        }
        if let shape = layer as? LoomCoreShapeLayer { self.shape(shape) }
        if let emitter = model as? LoomCoreEmitterLayer { dust(emitter, absolute) }
        sublayers(model.sublayers ?? [], layer, absolute)
        if layer.masksToBounds { close() }
        if layer.borderWidth > 0, let border = layer.borderColor.flatMap(LoomDrawingReplay.color), border.a > 0 {
            add(Node.border(outline, width: Double(layer.borderWidth), border))
        }
        for _ in 0..<opened { close() }
    }

    private func sublayers(_ sublayers: [LoomCoreLayer], _ layer: LoomCoreLayer, _ absolute: LoomTransform3D) {
        let ordered = sublayers.enumerated().sorted { a, b in
            a.element.zPosition == b.element.zPosition ? a.offset < b.offset : a.element.zPosition < b.element.zPosition
        }.map(\.element)
        guard let replicator = layer as? LoomCoreReplicatorLayer else {
            for sublayer in ordered { child(sublayer, under: layer, extra: nil, absolute: absolute) }
            return
        }
        let anchor = layer.layerGeometry.anchor
        let step = replicator.instanceTransform
            .translatedBy(x: -anchor.x, y: -anchor.y, z: 0)
            .concatenating(LoomTransform3D(translationX: anchor.x, y: anchor.y, z: 0))
        var instance = LoomTransform3D.identity
        for _ in 0..<max(0, replicator.instanceCount) {
            for sublayer in ordered { child(sublayer, under: layer, extra: instance, absolute: absolute) }
            instance = instance.concatenating(step)
        }
    }

    private func outline(_ rect: CGRect, _ layer: LoomCoreLayer) -> RoundedRect {
        let r = Double(min(max(layer.cornerRadius, 0), min(rect.width, rect.height) / 2))
        let corners = layer.maskedCorners
        func corner(_ mask: LoomCACornerMask) -> Double { corners.contains(mask) ? r : 0 }
        return RoundedRect(Self.rect(rect), radii: (corner(.layerMinXMinYCorner), corner(.layerMaxXMinYCorner), corner(.layerMaxXMaxYCorner), corner(.layerMinXMaxYCorner)))
    }

    private func fill(_ color: Color, _ shape: RoundedRect) -> Node? {
        guard let flat = Node.color(color, shape.rect) else { return nil }
        if shape.radii == (0, 0, 0, 0) { return flat }
        return Node.clip(flat, shape)
    }

    private func shadow(_ layer: LoomCoreLayer, _ outline: RoundedRect) {
        guard layer.shadowOpacity > 0, let shadowColor = layer.shadowColor,
              var color = LoomDrawingReplay.color(shadowColor) else { return }
        color.a *= Double(layer.shadowOpacity)
        let cast: Node?
        if let path = layer.shadowPath {
            let bounds = path.boundingBox
            cast = Node.color(color, Self.rect(bounds)).flatMap { Node.fill($0, LoomDrawingReplay.builder(path, .identity), evenOdd: false) }
        } else if let background = layer.backgroundColor.flatMap(LoomDrawingReplay.color), background.a > 0 {
            cast = fill(background, outline)
        } else {
            return
        }
        guard let cast else { return }
        add(Node.shadow(cast, color, dx: Double(layer.shadowOffset.width), dy: Double(layer.shadowOffset.height), sigma: Double(layer.shadowRadius)))
    }

    private func picture(of behind: Node, in box: CGRect) -> Texture? {
        guard let signature = behind.signature(in: Self.rect(box.insetBy(dx: -1, dy: -1))) else { return nil }
        let key = Behind(signature: signature, box: box, scale: scale)
        if let same = used[key] ?? kept[key] {
            backdropsKept += 1
            used[key] = same
            return same
        }
        backdropsDrawn += 1
        let made = render(behind, Self.rect(box), Double(scale))
        used[key] = made
        return made
    }

    private func backdrop(_ filter: LoomBackdropFilter, _ outline: RoundedRect, _ absolute: LoomTransform3D) {
        let det = absolute.m11 * absolute.m22 - absolute.m12 * absolute.m21
        let k = Double(abs(det).squareRoot() * scale)
        guard k > 0, let behind = behind() else { return }
        let sigma = Double(filter.radius) / k
        let area = outline.rect
        let local = CGRect(x: area.x, y: area.y, width: area.width, height: area.height)
        let corners = [CGPoint(x: local.minX, y: local.minY), CGPoint(x: local.maxX, y: local.minY), CGPoint(x: local.minX, y: local.maxY), CGPoint(x: local.maxX, y: local.maxY)].map { p -> CGPoint in
            let w = p.x * absolute.m14 + p.y * absolute.m24 + absolute.m44
            return CGPoint(x: (p.x * absolute.m11 + p.y * absolute.m21 + absolute.m41) / w, y: (p.x * absolute.m12 + p.y * absolute.m22 + absolute.m42) / w)
        }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        func down(_ v: CGFloat) -> CGFloat { (v * scale).rounded(.down) / scale }
        func up(_ v: CGFloat) -> CGFloat { (v * scale).rounded(.up) / scale }
        let box = CGRect(x: down(xs.min()!), y: down(ys.min()!), width: 0, height: 0)
            .union(CGRect(x: up(xs.max()!), y: up(ys.max()!), width: 0, height: 0))
            .intersection(CGRect(origin: .zero, size: size))
        guard !box.isNull, box.width > 0, box.height > 0,
              let picture = picture(of: behind, in: box),
              let placed = Node.texture(picture, Rect(x: Double(box.minX), y: Double(box.minY), width: Double(picture.width) / Double(scale), height: Double(picture.height) / Double(scale))),
              let under = Node.transform(placed, Self.values(absolute.inverted())),
              let sampled = clamped(under, area, pad: sigma * 3, edge: 1 / k),
              let blurred = Node.blur(sampled, sigma: sigma),
              let tinted = Node.color(blurred, saturation: Double(filter.saturation), brightness: Double(filter.brightness)) else { return }
        add(outline.radii == (0, 0, 0, 0) ? Node.clip(tinted, area) : Node.clip(tinted, outline))
    }

    /// What lies inside `area`, with its outermost pixels stretched `pad` further out on every side: the blur then
    /// sees only what is under the backdrop, as Core Animation's backdrops do, instead of fading at the edges or
    /// pulling in what lies beside it.
    private func clamped(_ node: Node, _ area: Rect, pad: Double, edge: Double) -> Node? {
        guard pad > 0, area.width > 2 * edge, area.height > 2 * edge else { return Node.clip(node, area) }
        let s = pad / edge
        let columns: [(Double, Double, Double, Double)] = [
            (area.x, edge, s, area.x - pad - area.x * s),
            (area.x, area.width, 1, 0),
            (area.x + area.width - edge, edge, s, area.x + area.width - (area.x + area.width - edge) * s),
        ]
        let rows: [(Double, Double, Double, Double)] = [
            (area.y, edge, s, area.y - pad - area.y * s),
            (area.y, area.height, 1, 0),
            (area.y + area.height - edge, edge, s, area.y + area.height - (area.y + area.height - edge) * s),
        ]
        var pieces: [Node] = []
        for (x, width, sx, tx) in columns {
            for (y, height, sy, ty) in rows {
                guard let strip = Node.clip(node, Rect(x: x, y: y, width: width, height: height)) else { continue }
                if sx == 1, sy == 1 {
                    pieces.append(strip)
                } else if let stretched = Node.transform(strip, [sx, 0, 0, 0, 0, sy, 0, 0, 0, 0, 1, 0, tx, ty, 0, 1]) {
                    pieces.append(stretched)
                }
            }
        }
        return Node.group(pieces)
    }

    private func gradient(_ layer: LoomCoreGradientLayer, _ outline: RoundedRect) -> Node? {
        guard let colors = layer.colors?.compactMap({ ($0 as? LoomCGColor).flatMap(LoomDrawingReplay.color) }), !colors.isEmpty else { return nil }
        let locations = layer.locations?.map { $0.doubleValue }
        let stops = colors.enumerated().map { index, color in
            (locations.flatMap { index < $0.count ? $0[index] : nil } ?? (colors.count == 1 ? 0 : Double(index) / Double(colors.count - 1)), color)
        }
        let bounds = layer.bounds
        func point(_ unit: CGPoint) -> (Double, Double) {
            (Double(bounds.minX + unit.x * bounds.width), Double(bounds.minY + unit.y * bounds.height))
        }
        let node: Node?
        if layer.type == .radial {
            let width = Double(abs(layer.endPoint.x - layer.startPoint.x) * bounds.width)
            let height = Double(abs(layer.endPoint.y - layer.startPoint.y) * bounds.height)
            node = Node.radialGradient(outline.rect, center: point(layer.startPoint), radii: (width, height), stops)
        } else {
            node = Node.linearGradient(outline.rect, from: point(layer.startPoint), to: point(layer.endPoint), stops)
        }
        guard let node else { return nil }
        return outline.radii == (0, 0, 0, 0) ? node : Node.clip(node, outline)
    }

    /// Particles are a new picture each frame, uploaded and forgotten.
    private func dust(_ emitter: LoomCoreEmitterLayer, _ absolute: LoomTransform3D) {
        if absolute.isAffine, !emitter.bounds.applying(absolute.affineTransform).intersects(CGRect(origin: .zero, size: size)) { return }
        guard let dust = emitter.dust(at: LoomCACurrentMediaTime(), scale: scale),
              let bitmap = Bitmap(bgra: dust.bgra, width: dust.width, height: dust.height, stride: dust.width * 4), let texture = Texture(bitmap: bitmap) else { return }
        let bounds = emitter.bounds
        add(Node.texture(texture, Rect(x: Double(bounds.minX), y: Double(bounds.minY), width: Double(CGFloat(dust.width) / scale), height: Double(CGFloat(dust.height) / scale)), smooth: true))
    }

    private func shape(_ layer: LoomCoreShapeLayer) {
        guard let path = layer.path else { return }
        let bounds = path.boundingBox
        if let fill = layer.fillColor.flatMap(LoomDrawingReplay.color), fill.a > 0, !bounds.isNull,
           let paint = Node.color(fill, Self.rect(bounds)) {
            add(Node.fill(paint, LoomDrawingReplay.builder(path, .identity), evenOdd: layer.fillRule == .evenOdd))
        }
        guard let stroke = layer.strokeColor.flatMap(LoomDrawingReplay.color), stroke.a > 0, layer.lineWidth > 0,
              layer.strokeEnd > layer.strokeStart, !bounds.isNull else { return }
        let traced = layer.strokeStart <= 0 && layer.strokeEnd >= 1 ? path : path.trimmed(from: layer.strokeStart, to: layer.strokeEnd)
        let reach = layer.lineWidth * max(1, layer.miterLimit)
        guard let paint = Node.color(stroke, Self.rect(bounds.insetBy(dx: -reach, dy: -reach))) else { return }
        let style = Canvas.StrokeStyle(
            width: Double(layer.lineWidth),
            cap: layer.lineCap == .round ? .round : layer.lineCap == .square ? .square : .butt,
            join: layer.lineJoin == .round ? .round : layer.lineJoin == .bevel ? .bevel : .miter,
            miter: Double(layer.miterLimit),
            dashes: layer.lineDashPattern?.map(\.doubleValue) ?? [],
            phase: Double(layer.lineDashPhase)
        )
        add(Node.stroke(paint, LoomDrawingReplay.builder(traced, .identity), style))
    }

    /// Drops textures whose contents are gone or unused for `frames`, then the least recently used ones while
    /// they take more than the budget.
    private func trim(keepingFrames frames: Int) {
        textures = textures.filter { $0.value.key != nil && frame - $0.value.frame < frames }
        bytes = textures.values.reduce(0) { $0 + $1.texture.bytes }
        guard bytes > Self.budget else { return }
        for (id, entry) in textures.sorted(by: { $0.value.frame < $1.value.frame }) where entry.frame < frame {
            textures[id] = nil
            bytes -= entry.texture.bytes
            if bytes <= Self.budget { break }
        }
    }

    private func texture(_ image: LoomCoreImage, key: AnyObject) -> Texture? {
        let id = ObjectIdentifier(key)
        if let hit = textures[id], hit.key === key {
            hit.frame = frame
            return hit.texture
        }
        let made: Texture?
        if image.drawing != nil {
            made = LoomDrawingReplay.canvas(for: image).flatMap(Texture.init(canvas:))
        } else {
            made = LoomBitmapCache.bitmap(image).flatMap(Texture.init(bitmap:))
        }
        guard let made else { return nil }
        uploads += 1
        textures[id] = Entry(key, made, frame)
        bytes += made.bytes
        if bytes > Self.budget { trim(keepingFrames: 600) }
        return made
    }

    private func contents(_ image: LoomCoreImage, key: AnyObject, _ layer: LoomCoreLayer, _ absolute: LoomTransform3D) {
        let source = layer.contentsRect
        let scale = layer.contentsScale > 0 ? layer.contentsScale : 1
        let size = CGSize(width: CGFloat(image.width) * source.width / scale, height: CGFloat(image.height) * source.height / scale)
        let bounds = layer.bounds
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0, let texture = texture(image, key: key) else { return }
        let smooth = layer.magnificationFilter != .nearest
        let flipped = layer.contentsAreFlipped()
        let target = placed(size, flipped: flipped, layer)
        let center = layer.contentsCenter
        let device = absolute.isAffine ? absolute.affineTransform.concatenating(CGAffineTransform(scaleX: self.scale, y: self.scale)) : nil
        if center == CGRect(x: 0, y: 0, width: 1, height: 1) {
            piece(texture, part: source, in: snappedOrigin(target, device), flipped: flipped, smooth)
            return
        }
        for x in Span.three(center.minX, center.width, natural: size.width, at: target.minX, over: target.width) {
            for y in Span.three(center.minY, center.height, natural: size.height, at: target.minY, over: target.height) {
                let part = CGRect(x: source.minX + x.from * source.width, y: source.minY + y.from * source.height, width: x.size * source.width, height: y.size * source.height)
                piece(texture, part: part, in: snapped(CGRect(x: x.start, y: y.start, width: x.length, height: y.length), device), flipped: flipped, smooth)
            }
        }
    }

    /// Draws `part` of the texture (in unit coordinates of the picture, from its bottom as Core Graphics counts)
    /// stretched over `target`, upright as Core Graphics would draw it unless the layer's contents are flipped.
    private func piece(_ texture: Texture, part: CGRect, in target: CGRect, flipped: Bool, _ smooth: Bool) {
        guard part.width > 0, part.height > 0, target.width > 0, target.height > 0 else { return }
        let width = target.width / part.width, height = target.height / part.height
        let full = CGRect(x: target.minX - part.minX * width, y: target.minY - part.minY * height, width: width, height: height)
        guard var node = Node.texture(texture, Self.rect(full), smooth: smooth) else { return }
        if !flipped {
            let turn = Double(full.minY + full.maxY)
            guard let turned = Node.transform(node, [1, 0, 0, 0, 0, -1, 0, 0, 0, 0, 1, 0, 0, turn, 0, 1]) else { return }
            node = turned
        }
        if target != full { node = Node.clip(node, Self.rect(target)) ?? node }
        add(node)
    }

    /// `rect` moved by under a device pixel so its corner lies on one, which keeps text and edges drawn one to one
    /// as sharp as the software canvas draws them.
    private func snappedOrigin(_ rect: CGRect, _ device: CGAffineTransform?) -> CGRect {
        guard let m = device, m.b == 0, m.c == 0, m.a != 0, m.d != 0 else { return rect }
        let d = rect.applying(m)
        let x = (d.minX.rounded() - d.minX) / m.a, y = (d.minY.rounded() - d.minY) / m.d
        return rect.offsetBy(dx: x, dy: y)
    }

    private func snapped(_ rect: CGRect, _ device: CGAffineTransform?) -> CGRect {
        guard let m = device, m.b == 0, m.c == 0, m.a != 0, m.d != 0 else { return rect }
        let d = rect.applying(m)
        let x0 = d.minX.rounded(), x1 = d.maxX.rounded(), y0 = d.minY.rounded(), y1 = d.maxY.rounded()
        guard x1 > x0, y1 > y0 else { return rect }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).applying(m.inverted())
    }

    private struct Span {
        let from: CGFloat
        let size: CGFloat
        let start: CGFloat
        let length: CGFloat

        static func three(_ low: CGFloat, _ middle: CGFloat, natural: CGFloat, at start: CGFloat, over full: CGFloat) -> [Span] {
            let high = max(0, 1 - low - middle)
            let edges = (low + high) * natural
            let fit = edges > full ? full / edges : 1
            let lead = low * natural * fit, trail = high * natural * fit
            return [
                Span(from: 0, size: low, start: start, length: lead),
                Span(from: low, size: middle, start: start + lead, length: full - lead - trail),
                Span(from: low + middle, size: high, start: start + full - trail, length: trail),
            ].filter { $0.size > 0 && $0.length > 0 }
        }
    }

    private func placed(_ size: CGSize, flipped: Bool, _ layer: LoomCoreLayer) -> CGRect {
        let bounds = layer.bounds
        let gravity = layer.contentsGravity
        if gravity == .resize { return bounds }
        var fitted = size
        if gravity == .resizeAspect || gravity == .resizeAspectFill {
            let x = bounds.width / size.width, y = bounds.height / size.height
            let scale = gravity == .resizeAspect ? min(x, y) : max(x, y)
            fitted = CGSize(width: size.width * scale, height: size.height * scale)
        }
        var origin = CGPoint(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2)
        if gravity == .left || gravity == .topLeft || gravity == .bottomLeft { origin.x = bounds.minX }
        if gravity == .right || gravity == .topRight || gravity == .bottomRight { origin.x = bounds.maxX - fitted.width }
        let low = bounds.minY, high = bounds.maxY - fitted.height
        if gravity == .top || gravity == .topLeft || gravity == .topRight { origin.y = flipped ? low : high }
        if gravity == .bottom || gravity == .bottomLeft || gravity == .bottomRight { origin.y = flipped ? high : low }
        return CGRect(origin: origin, size: fitted)
    }
}
