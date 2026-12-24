import Foundation
import LoomLinux
import LoomUICore

/// An entity's placement; its own struct so Paint needs no Cairo.
struct Matrix4 {
    var center: CGPoint, scale: Double, rotation: Double, mirrored: Bool
    var matrix: Matrix {
        let c = cos(rotation) * scale, s = sin(rotation) * scale, f = mirrored ? -1.0 : 1.0
        return Matrix(c * f, s * f, -s, c, center.x, center.y)
    }
}

/// A path given in one space and built in the canvas's pixels.
struct Outline {
    let path = PathBuilder()
    let m: Matrix
    init(_ m: Matrix) { self.m = m }
    func move(_ p: CGPoint) { let q = m(p); path.moveTo(q.x, q.y) }
    func line(_ p: CGPoint) { let q = m(p); path.lineTo(q.x, q.y) }
    func quad(_ c: CGPoint, _ p: CGPoint) { let k = m(c), q = m(p); path.quadTo(k.x, k.y, q.x, q.y) }
    func close() { path.close() }
    /// An arc as curves, from `start` to `end` (radians), joined to the path by a line unless it begins it.
    func arc(_ c: CGPoint, _ rx: Double, _ ry: Double, _ start: Double, _ end: Double, begins: Bool = false) {
        let steps = max(1, Int(ceil(abs(end - start) / (.pi / 2) - 0.001))), step = (end - start) / Double(steps), k = 4 / 3 * tan(step / 4)
        func at(_ a: Double, _ t: Double) -> CGPoint { CGPoint(x: c.x + rx * (cos(a) - t * sin(a)), y: c.y + ry * (sin(a) + t * cos(a))) }
        if begins { move(at(start, 0)) } else { line(at(start, 0)) }
        for i in 0..<steps {
            let a = start + step * Double(i), b = a + step
            let p1 = m(at(a, k)), p2 = m(at(b, -k)), p3 = m(at(b, 0))
            path.cubicTo(p1.x, p1.y, p2.x, p2.y, p3.x, p3.y)
        }
    }
    func rounded(_ r: CGRect, _ radius: Double) {
        let q = min(radius, min(r.width, r.height) / 2)
        arc(CGPoint(x: r.minX + q, y: r.minY + q), q, q, .pi, .pi * 1.5, begins: true)
        arc(CGPoint(x: r.maxX - q, y: r.minY + q), q, q, .pi * 1.5, .pi * 2)
        arc(CGPoint(x: r.maxX - q, y: r.maxY - q), q, q, 0, .pi / 2)
        arc(CGPoint(x: r.minX + q, y: r.maxY - q), q, q, .pi / 2, .pi)
        close()
    }
}

extension Paint.Ink {
    func color(_ k: Double = 1) -> Color { Color(r: red, g: green, b: blue, a: alpha * k) }
}

/// Draws strokes, texts and shapes as the Mac's EditImageCanvasRenderer does. The canvas holds nothing but the drawings:
/// the eraser takes away strokes, never the picture.
enum PaintRenderer {
    /// `m` takes the original picture's pixels to the canvas's.
    static func draw(_ paint: Paint, in canvas: Canvas, _ m: Matrix, picture: PhotoPicture, skipping: Int? = nil) {
        for stroke in paint.strokes { draw(stroke, in: canvas, m, picture: picture) }
        for entity in paint.entities where entity.id != skipping { draw(entity, in: canvas, m) }
    }

    static func style(_ width: Double) -> Canvas.StrokeStyle { .init(width: width, cap: .round, join: .round, miter: 10, dashes: [], phase: 0) }

    // MARK: Strokes

    static func draw(_ s: Paint.Stroke, in canvas: Canvas, _ m: Matrix, picture: PhotoPicture) {
        guard !s.points.isEmpty || s.fills else { return }
        let width = s.width * m.scale
        let all = PathBuilder()
        all.rect(0, 0, Double(canvas.width), Double(canvas.height))
        let path = s.fills ? all : smooth(s.points, m)
        func run(_ color: Color, _ w: Double = 0) {
            if s.fills { canvas.fillPath(path, false, color) } else { canvas.strokePath(path, color, style(w == 0 ? width : w), .identity) }
        }
        switch s.tool {
        case .pen: run(s.ink.color())
        case .marker: run(s.ink.color(0.7))
        case .arrow:
            guard !s.fills else { run(s.ink.color()); return }
            guard let head = Paint.arrowHead(s.points, width: s.width, unit: s.unit), let tip = s.points.last else { return }
            let from = m(head[0]), to = m(head[1]), point = m(tip)
            path.moveTo(from.x, from.y)
            path.lineTo(point.x, point.y)
            path.lineTo(to.x, to.y)
            run(s.ink.color())
        case .neon:
            // The glow: ever wider, ever fainter strokes of the colour under a thin white core.
            if s.fills { run(s.ink.color()); return }
            let glow = max(width, s.unit * m.scale * 0.016)
            for i in stride(from: 8, through: 1, by: -1) { run(s.ink.color(0.11), width + glow * 2 * Double(i) / 8) }
            run(s.ink.color())
            run(Paint.Ink(0xFFFFFF).color(), max(1, width * 0.55))
        case .eraser:
            canvas.setBlend(.clear)
            run(Color(r: 0, g: 0, b: 0, a: 1))
            canvas.setBlend(.over)
        case .blur:
            guard let blurred = picture.blurred else { return }
            let place = Matrix(Double(picture.width) / Double(blurred.width), 0, 0, Double(picture.height) / Double(blurred.height), 0, 0).then(m)
            if s.fills { canvas.drawBitmap(blurred, place, alpha: 1, smooth: true); return }
            canvas.pushStrokeClip(path, style(width), .identity)
            canvas.drawBitmap(blurred, place, alpha: 1, smooth: true)
            canvas.popClip()
        }
    }

    /// Curves through the middles of the points; one point is a dot.
    static func smooth(_ points: [CGPoint], _ m: Matrix) -> PathBuilder {
        let out = Outline(m)
        guard let first = points.first, let last = points.last else { return out.path }
        out.move(first)
        if points.count > 2 {
            for (a, b) in zip(points.dropFirst(), points.dropFirst(2)) { out.quad(a, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)) }
        }
        out.line(last)
        return out.path
    }

    // MARK: Texts and shapes

    static func draw(_ e: Paint.Entity, in canvas: Canvas, _ m: Matrix) {
        switch e.content {
        case let .text(text): PaintText(text, ink: e.ink, unit: e.unit).draw(in: canvas, e.transform.matrix.then(m))
        case let .line(line):
            let width = e.lineWidth, out = Outline(m), control = control(line)
            out.move(line.start)
            out.quad(control, line.end)
            let length = max(max(10, e.unit * 0.02), width * 3)
            func head(_ tip: CGPoint, from: CGPoint) {
                let angle = atan2(tip.y - from.y, tip.x - from.x)
                out.move(CGPoint(x: tip.x - cos(angle + 0.45) * length, y: tip.y - sin(angle + 0.45) * length))
                out.line(tip)
                out.line(CGPoint(x: tip.x - cos(angle - 0.45) * length, y: tip.y - sin(angle - 0.45) * length))
            }
            if line.kind != .line { head(line.end, from: control) }
            if line.kind == .twoSidedArrow { head(line.start, from: control) }
            canvas.strokePath(out.path, e.ink.color(), style(width * m.scale), .identity)
        case let .shape(shape):
            let own = e.transform.matrix.then(m), out = Outline(own)
            let r = CGRect(x: -shape.size.width / 2, y: -shape.size.height / 2, width: shape.size.width, height: shape.size.height)
            switch shape.kind {
            case .rectangle: out.rounded(r, 0.5)
            case .ellipse:
                out.arc(.zero, r.width / 2, r.height / 2, 0, .pi * 2, begins: true)
                out.close()
            case .star: star(out, r)
            case .bubble: bubble(out, r, shape.tail)
            case .arrow: break
            }
            if shape.filled { canvas.fillPath(out.path, false, e.ink.color()) } else {
                var style = style(e.lineWidth * own.scale)
                if shape.kind == .rectangle || shape.kind == .star { style.join = .miter }
                canvas.strokePath(out.path, e.ink.color(), style, .identity)
            }
        }
    }

    static func control(_ l: Paint.Entity.Line) -> CGPoint { CGPoint(x: 2 * l.mid.x - (l.start.x + l.end.x) / 2, y: 2 * l.mid.y - (l.start.y + l.end.y) / 2) }

    private static func star(_ out: Outline, _ r: CGRect) {
        let c = CGPoint(x: r.midX, y: r.midY + r.height * 0.05), radius = r.width / 2
        for i in 0..<10 {
            let a = -Double.pi / 2 + Double(i) * .pi / 5, d = i % 2 == 0 ? radius : r.width / 4.4
            let p = CGPoint(x: c.x + cos(a) * d, y: c.y + sin(a) * d)
            if i == 0 { out.move(p) } else { out.line(p) }
        }
        out.close()
    }

    /// A rounded box whose lower edge runs out to the tail's tip.
    private static func bubble(_ out: Outline, _ r: CGRect, _ tail: CGPoint) {
        let q = min(r.width, r.height) / 5
        let tip = CGPoint(x: r.minX + tail.x * r.width, y: r.maxY + max(1, tail.y)), half = min(max(r.width * 0.05, tail.y / 4), r.width / 8)
        let foot = min(max(tip.x, r.minX + q + half), r.maxX - q - half)
        out.arc(CGPoint(x: r.minX + q, y: r.minY + q), q, q, .pi, .pi * 1.5, begins: true)
        out.arc(CGPoint(x: r.maxX - q, y: r.minY + q), q, q, .pi * 1.5, .pi * 2)
        out.arc(CGPoint(x: r.maxX - q, y: r.maxY - q), q, q, 0, .pi / 2)
        out.line(CGPoint(x: foot + half, y: r.maxY))
        out.quad(CGPoint(x: foot + (tip.x - foot) * 0.2, y: r.maxY + (tip.y - r.maxY) * 0.3), tip)
        out.quad(CGPoint(x: foot - half * 0.4 + (tip.x - foot) * 0.1, y: r.maxY + (tip.y - r.maxY) * 0.3), CGPoint(x: foot - half, y: r.maxY))
        out.arc(CGPoint(x: r.minX + q, y: r.maxY - q), q, q, .pi / 2, .pi)
        out.close()
    }

    /// The box an entity fills in its own space.
    static func box(_ e: Paint.Entity) -> CGRect {
        switch e.content {
        case let .text(text): return PaintText(text, ink: e.ink, unit: e.unit).box
        case let .shape(shape): return CGRect(x: -shape.size.width / 2, y: -shape.size.height / 2, width: shape.size.width, height: shape.size.height)
        case let .line(line):
            let xs = [line.start.x, line.mid.x, line.end.x], ys = [line.start.y, line.mid.y, line.end.y]
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
    }

    /// Whether a place of the picture is on the entity, `slack` pixels around it included.
    static func hit(_ e: Paint.Entity, _ p: CGPoint, slack: Double) -> Bool {
        if case let .line(line) = e.content {
            let c = control(line), reach = e.lineWidth / 2 + slack
            return (0...40).contains { i in
                let t = Double(i) / 40, u = 1 - t
                let q = CGPoint(x: u * u * line.start.x + 2 * u * t * c.x + t * t * line.end.x, y: u * u * line.start.y + 2 * u * t * c.y + t * t * line.end.y)
                return hypot(q.x - p.x, q.y - p.y) <= reach + 1
            }
        }
        let own = e.transform.matrix.inverse(p), grow = slack / max(0.001, e.scale)
        return box(e).insetBy(dx: -grow, dy: -grow).contains(own)
    }
}

/// A text laid out for the canvas, its middle at 0 (EditImageCanvasTextLayout).
struct PaintText {
    struct Row { var start: Int; var length: Int; var width: Double; var line: TextLine? }
    /// The Mac's eight fonts by their closest kin on Linux; one that is not installed falls back to the interface's.
    static let fonts: [(title: String, families: [String], weight: Int32, italic: Bool)] = [
        ("Sans", [], 600, false),
        ("Sans Italic", [], 600, true),
        ("Serif", ["Noto Serif", "DejaVu Serif", "Liberation Serif", "Tinos", "serif"], 700, false),
        ("Serif Italic", ["Noto Serif", "DejaVu Serif", "Liberation Serif", "Tinos", "serif"], 700, true),
        ("Mono", ["JetBrains Mono", "Noto Sans Mono", "DejaVu Sans Mono", "Liberation Mono", "monospace"], 700, false),
    ]
    static let family = LoomShapedFont.systemFont(ofSize: 14).familyName

    let text: Paint.Entity.Text, ink: Paint.Ink
    let size: Double, height: Double, ascent: Double, pad: Double
    private(set) var rows: [Row] = []
    let box: CGRect

    init(_ text: Paint.Entity.Text, ink: Paint.Ink, unit: Double) {
        self.text = text
        self.ink = ink
        size = Paint.fontSize(text.size, unit: unit)
        pad = floor(size * 0.24)
        let font = Self.fonts[min(max(0, text.font), Self.fonts.count - 1)]
        let family = font.families.first(where: FontSystem.hasFamily) ?? Self.family
        let units = Array(text.string.utf16), limit = Float(unit * 0.9)
        let layout = try? FontSystem.createTextLayout(text.string.isEmpty ? " " : text.string)
        try? layout?.addSpan(0, Int32(max(1, units.count)), family, Float(size), font.weight, font.italic, 0, 0, 0)
        var ascent = size * 0.95, descent = size * 0.25, at = 0
        while let layout {
            let stop = units[at...].firstIndex(of: 10) ?? units.count
            var length = stop - at
            if length > 0, let fit = try? Int(layout.suggestLineBreak(Int32(at), limit)), fit > 0 { length = min(length, fit) }
            let line = length > 0 ? (try? layout.createLine(Int32(at), Int32(length))) ?? nil : nil
            if let line { ascent = Double(line.ascent); descent = Double(line.descent) }
            rows.append(Row(start: at, length: length, width: Double(line?.width ?? 0), line: line))
            at += length
            if at < units.count, units[at] == 10 { at += 1 } else if at >= units.count { break }
        }
        self.ascent = ascent
        height = ceil((ascent + descent) * 1.06)
        let width = max(rows.map(\.width).max() ?? 0, size * 0.6) + pad * 2
        box = CGRect(x: -width / 2, y: -height * Double(max(1, rows.count)) / 2, width: width, height: height * Double(max(1, rows.count)))
    }

    private func left(_ row: Row) -> Double {
        switch text.align {
        case .left: return box.minX + pad
        case .center: return -row.width / 2
        case .right: return box.maxX - pad - row.width
        }
    }

    /// The caret before UTF-16 unit `at`.
    func caret(_ at: Int) -> CGRect {
        let index = rows.lastIndex { $0.start <= at } ?? 0
        guard rows.indices.contains(index) else { return box }
        let row = rows[index], font = Self.fonts[min(max(0, text.font), Self.fonts.count - 1)]
        let head = String(decoding: Array(text.string.utf16)[row.start..<min(row.start + row.length, max(row.start, at))], as: UTF16.self)
        var x = 0.0
        if !head.isEmpty, let layout = try? FontSystem.createTextLayout(head) {
            try? layout.addSpan(0, layout.length, font.families.first(where: FontSystem.hasFamily) ?? Self.family, Float(size), font.weight, font.italic, 0, 0, 0)
            x = Double((try? layout.createLine(0, layout.length))??.width ?? 0)
        }
        return CGRect(x: left(row) + x - size * 0.02, y: box.minY + height * Double(index), width: max(1, size * 0.05), height: height)
    }

    func draw(in canvas: Canvas, _ m: Matrix) {
        guard !text.string.isEmpty else { return }
        let light = ink.lightness
        let back: Paint.Ink?, front: Paint.Ink
        switch text.style {
        case .regular: (back, front) = (nil, ink)
        case .filled: (back, front) = (ink, light > 0.99 ? Paint.Ink(0) : Paint.Ink(0xFFFFFF))
        case .semi: (back, front) = (light > 0.7 ? Paint.Ink(0, alpha: 0.75) : Paint.Ink(0xFFFFFF, alpha: 0.75), ink)
        }
        if let back {
            var bands: [(CGFloat, CGFloat, Int)] = []
            for (i, row) in rows.enumerated() where row.width > 0 { bands.append((left(row) - pad, left(row) + row.width + pad, i)) }
            // Edges closer than a corner's size line up, as the Mac joins its rows.
            let near = height * 0.5
            for _ in 0..<bands.count { for i in bands.indices.dropFirst() where bands[i].2 == bands[i - 1].2 + 1 {
                if abs(bands[i].0 - bands[i - 1].0) < near { let v = min(bands[i].0, bands[i - 1].0); bands[i].0 = v; bands[i - 1].0 = v }
                if abs(bands[i].1 - bands[i - 1].1) < near { let v = max(bands[i].1, bands[i - 1].1); bands[i].1 = v; bands[i - 1].1 = v }
            } }
            canvas.pushOpacity(back.alpha)
            var solid = back
            solid.alpha = 1
            for (n, band) in bands.enumerated() {
                let out = Outline(m), y = box.minY + height * Double(band.2)
                // Each row reaches into the next so the corners between them are covered where the edges meet.
                let below = n + 1 < bands.count && bands[n + 1].2 == band.2 + 1
                out.rounded(CGRect(x: band.0, y: y, width: band.1 - band.0, height: height), height * 0.2)
                canvas.fillPath(out.path, false, solid.color())
                if below {
                    let next = bands[n + 1], l = max(band.0, next.0), r = min(band.1, next.1), join = Outline(m)
                    if r > l {
                        join.move(CGPoint(x: l, y: y + height * 0.75)); join.line(CGPoint(x: r, y: y + height * 0.75))
                        join.line(CGPoint(x: r, y: y + height * 1.25)); join.line(CGPoint(x: l, y: y + height * 1.25)); join.close()
                        canvas.fillPath(join.path, false, solid.color())
                    }
                }
            }
            canvas.popOpacity()
        } else {
            canvas.setShadow(0, size * 0.04 * m.scale, size * 0.09 * m.scale, Color(r: 0, g: 0, b: 0, a: 0.4))
        }
        for (i, row) in rows.enumerated() {
            guard let line = row.line, let runs = try? line.runs() else { continue }
            let place = Matrix(1, 0, 0, 1, left(row), box.minY + height * Double(i) + (height - (ascent + Double(line.descent))) / 2 + ascent).then(m)
            for run in 0..<runs.count / 5 { canvas.drawRun(line, run, place, front.color()) }
        }
        canvas.setShadow(0, 0, 0, nil)
    }
}
