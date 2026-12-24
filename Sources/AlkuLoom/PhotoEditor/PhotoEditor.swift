import AlkuCore
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore

/// `editImage`: turning, mirroring and cropping a picture (the Mac's avatar.editimage.loom, run as it is, and its
/// EditImageLoomLibrary); its pencil opens a PaintSession. One editor for the preview, stories and the profile photo.
public final class PhotoEditor {
    public let picture: PhotoPicture
    public private(set) var edit: PhotoEdit
    /// The crop keeps these proportions; a round cap shows for a profile photo.
    let fixed: PhotoEdit.Aspect?
    let round: Bool
    let scale: CGFloat
    /// The Done button's title; nil: "Done".
    let doneTitle: String?
    private let before: PhotoEdit
    private var past: [PhotoEdit] = [], future: [PhotoEdit] = []
    private var hidden = false, saving = false
    private var emitters: [UUID: (Value) -> Void] = [:]
    private lazy var crop = PhotoCropView(self)
    private lazy var control = EmbeddedView(crop)

    /// Opens the canvas over the picture as it is now; `done` gets the drawings, or nil when it was given up.
    public var onDraw: (_ edit: PhotoEdit, _ done: @escaping (Paint?) -> Void) -> Void = { _, done in done(nil) }
    /// The finished edit; false keeps the editor open with a notice.
    public var onSave: (_ edit: PhotoEdit, _ done: @escaping (Bool) -> Void) -> Void = { _, done in done(true) }

    public init(picture: PhotoPicture, edit: PhotoEdit = PhotoEdit(), fixed: PhotoEdit.Aspect? = nil, round: Bool = false, doneTitle: String? = nil, scale: CGFloat) {
        self.picture = picture
        self.edit = edit
        self.fixed = fixed
        self.round = round
        self.doneTitle = doneTitle
        self.scale = scale
        if let fixed, self.edit.aspect != fixed || self.edit.crop == nil {
            self.edit.aspect = fixed
            self.edit.crop = Self.largest(fixed, in: self.edit.turned(picture.size))
        }
        before = self.edit
    }

    /// The largest middle part of these proportions, 0 to 1 each way.
    static func largest(_ aspect: PhotoEdit.Aspect, in size: CGSize) -> CGRect? {
        let ratio = aspect.ratio(size)
        guard ratio > 0 else { return nil }
        let w = min(size.width, size.height / ratio) / size.width, h = w * size.width * ratio / size.height
        return CGRect(x: (1 - w) / 2, y: (1 - h) / 2, width: w, height: h)
    }

    // MARK: Changing

    /// Set while the pointer drags the crop: one step for Undo.
    func change(from old: PhotoEdit? = nil, _ body: (inout PhotoEdit) -> Void) {
        guard !saving else { return }
        let last = old ?? edit
        body(&edit)
        if last != edit { past.append(last); future = [] }
        publish()
    }
    /// The crop under the pointer, not a step yet.
    func drag(_ crop: CGRect?) { edit.crop = crop }

    private func step(_ from: inout [PhotoEdit], _ to: inout [PhotoEdit]) {
        guard !saving, let next = from.popLast() else { return }
        to.append(edit)
        edit = next
        publish()
    }
    public func undo() { step(&past, &future) }
    public func redo() { step(&future, &past) }

    private func turn(_ body: (inout PhotoEdit) -> Void) {
        change { edit in
            body(&edit)
            // Fixed proportions other than a square do not turn with the picture.
            let size = edit.turned(self.picture.size), ratio = edit.aspect.ratio(size)
            if ratio > 0, let c = edit.crop, abs(c.height * size.height / max(1, c.width * size.width) - ratio) > 0.01 { edit.crop = Self.largest(edit.aspect, in: size) }
        }
    }

    // MARK: State

    var canReset: Bool { var plain = PhotoEdit(); if let fixed { plain.aspect = fixed; plain.crop = Self.largest(fixed, in: picture.size) }; return edit != plain }

    public func record() -> Value {
        .record([
            "ready": .bool(true), "elementsHidden": .bool(hidden), "orientation": edit.turns == 0 ? .null : .string(["", "right", "down", "left"][edit.turns]),
            "isHorizontalFlipped": .bool(edit.mirrored), "paintingCount": .int(edit.paint.strokes.count), "entityCount": .int(edit.paint.entities.count),
            "dimensions": .string(edit.aspect.rawValue), "fixedDimensions": fixed.map { .string($0.rawValue) } ?? .null, "didApplyInitialSettings": .bool(true),
            "canCutOut": .bool(false), "cutoutAvailable": .bool(false), "doneString": doneTitle.map(Value.string) ?? .null, "isExporting": .bool(saving), "canReset": .bool(canReset),
        ])
    }

    func publish() {
        crop.refresh()
        let value = record()
        for emit in emitters.values { emit(value) }
    }

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("editImage.state") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.emitters[id] = emit
            emit(self.record())
            return { [weak self] in self?.emitters.removeValue(forKey: id) }
        }
        func action(_ name: String, _ body: @escaping (PhotoEditor, [Value], LoomCall) -> Void) {
            libraries.implementAction("editImage." + name) { [weak self] args, call in
                if let self { body(self, args, call) }
                call.reply()
            }
        }
        action("rotate") { me, _, _ in me.turn { $0.rotate() } }
        action("flip") { me, _, _ in me.turn { $0.mirror() } }
        action("setDimensions") { me, args, _ in
            guard me.fixed == nil, let aspect = args.first?.asString.flatMap(PhotoEdit.Aspect.init) else { return }
            me.change { edit in
                edit.aspect = aspect
                if aspect != .none { edit.crop = aspect == .original ? nil : Self.largest(aspect, in: edit.turned(me.picture.size)) }
            }
        }
        action("openDraw") { me, _, _ in
            me.hidden = true
            me.publish()
            me.onDraw(me.edit) { [weak me] paint in
                guard let me else { return }
                me.hidden = false
                me.change { if let paint { $0.paint = paint } }
            }
        }
        action("reset") { me, _, _ in
            me.change { edit in
                edit = PhotoEdit()
                if let fixed = me.fixed { edit.aspect = fixed; edit.crop = Self.largest(fixed, in: me.picture.size) }
            }
        }
        action("save") { me, args, call in
            guard !me.saving, let event = args.first?.asString else { return }
            me.saving = true
            me.publish()
            me.onSave(me.edit) { [weak me] done in
                me?.saving = false
                me?.publish()
                call.send(event, [.string(done ? "saved" : "saveFailed")])
            }
        }
        action("undo") { me, _, _ in me.undo() }
        action("redo") { me, _, _ in me.redo() }
        // Pictures laid over the picture and cutting out an object: the Mac's own (Vision), not here.
        for name in ["openCutout", "cancel", "deleteSelectedImage", "copy", "paste"] { action(name) { _, _, _ in } }
    }

    /// The document's `Media("editImage.canvas")`.
    public func media(_ name: String) -> LoomNativeControl? { name == "editImage.canvas" ? control : nil }
}

/// The turned picture under a dark sheet with a window in it: drag a corner or the window; a double click takes the whole
/// picture (SelectionRectView).
final class PhotoCropView: DrawnView {
    private unowned let editor: PhotoEditor
    private let photo = LoomCALayer()
    private var shown: PhotoEdit?
    private enum Grip { case topLeft, topRight, bottomLeft, bottomRight, window }
    private var grip: Grip?
    private var from = CGPoint.zero, start = CGRect.zero, before: PhotoEdit?

    init(_ editor: PhotoEditor) {
        self.editor = editor
        super.init(scale: editor.scale)
        layer?.insertSublayer(photo, at: 0)
        refresh()
    }
    required init?(coder: NSCoder) { nil }

    func refresh() {
        // The whole picture as turned and drawn on; the crop is only its window.
        var whole = editor.edit
        whole.crop = nil
        whole.aspect = .none
        if whole != shown, let image = whole.render(editor.picture, limit: 1600) {
            shown = whole
            photo.contents = LoomCGImage.bgra(image.pixels, width: image.width, height: image.height)
        }
        redraw()
    }

    /// Where the picture is in the view: fitted into it less 8 points, never enlarged.
    var frameOfPicture: CGRect {
        let size = editor.edit.turned(editor.picture.size), k = min(1, (bounds.width - 8) / size.width, (bounds.height - 8) / size.height)
        let w = max(1, (size.width * k).rounded()), h = max(1, (size.height * k).rounded())
        return CGRect(x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - h) / 2).rounded(), width: w, height: h)
    }
    var window_: CGRect {
        let f = frameOfPicture, c = editor.edit.crop ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        return CGRect(x: f.minX + c.minX * f.width, y: f.minY + c.minY * f.height, width: c.width * f.width, height: c.height * f.height)
    }

    override func drawNow() {
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        photo.frame = frameOfPicture
        LoomCATransaction.commit()
        super.drawNow()
    }

    override func draw(_ canvas: Canvas, _ m: Matrix) {
        let f = frameOfPicture, r = window_, sheet = PathBuilder()
        func rect(_ r: CGRect) -> (Double, Double, Double, Double) { let p = m(r.origin); return (p.x, p.y, r.width * m.a, r.height * m.d) }
        let a = rect(f), b = rect(r)
        sheet.rect(a.0, a.1, a.2, a.3)
        canvas.fillPath(sheet, false, Color(r: 0, g: 0, b: 0, a: 0.8))
        let white = Color(r: 1, g: 1, b: 1, a: 1)
        if editor.round {
            let hole = PathBuilder(), rx = b.2 / 2, ry = b.3 / 2, cx = b.0 + rx, cy = b.1 + ry, k = 0.5523
            hole.moveTo(cx + rx, cy)
            hole.cubicTo(cx + rx, cy + ry * k, cx + rx * k, cy + ry, cx, cy + ry)
            hole.cubicTo(cx - rx * k, cy + ry, cx - rx, cy + ry * k, cx - rx, cy)
            hole.cubicTo(cx - rx, cy - ry * k, cx - rx * k, cy - ry, cx, cy - ry)
            hole.cubicTo(cx + rx * k, cy - ry, cx + rx, cy - ry * k, cx + rx, cy)
            hole.close()
            canvas.clearPath(hole)
        } else {
            canvas.clearRect(b.0, b.1, b.2, b.3)
            let edge = PathBuilder()
            edge.rect(b.0, b.1, b.2, b.3)
            canvas.strokePath(edge, white, .init(width: m.a, cap: .butt, join: .miter, miter: 10, dashes: [], phase: 0), .identity)
        }
        // Corners of 20 points, 2 thick, 2 outside the window.
        let marks = PathBuilder(), o = r.insetBy(dx: -2, dy: -2)
        for (x, right) in [(o.minX, false), (o.maxX, true)] { for (y, low) in [(o.minY, false), (o.maxY, true)] {
            let h = rect(CGRect(x: right ? x - 20 : x, y: low ? y - 2 : y, width: 20, height: 2)), v = rect(CGRect(x: right ? x - 2 : x, y: low ? y - 20 : y, width: 2, height: 20))
            marks.rect(h.0, h.1, h.2, h.3)
            marks.rect(v.0, v.1, v.2, v.3)
        } }
        canvas.fillPath(marks, false, white)
    }

    /// The Mac's SelectionRectDimensions.applyRect, in points of the picture.
    static func fitted(_ rect: CGRect, corner: (left: Bool, top: Bool)?, previous: CGRect, area: CGSize, ratio: CGFloat, least: CGFloat = 40) -> CGRect {
        let least = CGSize(width: min(least, area.width), height: min(least, area.height))
        var size = CGSize(width: min(area.width, max(least.width, rect.width)), height: min(area.height, max(least.height, rect.height))), origin = rect.origin
        if let corner {
            let room = CGSize(width: corner.left ? previous.maxX : area.width - previous.minX, height: corner.top ? previous.maxY : area.height - previous.minY)
            if ratio > 0 {
                let w = min(max(rect.width, least.width, least.height / ratio), room.width, room.height / ratio)
                size = CGSize(width: w, height: w * ratio)
            } else {
                size = CGSize(width: min(size.width, room.width), height: min(size.height, room.height))
            }
            // The opposite corner stays.
            origin = CGPoint(x: corner.left ? previous.maxX - size.width : previous.minX, y: corner.top ? previous.maxY - size.height : previous.minY)
        }
        origin.x = min(max(0, origin.x), area.width - size.width)
        origin.y = min(max(0, origin.y), area.height - size.height)
        return CGRect(origin: origin, size: size)
    }

    override func mouseDown(with event: LoomInputEvent) {
        let p = point(event), r = window_
        func near(_ x: CGFloat, _ y: CGFloat) -> Bool { abs(p.x - x) <= 20 && abs(p.y - y) <= 20 }
        grip = near(r.minX, r.minY) ? .topLeft : near(r.maxX, r.minY) ? .topRight : near(r.minX, r.maxY) ? .bottomLeft : near(r.maxX, r.maxY) ? .bottomRight : r.contains(p) ? .window : nil
        from = p
        start = r
        before = editor.edit
        if grip == nil { super.mouseDown(with: event) }
    }

    override func mouseDragged(with event: LoomInputEvent) {
        guard let grip else { return }
        let p = point(event), f = frameOfPicture, dx = p.x - from.x, dy = p.y - from.y
        let old = start.offsetBy(dx: -f.minX, dy: -f.minY), area = f.size
        var next = old, corner: (left: Bool, top: Bool)?
        switch grip {
        case .window: next.origin.x += dx; next.origin.y += dy
        case .topLeft: next = CGRect(x: old.minX + dx, y: old.minY + dy, width: old.width - dx, height: old.height - dy); corner = (true, true)
        case .topRight: next = CGRect(x: old.minX, y: old.minY + dy, width: old.width + dx, height: old.height - dy); corner = (false, true)
        case .bottomLeft: next = CGRect(x: old.minX + dx, y: old.minY, width: old.width - dx, height: old.height + dy); corner = (true, false)
        case .bottomRight: next = CGRect(x: old.minX, y: old.minY, width: old.width + dx, height: old.height + dy); corner = (false, false)
        }
        let r = Self.fitted(next, corner: corner, previous: old, area: area, ratio: editor.edit.aspect.ratio(area))
        let crop = CGRect(x: r.minX / area.width, y: r.minY / area.height, width: r.width / area.width, height: r.height / area.height)
        editor.drag(crop.width > 0.999 && crop.height > 0.999 ? nil : crop)
        redraw()
    }

    override func mouseUp(with event: LoomInputEvent) {
        if let before, grip != nil {
            if event.clickCount == 2 { editor.change(from: before) { $0.crop = PhotoEditor.largest($0.aspect, in: $0.turned(self.editor.picture.size)) } } else { editor.change(from: before) { _ in } }
        } else { super.mouseUp(with: event) }
        grip = nil
        before = nil
    }
}
