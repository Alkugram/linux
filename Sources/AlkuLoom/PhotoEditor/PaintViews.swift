import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore

/// A native view that draws itself with a LoomLinux canvas, in points, into its layer.
class DrawnView: LoomPlatformView {
    let scale: CGFloat
    private let sheet = LoomCALayer()
    private var pending = false

    init(scale: CGFloat) {
        self.scale = max(1, scale)
        super.init(frame: .zero)
        layer?.addSublayer(sheet)
    }
    required init?(coder: NSCoder) { nil }

    /// The size of the drawing in points; the layer covers the view.
    func draw(_ canvas: Canvas, _ m: Matrix) {}

    override func setFrameSize(_ newSize: CGSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { redraw() }
    }

    /// Draws once before the next frame, however many changes ask for it.
    func redraw() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            self?.drawNow()
            LoomTransaction.flush()
        }
    }

    func drawNow() {
        pending = false
        let size = bounds.size
        guard size.width >= 1, size.height >= 1, let canvas = Canvas(width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded())) else { return }
        draw(canvas, Matrix(Double(scale), 0, 0, Double(scale), 0, 0))
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        sheet.frame = CGRect(origin: .zero, size: size)
        sheet.contents = LoomCGImage.bgra(canvas.pixels(), width: canvas.width, height: canvas.height)
        LoomCATransaction.commit()
    }

    func point(_ event: LoomInputEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
    override func mouseDownCanMoveWindow(at point: CGPoint) -> Bool { false }
}

extension Canvas {
    func fill(_ r: CGRect, _ m: Matrix, radius: Double = 0, _ color: Color) { fillPath(Self.box(r, m, radius: radius), false, color) }
    fileprivate static func box(_ r: CGRect, _ m: Matrix, radius: Double = 0) -> PathBuilder {
        let path = PathBuilder(), a = m(r.origin), w = Double(r.width) * m.a, h = Double(r.height) * m.d, q = min(radius * m.a, w / 2, h / 2), k = q * 0.5523
        guard q > 0 else { path.rect(a.x, a.y, w, h); return path }
        path.moveTo(a.x + q, a.y)
        path.lineTo(a.x + w - q, a.y); path.cubicTo(a.x + w - q + k, a.y, a.x + w, a.y + q - k, a.x + w, a.y + q)
        path.lineTo(a.x + w, a.y + h - q); path.cubicTo(a.x + w, a.y + h - q + k, a.x + w - q + k, a.y + h, a.x + w - q, a.y + h)
        path.lineTo(a.x + q, a.y + h); path.cubicTo(a.x + q - k, a.y + h, a.x, a.y + h - q + k, a.x, a.y + h - q)
        path.lineTo(a.x, a.y + q); path.cubicTo(a.x, a.y + q - k, a.x + q - k, a.y, a.x + q, a.y)
        path.close()
        return path
    }
    func ring(_ r: CGRect, _ m: Matrix, _ width: Double, _ color: Color, radius: Double? = nil) {
        strokePath(Self.box(r, m, radius: radius ?? Double(r.width) / 2), color, .init(width: width * m.a, cap: .butt, join: .round, miter: 10, dashes: [], phase: 0), .identity)
    }
    fileprivate func text(_ string: String, size: Double, weight: Int32 = 400, _ color: Color, _ m: Matrix, at place: (Double) -> CGPoint) {
        guard let layout = try? FontSystem.createTextLayout(string), (try? layout.addSpan(0, layout.length, PaintText.family, Float(size), weight, false, 0, 0, 0)) != nil,
              let line = (try? layout.createLine(0, layout.length)) ?? nil, let runs = try? line.runs() else { return }
        let p = place(Double(line.width))
        for run in 0..<runs.count / 5 { drawRun(line, run, Matrix(1, 0, 0, 1, p.x, p.y).then(m), color) }
    }
}
private let white = Color(r: 1, g: 1, b: 1, a: 1)
private func black(_ a: Double) -> Color { Color(r: 0, g: 0, b: 0, a: a) }

// MARK: - The canvas

/// The picture with its drawings: draws with the chosen tool, picks, moves, turns and sizes texts and shapes, zooms with the
/// wheel (EditImageCanvasArea).
final class PaintAreaView: DrawnView {
    private unowned let session: PaintSession
    private let photo = LoomCALayer(), clip = LoomCALayer()
    private(set) var zoom = 1.0
    private var pan = CGPoint.zero
    private var active: Paint.Stroke?
    /// The strokes already drawn, so a stroke under way costs no more than itself.
    private var cache: (strokes: [Paint.Stroke], place: Matrix, sheet: Bitmap)?
    private var holding: DispatchWorkItem?
    private var guides = (x: false, y: false, angle: Double?.none)

    private enum Grip: Equatable { case turn, size(Int, Int), tail, start, mid, end }
    private enum Drag { case none, stroke, move(Paint.Entity, chosen: Bool), grip(Grip, Paint.Entity) }
    private var drag = Drag.none
    private var from = CGPoint.zero, moved = false

    init(_ session: PaintSession) {
        self.session = session
        super.init(scale: session.scale)
        clip.masksToBounds = true
        layer?.insertSublayer(clip, at: 0)
        clip.addSublayer(photo)
        var bare = session.edit
        bare.paint = Paint()
        if let shown = bare.render(session.picture) { photo.contents = LoomCGImage.bgra(shown.pixels, width: shown.width, height: shown.height) }
    }
    required init?(coder: NSCoder) { nil }

    // MARK: Places

    /// Points of the view for a pixel of what is seen.
    var viewScale: Double {
        let fit = min(bounds.width / max(1, session.seen.width), bounds.height / max(1, session.seen.height))
        return max(0.0001, Double(fit)) * zoom
    }
    private var frameOfPicture: CGRect {
        let w = Double(session.seen.width) * viewScale, h = Double(session.seen.height) * viewScale
        return CGRect(x: (bounds.width - w) / 2 + pan.x, y: (bounds.height - h) / 2 + pan.y, width: w, height: h)
    }
    /// From the picture's pixels to the view.
    private var toView: Matrix { let f = frameOfPicture; return session.place.then(Matrix(viewScale, 0, 0, viewScale, f.minX, f.minY)) }
    /// The middle of what shows, in the pixels of what is seen.
    var visibleMiddle: CGPoint {
        guard bounds.width > 1 else { return CGPoint(x: session.seen.width / 2, y: session.seen.height / 2) }
        let f = frameOfPicture
        return CGPoint(x: (bounds.midX - f.minX) / viewScale, y: (bounds.midY - f.minY) / viewScale)
    }

    private func setZoom(_ next: Double, at p: CGPoint) {
        let next = min(3, max(1, next)), k = next / zoom
        let f = frameOfPicture
        zoom = next
        // The place under the pointer stays there.
        pan.x += (p.x - f.midX) * (1 - k)
        pan.y += (p.y - f.midY) * (1 - k)
        keepPan()
        session.publish()
    }
    private func keepPan() {
        let w = Double(session.seen.width) * viewScale, h = Double(session.seen.height) * viewScale
        let mx = max(0, (w - bounds.width) / 2), my = max(0, (h - bounds.height) / 2)
        pan = CGPoint(x: min(mx, max(-mx, pan.x)), y: min(my, max(-my, pan.y)))
    }
    func zoomOut() { zoom = 1; pan = .zero; session.publish() }

    // MARK: Drawing

    override func drawNow() {
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        clip.frame = bounds
        photo.frame = frameOfPicture
        LoomCATransaction.commit()
        super.drawNow()
    }

    override func draw(_ canvas: Canvas, _ m: Matrix) {
        let place = toView.then(m), strokes = session.paint.strokes
        if cache == nil || cache!.place != place || cache!.strokes != strokes || cache!.sheet.width != canvas.width || cache!.sheet.height != canvas.height {
            if let sheet = Canvas(width: canvas.width, height: canvas.height) {
                for stroke in strokes { PaintRenderer.draw(stroke, in: sheet, place, picture: session.picture) }
                cache = (strokes, place, sheet.snapshot())
            }
        }
        if let cache { canvas.paint(cache.sheet, at: 0, 0) }
        if let active { PaintRenderer.draw(active, in: canvas, place, picture: session.picture) }
        for entity in session.paint.entities { PaintRenderer.draw(entity, in: canvas, place) }
        // Nothing shows past the picture's edges.
        let outside = PathBuilder(), f = m(frameOfPicture.intersection(bounds).origin), size = frameOfPicture.intersection(bounds).size
        let W = Double(canvas.width), H = Double(canvas.height), x2 = f.x + size.width * m.a, y2 = f.y + size.height * m.d
        for r in [(0, 0, W, f.y), (0, y2, W, H - y2), (0, f.y, f.x, y2 - f.y), (x2, f.y, W - x2, y2 - f.y)] where r.2 > 0 && r.3 > 0 { outside.rect(r.0, r.1, r.2, r.3) }
        canvas.clearPath(outside)
        drawSelection(canvas, m)
    }

    private func drawSelection(_ canvas: Canvas, _ m: Matrix) {
        let accent = Color(r: 0.243, g: 0.533, b: 0.969, a: 1), f = frameOfPicture
        func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, dashes: [Double] = []) {
            let path = PathBuilder(), p = m(a), q = m(b)
            path.moveTo(p.x, p.y); path.lineTo(q.x, q.y)
            canvas.strokePath(path, color, .init(width: m.a, cap: .butt, join: .miter, miter: 10, dashes: dashes.map { $0 * m.a }, phase: 0), .identity)
        }
        if guides.x { line(CGPoint(x: f.midX, y: f.minY), CGPoint(x: f.midX, y: f.maxY), accent) }
        if guides.y { line(CGPoint(x: f.minX, y: f.midY), CGPoint(x: f.maxX, y: f.midY), accent) }
        guard let entity = session.selectedEntity else { return }
        if let angle = guides.angle {
            let c = toView(entity.center), r = max(bounds.width, bounds.height)
            line(CGPoint(x: c.x - cos(angle) * r, y: c.y - sin(angle) * r), CGPoint(x: c.x + cos(angle) * r, y: c.y + sin(angle) * r), Color(r: 1, g: 1, b: 1, a: 0.8), dashes: [12, 12])
        }
        if case let .text(text) = entity.content {
            let own = entity.transform.matrix.then(toView), box = selectionBox(entity), path = PathBuilder()
            let corners = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)].map { m(own($0)) }
            // Rounded corners, 12 points.
            for i in 0..<4 {
                let p = corners[i], a = corners[(i + 3) % 4], b = corners[(i + 1) % 4]
                func toward(_ q: CGPoint) -> CGPoint { let d = max(1, hypot(q.x - p.x, q.y - p.y)), r = min(12 * m.a, d / 2); return CGPoint(x: p.x + (q.x - p.x) / d * r, y: p.y + (q.y - p.y) / d * r) }
                let s = toward(a), e = toward(b)
                if i == 0 { path.moveTo(s.x, s.y) } else { path.lineTo(s.x, s.y) }
                path.quadTo(p.x, p.y, e.x, e.y)
            }
            path.close()
            canvas.strokePath(path, Color(r: 1, g: 1, b: 1, a: 0.75), .init(width: 2 * m.a, cap: .butt, join: .round, miter: 10, dashes: [8 * m.a, 8 * m.a], phase: 0), .identity)
            if session.editing == entity.id {
                let caret = PaintText(text, ink: entity.ink, unit: entity.unit).caret(session.caret), bar = PathBuilder()
                for (i, p) in [CGPoint(x: caret.minX, y: caret.minY), CGPoint(x: caret.maxX, y: caret.minY), CGPoint(x: caret.maxX, y: caret.maxY), CGPoint(x: caret.minX, y: caret.maxY)].enumerated() {
                    let q = m(own(p))
                    if i == 0 { bar.moveTo(q.x, q.y) } else { bar.lineTo(q.x, q.y) }
                }
                bar.close()
                canvas.fillPath(bar, false, accent)
            }
        }
        guard session.editing == nil else { return }
        for (grip, p) in grips(entity) {
            let green = grip == .tail || grip == .mid
            canvas.fill(CGRect(x: p.x - 5.5, y: p.y - 5.5, width: 11, height: 11), m, radius: 5.5, green ? Color(r: 0.204, g: 0.78, b: 0.349, a: 1) : accent)
            canvas.ring(CGRect(x: p.x - 5.5, y: p.y - 5.5, width: 11, height: 11), m, 1.5, white)
        }
    }

    // MARK: Handles

    private func selectionBox(_ e: Paint.Entity) -> CGRect {
        let inset = 15 / max(0.001, viewScale * e.scale)
        return PaintRenderer.box(e).insetBy(dx: -inset, dy: -inset)
    }

    private func grips(_ e: Paint.Entity) -> [(Grip, CGPoint)] {
        let view = toView
        switch e.content {
        case let .line(line): return [(.start, view(line.start)), (.end, view(line.end)), (.mid, view(line.mid))]
        case .text:
            let own = e.transform.matrix.then(view), box = selectionBox(e)
            return [(.turn, own(CGPoint(x: box.minX, y: box.midY))), (.turn, own(CGPoint(x: box.maxX, y: box.midY)))]
        case let .shape(shape):
            let own = e.transform.matrix.then(view)
            var out: [(Grip, CGPoint)] = []
            for y in -1...1 { for x in -1...1 where x != 0 || y != 0 { out.append((.size(x, y), own(CGPoint(x: CGFloat(x) * shape.size.width / 2, y: CGFloat(y) * shape.size.height / 2)))) } }
            if shape.kind == .bubble { out.append((.tail, own(CGPoint(x: (shape.tail.x - 0.5) * shape.size.width, y: shape.size.height / 2 + shape.tail.y)))) }
            return out
        }
    }

    // MARK: Pointer

    override var acceptsFirstResponder: Bool { true }
    func takeKeys() { window?.makeFirstResponder(self) }

    private func entity(at p: CGPoint) -> Paint.Entity? {
        let place = toView.inverse(p), slack = 8 / viewScale
        return session.paint.entities.last { PaintRenderer.hit($0, place, slack: slack) }
    }

    override func mouseDown(with event: LoomInputEvent) {
        takeKeys()
        let p = point(event)
        from = p
        moved = false
        drag = .none
        if let editing = session.editing {
            if entity(at: p)?.id == editing { return }
            session.finishText(commit: true)
        }
        if let chosen = session.selectedEntity, let grip = grips(chosen).reversed().first(where: { hypot($0.1.x - p.x, $0.1.y - p.y) <= 12 })?.0 {
            drag = .grip(grip, chosen)
            return
        }
        if let hit = entity(at: p) {
            if event.clickCount == 2, hit.text != nil { session.startText(hit.id); return }
            drag = .move(hit, chosen: session.selected == hit.id)
            session.select(hit.id)
            return
        }
        if session.selected != nil { session.select(nil); return }
        guard frameOfPicture.contains(p) else { return }
        let tool = session.tool, state = session.tools[tool]!
        // Zoomed in, a stroke is as wide on screen as before.
        active = Paint.Stroke(tool: tool, points: [toView.inverse(p)], width: Paint.width(tool, state.size, unit: session.unit) / zoom, ink: state.ink, unit: session.unit)
        drag = .stroke
        let hold = DispatchWorkItem { [weak self] in self?.fill() }
        holding = hold
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: hold)
        redraw()
    }

    /// Held still: the tool covers everything.
    private func fill() {
        guard case .stroke = drag, var stroke = active, !moved else { return }
        stroke.fills = true
        active = nil
        drag = .none
        session.add(stroke)
        LoomTransaction.flush()
    }

    override func mouseDragged(with event: LoomInputEvent) {
        let p = point(event)
        if !moved {
            guard hypot(p.x - from.x, p.y - from.y) > 2 else { return }
            moved = true
            holding?.cancel()
            switch drag {
            case .move, .grip: session.keep()
            default: break
            }
        }
        let back = toView.inverse, a = back(from), b = back(p)
        switch drag {
        case .none: break
        case .stroke:
            let last = active?.points.last.map { toView($0) } ?? p
            guard hypot(p.x - last.x, p.y - last.y) >= (active?.tool == .marker || active?.tool == .neon ? 3 : 2) else { return }
            active?.points.append(b)
            redraw()
        case let .move(old, _):
            var next = old
            next.move(b.x - a.x, b.y - a.y)
            guides = (false, false, nil)
            if case .line = old.content {} else {
                // The middle of the picture holds a thing brought near it.
                var c = session.place(next.center)
                let near = Double(session.seen.width) * 0.02, x = Double(session.seen.width) / 2, y = Double(session.seen.height) / 2
                if abs(c.x - x) < near { c.x = x; guides.x = true }
                if abs(c.y - y) < near { c.y = y; guides.y = true }
                next.center = session.place.inverse(c)
            }
            session.edit(old.id, undoable: false) { $0 = next }
        case let .grip(grip, old): session.edit(old.id, undoable: false) { $0 = self.pulled(old, grip, a, b, p) }
        }
    }

    private func pulled(_ old: Paint.Entity, _ grip: Grip, _ a: CGPoint, _ b: CGPoint, _ p: CGPoint) -> Paint.Entity {
        var next = old
        let dx = b.x - a.x, dy = b.y - a.y
        switch grip {
        case .turn:
            let u = CGPoint(x: a.x - old.center.x, y: a.y - old.center.y), v = CGPoint(x: b.x - old.center.x, y: b.y - old.center.y)
            next.scale = max(0.05, old.scale * hypot(v.x, v.y) / max(1, hypot(u.x, u.y)))
            var angle = old.rotation + atan2(v.y, v.x) - atan2(u.y, u.x)
            let step = Double.pi / 4, snapped = (angle / step).rounded() * step
            guides.angle = nil
            if abs(angle - snapped) < 0.06 {
                angle = snapped
                var held = next
                held.rotation = angle
                let m = held.transform.matrix.then(toView)
                guides.angle = atan2(m.b, m.a)
            }
            next.rotation = angle
        case let .size(sx, sy):
            guard case var .shape(shape) = old.content else { return old }
            // In the thing's own space, where its edges run along the axes.
            let m = old.transform.matrix.inverse, d = CGPoint(x: m.a * dx + m.c * dy, y: m.b * dx + m.d * dy), least = Double(min(session.seen.width, session.seen.height)) * 0.05
            var w = sx == 0 ? shape.size.width : max(least, shape.size.width + CGFloat(sx) * d.x), h = sy == 0 ? shape.size.height : max(least, shape.size.height + CGFloat(sy) * d.y)
            if shape.kind == .star { let side = sy == 0 ? w : sx == 0 ? h : max(w, h); w = side; h = side }
            // The other side stays where it is.
            next.center = old.transform.matrix(CGPoint(x: CGFloat(sx) * (w - shape.size.width) / 2, y: CGFloat(sy) * (h - shape.size.height) / 2))
            shape.size = CGSize(width: w, height: h)
            shape.tail.y = min(shape.tail.y, h)
            next.content = .shape(shape)
        case .tail:
            guard case var .shape(shape) = old.content else { return old }
            let q = old.transform.matrix.inverse(b)
            shape.tail = CGPoint(x: min(1, max(0, q.x / max(1, shape.size.width) + 0.5)), y: min(shape.size.height, max(0, q.y - shape.size.height / 2)))
            next.content = .shape(shape)
        case .start, .mid, .end:
            guard case var .line(line) = old.content else { return old }
            // The bend keeps its place between the ends.
            let bend = CGPoint(x: line.mid.x - (line.start.x + line.end.x) / 2, y: line.mid.y - (line.start.y + line.end.y) / 2)
            if grip == .start { line.start.x += dx; line.start.y += dy }
            if grip == .end { line.end.x += dx; line.end.y += dy }
            if grip == .mid { line.mid.x += dx; line.mid.y += dy } else { line.mid = CGPoint(x: (line.start.x + line.end.x) / 2 + bend.x, y: (line.start.y + line.end.y) / 2 + bend.y) }
            next.content = .line(line)
        }
        return next
    }

    override func mouseUp(with event: LoomInputEvent) {
        holding?.cancel()
        holding = nil
        let drag = drag, moved = moved
        self.drag = .none
        guides = (false, false, nil)
        switch drag {
        case .stroke:
            if let stroke = active { active = nil; session.add(stroke) }
        case let .move(entity, chosen):
            if !moved, chosen, event.clickCount < 2 { session.showMenu(entity.id) }
        default: break
        }
        redraw()
    }

    override func rightMouseDown(with event: LoomInputEvent) {
        guard session.editing == nil, let hit = entity(at: point(event)) else { return }
        session.showMenu(hit.id)
    }

    override func scrollWheel(with event: LoomInputEvent) {
        let k = event.hasPreciseScrollingDeltas ? 1.0 : 30.0
        if event.modifierFlags.isDisjoint(with: [.control, .command]), zoom > 1, event.hasPreciseScrollingDeltas {
            pan.x += event.scrollingDeltaX * k
            pan.y += event.scrollingDeltaY * k
            keepPan()
            redraw()
        } else {
            setZoom(zoom * exp(event.scrollingDeltaY * k / 200), at: point(event))
        }
    }

    override func keyDown(with event: LoomInputEvent) {
        if session.textKey(event) { return }
        super.keyDown(with: event)
    }
}

// MARK: - The size slider

/// The wedge at the left (EditImageCanvasSizeSlider): thick at the top, a round knob on it.
final class PaintSizeSlider: DrawnView, LoomNativeControl {
    private var value = 0.5
    private var held = false
    private let changed: (Value) -> Void
    var view: LoomPlatformView { self }

    init(scale: CGFloat, changed: @escaping (Value) -> Void) {
        self.changed = changed
        super.init(scale: scale)
    }
    required init?(coder: NSCoder) { nil }

    func update(_ element: Element, theme: LoomTheme, animated: Bool) {
        guard !held, let next = Double(element.style.image.dropFirst("canvas:sizeSlider:".count)), next != value else { return }
        value = next
        redraw()
    }

    override func draw(_ canvas: Canvas, _ m: Matrix) {
        let w = Double(bounds.width), top = 12.0, bottom = Double(bounds.height) - 12, path = PathBuilder()
        for (i, p) in [(w / 2 - 9, top), (w / 2 + 9, top), (w / 2 + 2, bottom), (w / 2 - 2, bottom)].enumerated() {
            let q = m(CGPoint(x: p.0, y: p.1))
            if i == 0 { path.moveTo(q.x, q.y) } else { path.lineTo(q.x, q.y) }
        }
        path.close()
        canvas.fillPath(path, false, Color(r: 1, g: 1, b: 1, a: 0.35))
        let y = top + (1 - value) * (bottom - top)
        canvas.setShadow(0, m.a, 4 * m.a, black(0.3))
        canvas.fill(CGRect(x: w / 2 - 12, y: y - 12, width: 24, height: 24), m, radius: 12, white)
        canvas.setShadow(0, 0, 0, nil)
    }

    private func take(_ event: LoomInputEvent, final: Bool) {
        value = min(1, max(0, 1 - (Double(point(event).y) - 12) / max(1, Double(bounds.height) - 24)))
        report(final: final)
    }
    private func report(final: Bool) {
        redraw()
        changed(.record(["value": .num(value), "final": .bool(final), "preview": final ? .null : .num(value)]))
    }
    override func mouseDown(with event: LoomInputEvent) { held = true; take(event, final: false) }
    override func mouseDragged(with event: LoomInputEvent) { take(event, final: false) }
    override func mouseUp(with event: LoomInputEvent) { take(event, final: true); held = false }
    override func scrollWheel(with event: LoomInputEvent) {
        value = min(1, max(0, value + Double(event.scrollingDeltaY) / (event.hasPreciseScrollingDeltas ? 300 : 30)))
        report(final: true)
    }
}

// MARK: - Any colour

/// "Colors": a grid, a spectrum or red, green and blue; opacity under them (EditImageCanvasColorPickerView).
final class PaintColorPicker: DrawnView {
    static let grid: [UInt32] = [
        0xffffff, 0xebebeb, 0xd6d6d6, 0xc2c2c2, 0xadadad, 0x999999, 0x858585, 0x707070, 0x5c5c5c, 0x474747, 0x333333, 0x000000,
        0x00374a, 0x011d57, 0x11053b, 0x2e063d, 0x3c071b, 0x5c0701, 0x5a1c00, 0x583300, 0x563d00, 0x666100, 0x4f5504, 0x263e0f,
        0x004d65, 0x012f7b, 0x1a0a52, 0x450d59, 0x551029, 0x831100, 0x7b2900, 0x7a4a00, 0x785800, 0x8d8602, 0x6f760a, 0x38571a,
        0x016e8f, 0x0042a9, 0x2c0977, 0x61187c, 0x791a3d, 0xb51a00, 0xad3e00, 0xa96800, 0xa67b01, 0xc4bc00, 0x9ba50e, 0x4e7a27,
        0x008cb4, 0x0056d6, 0x371a94, 0x7a219e, 0x99244f, 0xe22400, 0xda5100, 0xd38301, 0xd19d01, 0xf5ec00, 0xc3d117, 0x669d34,
        0x00a1d8, 0x0061fe, 0x4d22b2, 0x982abc, 0xb92d5d, 0xff4015, 0xff6a00, 0xffab01, 0xfdc700, 0xfefb41, 0xd9ec37, 0x76bb40,
        0x01c7fc, 0x3a87fe, 0x5e30eb, 0xbe38f3, 0xe63b7a, 0xff6250, 0xff8648, 0xfeb43f, 0xfecb3e, 0xfff76b, 0xe4ef65, 0x96d35f,
        0x52d6fc, 0x74a7ff, 0x864ffe, 0xd357fe, 0xee719e, 0xff8c82, 0xffa57d, 0xffc777, 0xffd977, 0xfff994, 0xeaf28f, 0xb1dd8b,
        0x93e3fd, 0xa7c6ff, 0xb18cfe, 0xe292fe, 0xf4a4c0, 0xffb5af, 0xffc5ab, 0xffd9a8, 0xfee4a8, 0xfffbb9, 0xf2f7b7, 0xcde8b5,
        0xcbf0ff, 0xd3e2ff, 0xd9c9fe, 0xefcaff, 0xf9d3e0, 0xffdbd8, 0xffe2d6, 0xffecd4, 0xfff2d5, 0xfefcdd, 0xf7fadb, 0xdfeed4,
    ]
    var onChange: (Paint.Ink) -> Void = { _ in }
    var onClose: () -> Void = {}
    var onSample: () -> Void = {}
    private var ink: Paint.Ink
    private var tab = 0
    private var spot: CGPoint?
    private let strings: Strings
    private var held: Part?
    private enum Part: Equatable { case close, sample, tab(Int), area, red, green, blue, opacity }

    init(ink: Paint.Ink, strings: Strings, scale: CGFloat) {
        self.ink = ink
        self.strings = strings
        super.init(scale: scale)
        layer?.cornerRadius = 16
        layer?.masksToBounds = true
        layer?.backgroundColor = LoomCGColor(red: 0.13, green: 0.13, blue: 0.14, alpha: 1)
    }
    required init?(coder: NSCoder) { nil }

    static func spectrum(_ x: Double, _ y: Double) -> Paint.Ink {
        let s = y < 0.5 ? y * 2 : 1, v = y < 0.5 ? 1 : 1 - (y - 0.5) * 1.8, h = min(0.9999, max(0, x)) * 6, i = floor(h), f = h - i
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        let (r, g, b) = [(v, t, p), (q, v, p), (p, v, t), (p, q, v), (t, p, v), (v, p, q)][Int(i)]
        func part(_ c: Double) -> UInt32 { UInt32((min(1, max(0, c)) * 255).rounded()) }
        return Paint.Ink(part(r) << 16 | part(g) << 8 | part(b))
    }

    private var area: CGRect { CGRect(x: 16, y: 98, width: bounds.width - 32, height: max(60, bounds.height - 98 - 90)) }
    private func slider(_ index: Int) -> CGRect { CGRect(x: 16, y: area.minY + 26 + CGFloat(index) * 66, width: bounds.width - 32, height: 32) }
    private var opacity: CGRect { CGRect(x: 16, y: bounds.height - 48, width: bounds.width - 32, height: 32) }

    override func draw(_ canvas: Canvas, _ m: Matrix) {
        let w = Double(bounds.width), gray = Color(r: 1, g: 1, b: 1, a: 0.5)
        canvas.text(strings("EditImage.CanvasColorPicker.Title", fallback: "Colors"), size: 15, weight: 600, white, m) { CGPoint(x: (w - $0) / 2, y: 31) }
        // Close and the eyedropper.
        canvas.fill(CGRect(x: w - 42, y: 12, width: 28, height: 28), m, radius: 14, Color(r: 1, g: 1, b: 1, a: 0.12))
        for (a, b) in [((-4.5, -4.5), (4.5, 4.5)), ((4.5, -4.5), (-4.5, 4.5))] {
            let path = PathBuilder(), p = m(CGPoint(x: w - 28 + a.0, y: 26 + a.1)), q = m(CGPoint(x: w - 28 + b.0, y: 26 + b.1))
            path.moveTo(p.x, p.y); path.lineTo(q.x, q.y)
            canvas.strokePath(path, white, PaintRenderer.style(2 * m.a), .identity)
        }
        if let icon = PhotoEditorImages.mask("eyedropper") {
            let k = 19 / Double(icon.width) * m.a, at = m(CGPoint(x: 18, y: 16))
            canvas.drawBitmap(icon, Matrix(k, 0, 0, k, at.x, at.y), alpha: 1, smooth: true)
        }
        // The tabs.
        canvas.fill(CGRect(x: 16, y: 52, width: w - 32, height: 32), m, radius: 8, Color(r: 1, g: 1, b: 1, a: 0.1))
        let each = (w - 32) / 3
        canvas.fill(CGRect(x: 18 + each * Double(tab), y: 54, width: each - 4, height: 28), m, radius: 6, Color(r: 1, g: 1, b: 1, a: 0.25))
        for (i, name) in ["Grid", "Spectrum", "Sliders"].enumerated() {
            canvas.text(strings("EditImage.CanvasColorPicker." + name, fallback: name), size: 13, weight: 500, white, m) { CGPoint(x: 16 + each * (Double(i) + 0.5) - $0 / 2, y: 72.5) }
        }
        switch tab {
        case 0:
            canvas.pushClip(Canvas.box(area, m, radius: 10), false)
            let cw = area.width / 12, ch = area.height / 10
            for (i, rgb) in Self.grid.enumerated() { canvas.fill(CGRect(x: area.minX + CGFloat(i % 12) * cw, y: area.minY + CGFloat(i / 12) * ch, width: cw + 0.5, height: ch + 0.5), m, Paint.Ink(rgb).color()) }
            canvas.popClip()
            if let i = Self.grid.firstIndex(of: ink.rgb) {
                canvas.ring(CGRect(x: area.minX + CGFloat(i % 12) * cw + 1.5, y: area.minY + CGFloat(i / 12) * ch + 1.5, width: cw - 3, height: ch - 3), m, 3, ink.lightness > 0.5 ? black(1) : white, radius: 4)
            }
        case 1:
            let cols = 120, rows = 90
            var pixels = [UInt8](repeating: 255, count: cols * rows * 4)
            for y in 0..<rows { for x in 0..<cols {
                let c = Self.spectrum(Double(x) / Double(cols - 1), Double(y) / Double(rows - 1)), at = (y * cols + x) * 4
                pixels[at] = UInt8(c.rgb & 255); pixels[at + 1] = UInt8(c.rgb >> 8 & 255); pixels[at + 2] = UInt8(c.rgb >> 16 & 255)
            } }
            if let picture = Bitmap(bgra: pixels, width: cols, height: rows, stride: cols * 4) {
                canvas.pushClip(Canvas.box(area, m, radius: 10), false)
                let at = m(area.origin)
                canvas.drawBitmap(picture, Matrix(area.width * m.a / Double(cols), 0, 0, area.height * m.d / Double(rows), at.x, at.y), alpha: 1, smooth: true)
                canvas.popClip()
            }
            if let spot {
                let p = CGPoint(x: area.minX + spot.x * area.width, y: area.minY + spot.y * area.height)
                canvas.fill(CGRect(x: p.x - 14, y: p.y - 14, width: 28, height: 28), m, radius: 14, white)
                canvas.fill(CGRect(x: p.x - 10, y: p.y - 10, width: 20, height: 20), m, radius: 10, Paint.Ink(ink.rgb).color())
            }
        default:
            for (i, name) in ["Red", "Green", "Blue"].enumerated() {
                let shift = UInt32(16 - 8 * i), value = Double(ink.rgb >> shift & 255) / 255
                canvas.text(strings("EditImage.CanvasColorPicker." + name, fallback: name.uppercased()), size: 12, gray, m) { _ in CGPoint(x: 16, y: self.slider(i).minY - 8) }
                canvas.text("\(ink.rgb >> shift & 255)", size: 12, white, m) { CGPoint(x: w - 16 - $0, y: self.slider(i).minY - 8) }
                let rest = ink.rgb & ~(255 << shift)
                track(canvas, m, slider(i), Paint.Ink(rest).color(), Paint.Ink(rest | 255 << shift).color(), value)
            }
        }
        canvas.text(strings("EditImage.CanvasColorPicker.Opacity", fallback: "OPACITY"), size: 12, gray, m) { _ in CGPoint(x: 16, y: self.opacity.minY - 8) }
        canvas.text("\(Int((ink.alpha * 100).rounded()))%", size: 12, white, m) { CGPoint(x: w - 16 - $0, y: self.opacity.minY - 8) }
        track(canvas, m, opacity, Paint.Ink(ink.rgb, alpha: 0).color(), Paint.Ink(ink.rgb).color(), ink.alpha, checks: true)
    }

    private func track(_ canvas: Canvas, _ m: Matrix, _ r: CGRect, _ a: Color, _ b: Color, _ value: Double, checks: Bool = false) {
        let bar = r.insetBy(dx: 0, dy: 2), radius = Double(bar.height) / 2
        canvas.pushClip(Canvas.box(bar, m, radius: radius), false)
        if checks {
            canvas.fill(bar, m, white)
            for y in 0..<Int(bar.height / 6) + 1 { for x in stride(from: y % 2, to: Int(bar.width / 6) + 1, by: 2) { canvas.fill(CGRect(x: bar.minX + CGFloat(x) * 6, y: bar.minY + CGFloat(y) * 6, width: 6, height: 6), m, Color(r: 0.8, g: 0.8, b: 0.8, a: 1)) } }
        }
        canvas.addStop(0, a)
        canvas.addStop(1, b)
        let p = m(CGPoint(x: bar.minX, y: 0)), q = m(CGPoint(x: bar.maxX, y: 0))
        canvas.fillLinearGradient(p.x, 0, q.x, 0)
        canvas.popClip()
        let x = Double(bar.minX) + radius + (Double(bar.width) - radius * 2) * value
        let knob = CGRect(x: x - radius, y: Double(bar.minY), width: radius * 2, height: radius * 2)
        canvas.ring(knob.insetBy(dx: 2.5, dy: 2.5), m, 3, white)
        canvas.ring(knob.insetBy(dx: 0.5, dy: 0.5), m, 1, black(0.3))
    }

    private func part(_ p: CGPoint) -> Part? {
        if p.y < 46 { return p.x > bounds.width - 50 ? .close : p.x < 46 ? .sample : nil }
        if p.y < 90 { return .tab(min(2, max(0, Int((p.x - 16) / max(1, (bounds.width - 32) / 3))))) }
        if p.y >= opacity.minY - 4 { return .opacity }
        if tab < 2 { return area.contains(p) ? .area : nil }
        return (0..<3).first { slider($0).insetBy(dx: 0, dy: -8).contains(p) }.map { [.red, .green, .blue][$0] }
    }

    private func take(_ p: CGPoint) {
        func along(_ r: CGRect) -> Double { min(1, max(0, Double(p.x - r.minX - r.height / 2) / Double(max(1, r.width - r.height)))) }
        switch held {
        case .area:
            let x = min(0.9999, max(0, (p.x - area.minX) / area.width)), y = min(0.9999, max(0, (p.y - area.minY) / area.height))
            if tab == 0 { ink.rgb = Self.grid[Int(y * 10) * 12 + Int(x * 12)] } else { spot = CGPoint(x: x, y: y); ink.rgb = Self.spectrum(x, y).rgb }
        case .opacity: ink.alpha = along(opacity)
        case .red, .green, .blue:
            let i = held == .red ? 0 : held == .green ? 1 : 2, shift = UInt32(16 - 8 * i)
            ink.rgb = ink.rgb & ~(255 << shift) | UInt32((along(slider(i)) * 255).rounded()) << shift
        default: return
        }
        redraw()
        onChange(ink)
    }

    override func mouseDown(with event: LoomInputEvent) {
        held = part(point(event))
        if case let .tab(index)? = held { tab = index; redraw() }
        take(point(event))
    }
    override func mouseDragged(with event: LoomInputEvent) { take(point(event)) }
    override func mouseUp(with event: LoomInputEvent) {
        let over = part(point(event))
        if held == .close, over == .close { onClose() }
        if held == .sample, over == .sample { onSample() }
        held = nil
    }
}

/// Takes a colour from the picture: a magnifier follows the pointer, a click picks.
final class PaintEyedropper: DrawnView {
    var onPick: (Paint.Ink?) -> Void = { _ in }
    private let shown: PhotoPicture?
    private let seen: CGSize
    private var spot: CGPoint?

    init(_ session: PaintSession) {
        var edit = session.edit
        edit.paint = session.paint
        shown = edit.render(session.picture)
        seen = session.seen
        super.init(scale: session.scale)
    }
    required init?(coder: NSCoder) { nil }

    private func sample(_ p: CGPoint) -> (ink: Paint.Ink, x: Int, y: Int)? {
        guard let shown else { return nil }
        let k = min(bounds.width / seen.width, bounds.height / seen.height), w = seen.width * k, h = seen.height * k
        let x = Int((p.x - (bounds.width - w) / 2) / w * CGFloat(shown.width)), y = Int((p.y - (bounds.height - h) / 2) / h * CGFloat(shown.height))
        guard x >= 0, y >= 0, x < shown.width, y < shown.height else { return nil }
        let at = (y * shown.width + x) * 4
        return (Paint.Ink(UInt32(shown.pixels[at + 2]) << 16 | UInt32(shown.pixels[at + 1]) << 8 | UInt32(shown.pixels[at])), x, y)
    }

    override func draw(_ canvas: Canvas, _ m: Matrix) {
        guard let spot, let shown, let (ink, x, y) = sample(spot) else { return }
        let r = CGRect(x: spot.x - 44, y: spot.y - 44, width: 88, height: 88), cell = 88.0 / 11
        canvas.pushClip(Canvas.box(r, m, radius: 44), false)
        let at = m(CGPoint(x: r.minX - (Double(x) - 5) * cell, y: r.minY - (Double(y) - 5) * cell))
        canvas.drawBitmap(shown.bitmap, Matrix(cell * m.a, 0, 0, cell * m.d, at.x, at.y), alpha: 1, smooth: false)
        canvas.popClip()
        canvas.ring(r, m, 6, ink.color())
        canvas.ring(r.insetBy(dx: -3.5, dy: -3.5), m, 1, white)
        canvas.ring(CGRect(x: spot.x - cell / 2, y: spot.y - cell / 2, width: cell, height: cell), m, 1.5, white, radius: 1)
    }

    override var tracksPointer: Bool { true }
    override func mouseMoved(with event: LoomInputEvent) { spot = point(event); redraw() }
    override func mouseDown(with event: LoomInputEvent) { spot = point(event); redraw() }
    override func mouseDragged(with event: LoomInputEvent) { spot = point(event); redraw() }
    override func mouseUp(with event: LoomInputEvent) { onPick(sample(point(event))?.ink) }
}
