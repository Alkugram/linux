import Foundation
import LoomGeometry
import LoomLinux
import LoomUICore

enum LoomDrawingReplay {
    private static let sRGB = LoomColorSpace(name: LoomColorSpace.sRGB)!

    static func render(_ drawing: LoomDrawing, into canvas: Canvas) {
        replay(drawing, upright(drawing), canvas)
    }

    static func canvas(for image: LoomCoreImage) -> Canvas? {
        guard let canvas = Canvas(width: image.width, height: image.height) else { return nil }
        if let drawing = image.drawing {
            render(drawing, into: canvas)
        } else if let bitmap = LoomBitmapCache.bitmap(image) {
            canvas.drawBitmap(bitmap, .identity, alpha: 1, smooth: false)
        } else {
            return nil
        }
        return canvas
    }

    private static func upright(_ drawing: LoomDrawing) -> CGAffineTransform {
        CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(drawing.height))
    }

    static func color(_ color: LoomCGColor) -> Color? {
        guard let k = color.converted(to: sRGB, intent: .defaultIntent, options: nil)?.components, k.count == 4 else { return nil }
        func unit(_ value: CGFloat) -> Double { Double(min(max(value, 0), 1)) }
        return Color(r: unit(k[0]), g: unit(k[1]), b: unit(k[2]), a: unit(k[3]))
    }

    private static func matrix(_ m: CGAffineTransform) -> Matrix {
        Matrix(Double(m.a), Double(m.b), Double(m.c), Double(m.d), Double(m.tx), Double(m.ty))
    }

    private static func replay(_ drawing: LoomDrawing, _ flip: CGAffineTransform, _ canvas: Canvas) {
        var composites: [LoomCGBlendMode] = []
        let base = canvas.depth
        for command in drawing.commands {
            switch command {
            case let .fill(path, rule, paint):
                guard let color = color(paint) else { continue }
                use(paint, canvas)
                canvas.fillPath(builder(path, flip), rule == .evenOdd, color)
            case let .stroke(path, stroke, paint):
                guard let color = color(paint), stroke.width > 0 else { continue }
                use(paint, canvas)
                let t = stroke.transform
                guard t.a * t.d - t.b * t.c != 0 else { continue }
                canvas.strokePath(builder(path, t.inverted()), color, style(stroke), matrix(t.concatenating(flip)))
            case let .linearGradient(gradient):
                use(gradient.blendMode, canvas)
                linear(gradient, CGFloat(drawing.width), CGFloat(drawing.height), flip, canvas)
            case let .radialGradient(gradient):
                use(gradient.blendMode, canvas)
                radial(gradient, flip, canvas)
            case let .image(drawn):
                use(drawn.blendMode, canvas)
                image(drawn, flip, canvas)
            case let .clip(path, rule):
                canvas.pushClip(builder(path, flip), rule == .evenOdd)
            case let .clipStroke(path, stroke):
                let t = stroke.transform
                if t.a * t.d - t.b * t.c != 0, stroke.width > 0 {
                    canvas.pushStrokeClip(builder(path, t.inverted()), style(stroke), matrix(t.concatenating(flip)))
                } else {
                    canvas.pushClip(PathBuilder(), false)
                }
            case let .clipImage(mask, transform):
                self.mask(mask, transform.concatenating(flip), canvas)
            case let .unclip(count):
                for _ in 0..<count where canvas.depth > base { canvas.popClip() }
            case let .clear(path):
                canvas.clearPath(builder(path, flip))
            case let .backdrop(path, filter):
                canvas.backdrop(builder(path, flip), sigma: Double(filter.radius),
                                saturation: Double(filter.saturation), brightness: Double(filter.brightness))
            case let .beginLayer(alpha, mode):
                composites.append(mode)
                canvas.pushOpacity(Double(min(max(alpha, 0), 1)))
            case .endLayer:
                guard let mode = composites.popLast() else { continue }
                use(mode, canvas)
                canvas.popOpacity()
                canvas.setBlend(.over)
            case let .glyphs(glyphs):
                guard let line = glyphs.line as? TextLine, let color = color(glyphs.paint) else { continue }
                use(glyphs.paint, canvas)
                canvas.drawRun(line, glyphs.run, matrix(glyphs.transform.concatenating(flip)), color)
            }
        }
        while canvas.depth > base { canvas.popClip() }
        canvas.setBlend(.over)
        canvas.setShadow(0, 0, 0, nil)
    }

    private static func style(_ stroke: LoomDrawingStroke) -> Canvas.StrokeStyle {
        let pattern = dashes(stroke.dashes)
        let cap: LineCap = stroke.cap == .round ? .round : stroke.cap == .square ? .square : .butt
        let join: LineJoin = stroke.join == .round ? .round : stroke.join == .bevel ? .bevel : .miter
        return Canvas.StrokeStyle(width: Double(stroke.width), cap: cap, join: join, miter: Double(stroke.miterLimit), dashes: pattern.map(Double.init), phase: pattern.isEmpty ? 0 : Double(phaseInPattern(stroke.dashPhase, pattern)))
    }

    private static func use(_ mode: LoomCGBlendMode, _ canvas: Canvas) {
        canvas.setShadow(0, 0, 0, nil)
        canvas.setBlend(blend(mode))
    }

    private static func use(_ paint: LoomDrawingPaint, _ canvas: Canvas) {
        canvas.setBlend(blend(paint.blendMode))
        if let shadow = paint.shadow, let shade = color(shadow.color) {
            canvas.setShadow(Double(shadow.offset.width), Double(-shadow.offset.height), Double(shadow.blur), shade)
        } else {
            canvas.setShadow(0, 0, 0, nil)
        }
    }

    static func blend(_ mode: LoomCGBlendMode) -> Blend {
        switch mode {
        case .normal: return .over
        case .multiply: return .multiply
        case .screen: return .screen
        case .overlay: return .overlay
        case .darken: return .darken
        case .lighten: return .lighten
        case .colorDodge: return .colorDodge
        case .colorBurn: return .colorBurn
        case .softLight: return .softLight
        case .hardLight: return .hardLight
        case .difference: return .difference
        case .exclusion: return .exclusion
        case .hue: return .hue
        case .saturation: return .saturation
        case .color: return .color
        case .luminosity: return .luminosity
        case .clear: return .clear
        case .copy: return .copy
        case .sourceIn: return .sourceIn
        case .sourceOut: return .sourceOut
        case .sourceAtop: return .sourceAtop
        case .destinationOver: return .destinationOver
        case .destinationIn: return .destinationIn
        case .destinationOut: return .destinationOut
        case .destinationAtop: return .destinationAtop
        case .xor: return .xor
        case .plusDarker: return .multiply
        case .plusLighter: return .add
        }
    }

    private static func color(_ paint: LoomDrawingPaint) -> Color? {
        if paint.blendMode == .clear { return Color(r: 0, g: 0, b: 0, a: 0) }
        guard var value = color(paint.color) else { return nil }
        value.a *= Double(min(max(paint.alpha, 0), 1))
        return value
    }

    private static func pixelSpace(_ image: LoomCoreImage) -> CGAffineTransform {
        CGAffineTransform(a: 1 / CGFloat(image.width), b: 0, c: 0, d: -1 / CGFloat(image.height), tx: 0, ty: 1)
    }

    private static func image(_ drawn: LoomDrawingImage, _ flip: CGAffineTransform, _ canvas: Canvas) {
        let placed = drawn.transform.concatenating(flip)
        guard let drawing = drawn.image.drawing else {
            guard let bitmap = LoomBitmapCache.bitmap(drawn.image) else { return }
            canvas.drawBitmap(bitmap, matrix(pixelSpace(drawn.image).concatenating(placed)), alpha: Double(drawn.alpha), smooth: drawn.interpolationQuality != .none)
            return
        }
        let frame = LoomMutablePath()
        frame.addRect(CGRect(x: 0, y: 0, width: 1, height: 1))
        canvas.pushClip(builder(frame, placed), false)
        canvas.pushOpacity(Double(min(max(drawn.alpha, 0), 1)))
        let scaled = CGAffineTransform(scaleX: 1 / CGFloat(drawing.width), y: 1 / CGFloat(drawing.height))
        replay(drawing, scaled.concatenating(placed), canvas)
        canvas.popOpacity()
        canvas.popClip()
    }

    private static func mask(_ image: LoomCoreImage, _ placed: CGAffineTransform, _ canvas: Canvas) {
        guard placed.a * placed.d - placed.b * placed.c != 0 else {
            canvas.pushClip(PathBuilder(), false)
            return
        }
        canvas.beginMask(image.width, image.height)
        if let drawing = image.drawing {
            replay(drawing, upright(drawing), canvas)
        } else if let bitmap = LoomBitmapCache.bitmap(image) {
            canvas.drawBitmap(bitmap, .identity, alpha: 1, smooth: false)
        }
        canvas.endMask(matrix(pixelSpace(image).concatenating(placed)))
    }

    private static func radial(_ drawn: LoomDrawingRadialGradient, _ flip: CGAffineTransform, _ canvas: Canvas) {
        var inner = max(0, drawn.startRadius), outer = max(0, drawn.endRadius)
        var origin = drawn.startCenter, center = drawn.endCenter
        var before = drawn.options.contains(.drawsBeforeStartLocation), after = drawn.options.contains(.drawsAfterEndLocation)
        let reversed = inner > outer
        if reversed {
            swap(&inner, &outer)
            swap(&origin, &center)
            swap(&before, &after)
        }
        let m = drawn.transform.concatenating(flip)
        guard outer > 0, m.a * m.d - m.b * m.c != 0 else { return }
        let bounded = !after || (inner > 0 && !before)
        if bounded {
            let band = LoomMutablePath()
            if after {
                band.addRect(CGRect(x: -1e6, y: -1e6, width: 2e6, height: 2e6))
            } else {
                band.addEllipse(in: CGRect(x: center.x - outer, y: center.y - outer, width: outer * 2, height: outer * 2))
            }
            if inner > 0, !before {
                band.addEllipse(in: CGRect(x: origin.x - inner, y: origin.y - inner, width: inner * 2, height: inner * 2))
            }
            canvas.pushClip(builder(band, m), true)
        }
        var stops = Array(zip(drawn.gradient.colors, drawn.gradient.locations))
        if reversed { stops = stops.reversed().map { ($0.0, 1 - $0.1) } }
        addStops(stops.map { ($0.0, (inner + $0.1 * (outer - inner)) / outer) }, drawn.alpha, drawn.blendMode, canvas)
        canvas.fillRadialGradient(center: Double(center.x), Double(center.y), radius: Double(outer), origin: Double(origin.x), Double(origin.y), matrix(m))
        if bounded { canvas.popClip() }
    }

    private static func addStops(_ stops: [(LoomCGColor, CGFloat)], _ opacity: CGFloat, _ mode: LoomCGBlendMode, _ canvas: Canvas) {
        let alpha = Double(min(max(opacity, 0), 1))
        for (value, location) in stops {
            guard var stop = color(value) else { continue }
            stop.a = mode == .clear ? 0 : stop.a * alpha
            canvas.addStop(Double(location), stop)
        }
    }

    private static func linear(_ drawn: LoomDrawingGradient, _ width: CGFloat, _ height: CGFloat, _ flip: CGAffineTransform, _ canvas: Canvas) {
        let start = drawn.start.applying(flip), end = drawn.end.applying(flip)
        let dx = end.x - start.x, dy = end.y - start.y
        let length = (dx * dx + dy * dy).squareRoot()
        guard length > 0 else { return }
        let ux = dx / length, uy = dy / length
        let reach = 2 * (width + height + abs(start.x) + abs(start.y) + abs(end.x) + abs(end.y))
        let before = drawn.options.contains(.drawsBeforeStartLocation) ? reach : 0
        let after = drawn.options.contains(.drawsAfterEndLocation) ? reach : 0
        let banded = before == 0 || after == 0
        if banded {
            let a = CGPoint(x: start.x - ux * before, y: start.y - uy * before)
            let b = CGPoint(x: end.x + ux * after, y: end.y + uy * after)
            let nx = -uy * reach, ny = ux * reach
            let band = PathBuilder()
            band.moveTo(Double(a.x + nx), Double(a.y + ny))
            band.lineTo(Double(b.x + nx), Double(b.y + ny))
            band.lineTo(Double(b.x - nx), Double(b.y - ny))
            band.lineTo(Double(a.x - nx), Double(a.y - ny))
            band.close()
            canvas.pushClip(band, false)
        }
        addStops(Array(zip(drawn.gradient.colors, drawn.gradient.locations)), drawn.alpha, drawn.blendMode, canvas)
        canvas.fillLinearGradient(Double(start.x), Double(start.y), Double(end.x), Double(end.y))
        if banded { canvas.popClip() }
    }

    private static func dashes(_ lengths: [CGFloat]) -> [CGFloat] {
        guard !lengths.isEmpty, lengths.allSatisfy({ $0 >= 0 }), lengths.contains(where: { $0 > 0 }) else { return [] }
        return lengths.count % 2 == 0 ? lengths : lengths + lengths
    }

    private static func phaseInPattern(_ phase: CGFloat, _ pattern: [CGFloat]) -> CGFloat {
        let total = pattern.reduce(0, +)
        let wrapped = phase.truncatingRemainder(dividingBy: total)
        return wrapped < 0 ? wrapped + total : wrapped
    }

    static func builder(_ path: LoomPath, _ t: CGAffineTransform) -> PathBuilder {
        let builder = PathBuilder()
        path.forEachElement { element in
            let p = element.points
            func at(_ i: Int) -> (Double, Double) {
                let q = p[i].applying(t)
                return (Double(q.x), Double(q.y))
            }
            switch element.type {
            case .moveToPoint:
                let a = at(0)
                builder.moveTo(a.0, a.1)
            case .addLineToPoint:
                let a = at(0)
                builder.lineTo(a.0, a.1)
            case .addQuadCurveToPoint:
                let c = at(0), a = at(1)
                builder.quadTo(c.0, c.1, a.0, a.1)
            case .addCurveToPoint:
                let c1 = at(0), c2 = at(1), a = at(2)
                builder.cubicTo(c1.0, c1.1, c2.0, c2.1, a.0, a.1)
            case .closeSubpath:
                builder.close()
            }
        }
        return builder
    }
}

enum LoomBitmapCache {
    private final class Entry {
        weak var image: LoomCoreImage?
        let bitmap: Bitmap

        init(_ image: LoomCoreImage, _ bitmap: Bitmap) {
            self.image = image
            self.bitmap = bitmap
        }
    }

    private static var entries: [ObjectIdentifier: Entry] = [:]
    private static let lock = NSLock()

    static func bitmap(_ image: LoomCoreImage) -> Bitmap? {
        lock.lock()
        defer { lock.unlock() }
        let key = ObjectIdentifier(image)
        if let hit = entries[key], hit.image === image { return hit.bitmap }
        guard let pixels = image.premultipliedBGRA(), let bitmap = Bitmap(bgra: pixels, width: image.width, height: image.height, stride: image.width * 4) else { return nil }
        if entries.count > 512 { entries = entries.filter { $0.value.image != nil } }
        entries[key] = Entry(image, bitmap)
        return bitmap
    }
}
