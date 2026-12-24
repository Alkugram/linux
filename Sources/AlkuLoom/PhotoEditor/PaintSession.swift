import AlkuCore
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore

/// `imageCanvas`: drawing on a picture (the Mac's media.image_canvas.loom, run as it is, and its EditImageCanvasSession).
/// Holds the tools, the drawings and their undo; the pointer works on them through PaintAreaView.
public final class PaintSession {
    struct ToolState: Equatable { var ink: Paint.Ink; var size: Double }
    static let defaults: [Paint.Tool: ToolState] = [
        .pen: .init(ink: .init(0xFF453A), size: 0.23), .arrow: .init(ink: .init(0xFF8A00), size: 0.23), .marker: .init(ink: .init(0xFFD60A), size: 0.75),
        .neon: .init(ink: .init(0x34C759), size: 0.4), .blur: .init(ink: .init(0xFFFFFF), size: 0.5), .eraser: .init(ink: .init(0xFFFFFF), size: 0.5),
    ]
    static let presets: [UInt32] = [0xFF453A, 0xFF8A00, 0xFFD60A, 0x34C759, 0x63E6E2, 0x0A84FF, 0xBF5AF2, 0xFFFFFF]

    public let picture: PhotoPicture
    /// Which way the picture is turned and what is cut away; its drawings are `paint`.
    let edit: PhotoEdit
    let place: Matrix
    /// The size of what is seen, in the picture's pixels, and its longer side.
    let seen: CGSize
    let unit: Double
    let strings: Strings
    let scale: CGFloat
    private let settings: LocalSettings
    public private(set) var paint: Paint
    private let before: Paint
    private var past: [Paint] = [], future: [Paint] = []
    private(set) var tool = Paint.Tool.pen
    private(set) var tools = PaintSession.defaults
    private(set) var selected: Int?
    /// The text being typed, how it was before, and the caret (in UTF-16 units).
    private(set) var editing: Int?
    private var editedBefore: Paint?
    var caret = 0
    private var changing = false
    private var picking = false, sampling = false
    private var preview = 0.0
    var viewport = CGSize(width: 720, height: 600)
    /// Where a story's canvas is in the editor; nil for a picture's.
    public var storyFrame: ((CGSize) -> CGRect)?
    private var emitters: [UUID: (Value) -> Void] = [:]
    private(set) lazy var area = PaintAreaView(self)
    private lazy var areaControl = EmbeddedView(area)

    public var onMenu: (_ items: [MenuItem], _ pick: @escaping (Int) -> Void) -> Void = { _, _ in }
    public var onDone: (Paint) -> Void = { _ in }
    public var onCancel: () -> Void = {}

    public init(picture: PhotoPicture, edit: PhotoEdit, strings: Strings, scale: CGFloat, settings: LocalSettings = .shared) {
        self.picture = picture
        self.edit = edit
        self.strings = strings
        self.scale = scale
        self.settings = settings
        place = edit.placing(picture.size)
        seen = edit.kept(picture.size).size
        unit = Double(max(seen.width, seen.height))
        paint = edit.paint
        before = edit.paint
        load()
    }

    // MARK: The tools' settings

    private static let key = "photoEditor.tools"
    private func load() {
        guard let stored = settings.value(Self.key) as? [String: Any] else { return }
        if let name = stored["tool"] as? String, let tool = Paint.Tool(rawValue: name) { self.tool = tool }
        for (name, value) in stored["tools"] as? [String: [String: Any]] ?? [:] {
            guard let tool = Paint.Tool(rawValue: name), let hex = value["color"] as? String, let ink = Paint.Ink(hex: hex), let size = (value["size"] as? NSNumber)?.doubleValue else { continue }
            tools[tool] = ToolState(ink: Paint.Ink(ink.rgb, alpha: (value["alpha"] as? NSNumber)?.doubleValue ?? 1), size: min(1, max(0, size)))
        }
    }
    private func save() {
        settings.set(Self.key, ["tool": tool.rawValue, "tools": Dictionary(uniqueKeysWithValues: tools.map { ($0.key.rawValue, ["color": $0.value.ink.hex, "alpha": $0.value.ink.alpha, "size": $0.value.size] as [String: Any]) })] as [String: Any])
    }

    // MARK: Changing

    var canUndo: Bool { !past.isEmpty }
    var hasChanges: Bool { paint != before }
    var selectedEntity: Paint.Entity? { selected.flatMap { id in paint.entities.first { $0.id == id } } }
    var ink: Paint.Ink { selectedEntity?.ink ?? tools[tool]!.ink }

    /// The state before the next change, for Undo.
    func keep(_ state: Paint? = nil) {
        past.append(state ?? paint)
        if past.count > 100 { past.removeFirst() }
        future = []
    }

    func change(undoable: Bool = true, _ body: (inout Paint) -> Void) {
        if undoable { keep() }
        body(&paint)
        if let selected, !paint.entities.contains(where: { $0.id == selected }) { self.selected = nil }
        publish()
    }

    func edit(_ id: Int, undoable: Bool = true, _ body: (inout Paint.Entity) -> Void) {
        guard let index = paint.entities.firstIndex(where: { $0.id == id }) else { return }
        change(undoable: undoable) { body(&$0.entities[index]) }
    }

    func add(_ stroke: Paint.Stroke) {
        // Nothing to erase: not a change.
        if stroke.tool == .eraser, paint.strokes.isEmpty { publish(); return }
        if stroke.tool == .arrow, !stroke.fills, Paint.arrowHead(stroke.points, width: stroke.width, unit: stroke.unit) == nil { publish(); return }
        change { if stroke.tool == .eraser, stroke.fills { $0.strokes = [] } else { $0.strokes.append(stroke) } }
    }

    public func undo() {
        guard editing == nil, let last = past.popLast() else { return }
        future.append(paint)
        restore(last)
    }

    public func redo() {
        guard editing == nil, let next = future.popLast() else { return }
        past.append(paint)
        restore(next)
    }

    private func restore(_ state: Paint) {
        paint = state
        selected = nil
        publish()
    }

    func select(_ id: Int?) {
        guard selected != id else { return }
        selected = id
        publish()
    }

    // MARK: Texts and shapes

    /// How a new thing stands upright on a turned or mirrored picture.
    private func upright(_ content: Paint.Entity.Content, ink: Paint.Ink) -> Paint.Entity {
        let back = place.inverse, mirrored = back.determinant < 0
        let down = CGPoint(x: back.c, y: back.d)
        return Paint.Entity(id: (paint.entities.map(\.id).max() ?? 0) + 1, content: content, center: back(CGPoint(x: seen.width / 2, y: seen.height / 2)),
                            rotation: atan2(down.y, down.x) - .pi / 2, mirrored: mirrored, ink: ink, unit: unit)
    }

    func addText() {
        finishText(commit: true)
        var entity = upright(.text(.init()), ink: Paint.Ink(0xFFFFFF))
        entity.center = place.inverse(area.visibleMiddle)
        let old = paint
        paint.entities.append(entity)
        selected = entity.id
        startText(entity.id, before: old)
    }

    func add(_ kind: Paint.Entity.ShapeKind) {
        finishText(commit: true)
        let width = Double(seen.width) * 0.5, ink = tools[tool]!.ink
        var entity: Paint.Entity
        if kind == .arrow {
            let back = place.inverse, middle = area.visibleMiddle, half = width / 2
            func at(_ dx: Double) -> CGPoint { back(CGPoint(x: middle.x + dx, y: middle.y)) }
            entity = upright(.line(.init(start: at(-half), mid: at(0), end: at(half))), ink: ink)
            entity.line = 0.3
        } else {
            let height = kind == .star ? width : kind == .bubble ? width * 0.7 : width * 0.75
            entity = upright(.shape(.init(kind: kind, size: CGSize(width: width, height: height), tail: kind == .bubble ? CGPoint(x: 0.16, y: height * 0.18) : .zero)), ink: ink)
            entity.center = place.inverse(area.visibleMiddle)
        }
        change { $0.entities.append(entity) }
        select(entity.id)
    }

    func startText(_ id: Int, before: Paint? = nil) {
        guard let text = paint.entities.first(where: { $0.id == id })?.text else { return }
        editedBefore = before ?? paint
        editing = id
        selected = id
        caret = text.string.utf16.count
        area.takeKeys()
        publish()
    }

    func type(_ text: String) { rewrite(caret..<caret, text) }

    private func rewrite(_ range: Range<Int>, _ text: String) {
        guard let editing, let index = paint.entities.firstIndex(where: { $0.id == editing }), case var .text(t) = paint.entities[index].content else { return }
        var units = Array(t.string.utf16)
        guard range.lowerBound >= 0, range.upperBound <= units.count else { return }
        units.replaceSubrange(range, with: Array(text.utf16))
        guard units.count <= 1000 else { return }
        t.string = String(decoding: units, as: UTF16.self)
        paint.entities[index].content = .text(t)
        caret = range.lowerBound + text.utf16.count
        publish()
    }

    /// The caret one character on (or back) from where it is.
    private func beside(_ step: Int) -> Int {
        guard let string = selectedEntity?.text?.string else { return caret }
        let at = String.Index(utf16Offset: caret, in: string)
        if step < 0 { return at > string.startIndex ? string.index(before: at).utf16Offset(in: string) : 0 }
        return at < string.endIndex ? string.index(after: at).utf16Offset(in: string) : string.utf16.count
    }

    /// Keys while a text is typed; false for those that mean nothing here.
    func textKey(_ event: LoomInputEvent) -> Bool {
        guard editing != nil else { return false }
        let count = selectedEntity?.text?.string.utf16.count ?? 0
        switch event.keyCode {
        case 36, 76: type("\n")
        case 51: rewrite(beside(-1)..<caret, "")
        case 117: rewrite(caret..<beside(1), "")
        case 123: caret = beside(-1); publish()
        case 124: caret = beside(1); publish()
        case 115, 126: caret = 0; publish()
        case 119, 125: caret = count; publish()
        default:
            guard event.modifierFlags.isDisjoint(with: [.control, .command]), let text = event.characters, !text.isEmpty,
                  text.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) }) else { return false }
            type(text)
        }
        return true
    }

    func finishText(commit: Bool) {
        guard let id = editing, let old = editedBefore else { return }
        editing = nil
        editedBefore = nil
        let empty = paint.entities.first { $0.id == id }?.text?.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
        if !commit { paint = old } else if empty { paint.entities.removeAll { $0.id == id } }
        if !paint.entities.contains(where: { $0.id == id }) { selected = nil }
        if paint != old { keep(old) }
        publish()
    }

    /// What a click on the selected thing, or the right button, offers.
    func showMenu(_ id: Int) {
        guard let entity = paint.entities.first(where: { $0.id == id }) else { return }
        select(id)
        var items: [MenuItem] = [], acts: [() -> Void] = []
        func item(_ key: String, _ fallback: String, _ icon: String = "", destructive: Bool = false, _ act: @escaping () -> Void) {
            items.append(MenuItem(String(items.count), "", strings(key, fallback: fallback), destructive: destructive, icon: icon))
            acts.append(act)
        }
        if entity.text != nil { item("VoiceOver.Common.Edit", "Edit", "menu_edit") { [weak self] in self?.startText(id) } }
        if case let .shape(shape) = entity.content, shape.kind == .bubble { item("EditImage.CanvasController.Flip", "Flip") { [weak self] in self?.flip() } }
        item("EditImage.CanvasController.MoveForward", "Move Forward", "menu_to_front") { [weak self] in
            self?.change { let one = $0.entities.firstIndex { $0.id == id }!; $0.entities.append($0.entities.remove(at: one)) }
        }
        item("EditImage.CanvasController.Duplicate", "Duplicate", "menu_copy") { [weak self] in self?.duplicate(id) }
        item("VoiceOver.Common.Delete", "Delete", "menu_delete", destructive: true) { [weak self] in self?.change { $0.entities.removeAll { $0.id == id } } }
        onMenu(items) { if acts.indices.contains($0) { acts[$0]() } }
    }

    private func duplicate(_ id: Int) {
        guard var copy = paint.entities.first(where: { $0.id == id }) else { return }
        copy.id = (paint.entities.map(\.id).max() ?? 0) + 1
        copy.move(unit * 0.03, unit * 0.03)
        change { $0.entities.append(copy) }
        select(copy.id)
    }

    private func flip() {
        guard let id = selected else { return }
        edit(id) { entity in
            guard case var .shape(shape) = entity.content else { return }
            shape.tail.x = 1 - shape.tail.x
            entity.content = .shape(shape)
        }
    }

    // MARK: The document's state

    private func center() -> (kind: String, filled: Bool, line: String) {
        if editing != nil { return ("none", false, "oneSidedArrow") }
        switch selectedEntity?.content {
        case let .shape(shape)?: return (shape.kind == .bubble ? "bubble" : "shape", shape.filled, "oneSidedArrow")
        case let .line(line)?: return ("vector", false, line.kind.rawValue)
        case .text?: return ("none", false, "oneSidedArrow")
        case nil: return (area.zoom > 1 ? "zoom" : "none", false, "oneSidedArrow")
        }
    }

    public func record() -> Value {
        let center = center(), ink = ink, story = storyFrame?(viewport)
        let text: Value = selectedEntity?.text.map { t in
            .record(["style": .string(t.style.rawValue), "alignment": .string(t.align.rawValue), "fontId": .int(t.font), "fontTitle": .string(PaintText.fonts[min(max(0, t.font), PaintText.fonts.count - 1)].title)])
        } ?? .null
        return .record([
            "tool": .string(tool.rawValue),
            "tools": .list(Paint.Tool.allCases.map { id in
                let state = tools[id]!
                return .record([
                    "id": .string(id.rawValue), "color": .string(state.ink.hex), "darkColor": .string(state.ink.times(0.7).hex), "size": .num(state.size),
                    "hasBand": .bool(![.blur, .eraser].contains(id)), "hasTip": .bool(id != .eraser), "tipAbove": .bool([.pen, .arrow, .eraser].contains(id)),
                    "labelKey": .string("VoiceOver.ImageEditor." + id.rawValue.prefix(1).uppercased() + id.rawValue.dropFirst()),
                ])
            }),
            "mode": .string(selectedEntity?.text != nil ? "text" : "drawing"), "canUndo": .bool(canUndo), "canRedo": .bool(!future.isEmpty), "canClear": .bool(!paint.isEmpty),
            "hasChanges": .bool(hasChanges), "isEditingText": .bool(editing != nil), "hasSelectedEntity": .bool(selected != nil), "isExporting": .bool(false),
            "stickersAvailable": .bool(false), "centerKind": .string(center.kind), "drawType": .string(center.filled ? "fill" : "stroke"), "vectorType": .string(center.line),
            "currentColor": .string(ink.hex), "currentColorAlpha": .num(ink.alpha), "currentColorIsPreset": .bool(ink.alpha >= 1 && Self.presets.contains(ink.rgb)), "currentColorKey": .string(""),
            "hasSizeSlider": .bool(true), "sizeSliderValue": .num(selectedEntity?.sizeValue ?? tools[tool]!.size), "sizePreviewDiameter": .num(preview), "selectedText": text,
            "colorPickerOpen": .bool(picking), "eyedropperOpen": .bool(sampling), "weatherLoading": .bool(false), "embeddedInStory": .bool(story != nil),
            "viewportWidth": .num(Double(viewport.width)), "viewportHeight": .num(Double(viewport.height)),
            "storyCanvasX": .num(Double(story?.minX ?? 0)), "storyCanvasY": .num(Double(story?.minY ?? 0)), "storyCanvasWidth": .num(Double(story?.width ?? 0)), "storyCanvasHeight": .num(Double(story?.height ?? 0)),
        ])
    }

    public func publish() {
        area.redraw()
        let value = record()
        for emit in emitters.values { emit(value) }
    }

    func setInk(_ ink: Paint.Ink, final: Bool) {
        if let selected {
            edit(selected, undoable: !changing && editing == nil) { $0.ink = ink }
            changing = !final
        } else if ![.blur, .eraser].contains(tool) {
            tools[tool]!.ink = ink
            save()
            publish()
        } else {
            // Neither has a colour: the pen takes it.
            tool = .pen
            tools[.pen]!.ink = ink
            save()
            publish()
        }
    }

    /// Ends the eyedropper with a colour, or without one.
    func sampled(_ ink: Paint.Ink?) {
        sampling = false
        if let ink { setInk(ink, final: true) } else { publish() }
    }

    // MARK: The library

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("imageCanvas.state") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.emitters[id] = emit
            emit(self.record())
            return { [weak self] in self?.emitters.removeValue(forKey: id) }
        }
        func action(_ name: String, _ body: @escaping (PaintSession, [Value], LoomCall) -> Void) {
            libraries.implementAction("imageCanvas." + name) { [weak self] args, call in
                if let self { body(self, args, call) }
                call.reply()
            }
        }
        action("didAppear") { me, _, _ in me.area.takeKeys() }
        action("selectTool") { me, args, _ in
            guard let tool = args.first?.asString.flatMap(Paint.Tool.init) else { return }
            me.finishText(commit: true)
            me.tool = tool
            me.selected = nil
            me.save()
            me.publish()
        }
        action("updateSize") { me, args, _ in
            guard let value = args.first?.asDouble.map({ min(1, max(0, $0)) }) else { return }
            let final = args.count > 1 && args[1].isTruthy
            if let id = me.selected {
                me.edit(id, undoable: !me.changing && me.editing == nil) { $0.sizeValue = value }
                me.changing = !final
            } else {
                me.tools[me.tool]!.size = value
                if final { me.save() }
                me.publish()
            }
        }
        action("previewSize") { me, args, _ in
            let value = me.selected == nil ? args.first?.asDouble : nil
            me.preview = value.map { max(4, Paint.width(me.tool, $0 / me.area.zoom, unit: me.unit) * me.area.viewScale) } ?? 0
            me.publish()
        }
        action("selectColor") { me, args, _ in
            if let ink = args.first?.asString.flatMap({ Paint.Ink(hex: $0) }) { me.setInk(ink, final: args.last?.isTruthy ?? true) }
        }
        action("showColorPicker") { me, _, _ in me.picking = true; me.publish() }
        action("hideColorPicker") { me, _, _ in me.picking = false; me.changing = false; me.publish() }
        action("hideEyedropper") { me, _, _ in me.sampled(nil) }
        action("showShapesMenu") { me, args, call in
            guard let event = args.first?.asString else { return }
            let kinds: [(Paint.Entity.ShapeKind, String)] = [(.rectangle, "Rectangle"), (.ellipse, "Ellipse"), (.bubble, "Bubble"), (.star, "Star"), (.arrow, "Arrow")]
            me.onMenu(kinds.enumerated().map { MenuItem(String($0.offset), "", me.strings("EditImage.CanvasController.Shape" + $0.element.1, fallback: $0.element.1), icon: "photoEditor.shape." + $0.element.0.rawValue) }) {
                call.send(event, [.string(kinds[$0].0.rawValue)])
            }
        }
        action("addShape") { me, args, _ in if let kind = args.first?.asString.flatMap(Paint.Entity.ShapeKind.init) { me.add(kind) } }
        action("modeDraw") { me, _, _ in me.finishText(commit: true); me.selected = nil; me.publish() }
        action("addText") { me, _, _ in me.addText() }
        action("endTextEditing") { me, args, _ in me.finishText(commit: args.first?.isTruthy ?? true) }
        func text(_ name: String, _ body: @escaping (inout Paint.Entity.Text, [Value]) -> Void) {
            action(name) { me, args, _ in
                guard let id = me.selected else { return }
                me.edit(id, undoable: me.editing == nil) { entity in
                    guard case var .text(text) = entity.content else { return }
                    body(&text, args)
                    entity.content = .text(text)
                }
            }
        }
        func next<T: CaseIterable & Equatable>(_ value: T) -> T {
            let all = Array(T.allCases)
            return all[(all.firstIndex(of: value)! + 1) % all.count]
        }
        text("cycleTextStyle") { text, _ in text.style = next(text.style) }
        text("cycleTextAlignment") { text, _ in text.align = next(text.align) }
        text("setTextFont") { text, args in if let font = args.first?.asInt ?? args.first?.asString.flatMap({ Int($0) }), PaintText.fonts.indices.contains(font) { text.font = font } }
        action("showFontsMenu") { me, args, call in
            guard let event = args.first?.asString else { return }
            let now = me.selectedEntity?.text?.font
            me.onMenu(PaintText.fonts.enumerated().map { MenuItem(String($0.offset), "", $0.element.title, icon: $0.offset == now ? "menu_check_selected" : "") }) { call.send(event, [.int($0)]) }
        }
        action("undo") { me, _, _ in me.undo() }
        action("redo") { me, _, _ in me.redo() }
        action("clearAll") { me, _, _ in me.finishText(commit: true); me.change { $0 = Paint() } }
        action("toggleDrawType") { me, _, _ in
            guard let id = me.selected else { return }
            me.edit(id) { entity in if case var .shape(shape) = entity.content { shape.filled.toggle(); entity.content = .shape(shape) } }
        }
        action("cycleVectorType") { me, _, _ in
            guard let id = me.selected else { return }
            me.edit(id) { entity in if case var .line(line) = entity.content { line.kind = next(line.kind); entity.content = .line(line) } }
        }
        action("flip") { me, _, _ in me.flip() }
        action("zoomOut") { me, _, _ in me.area.zoomOut() }
        action("deselectEntity") { me, _, _ in me.select(nil) }
        action("deleteSelected") { me, _, _ in if let id = me.selected, me.editing == nil { me.change { $0.entities.removeAll { $0.id == id } } } }
        action("commitDone") { me, args, call in
            me.finishText(commit: true)
            me.save()
            me.onDone(me.paint)
            if let event = args.first?.asString { call.send(event, [.bool(true)]) }
        }
        action("prepareCancel") { me, args, call in
            me.finishText(commit: false)
            me.save()
            if let event = args.first?.asString { call.send(event, [.bool(me.hasChanges)]) }
        }
        action("finishCancel") { me, _, _ in me.onCancel() }
        // No sticker picker and no pasted pictures on the canvas (stickersAvailable is false).
        for name in ["showStickers", "pasteImage"] { action(name) { _, _, _ in } }
    }

    /// The document's `Media("canvas:…")` views.
    public func media(_ name: String, _ changed: @escaping (Value) -> Void) -> LoomNativeControl? {
        if name == "canvas:area" { return areaControl }
        if name.hasPrefix("canvas:sizeSlider:") { return PaintSizeSlider(scale: scale, changed: changed) }
        if name == "canvas:colorPicker" {
            let view = PaintColorPicker(ink: ink, strings: strings, scale: scale)
            view.onChange = { [weak self] in self?.setInk($0, final: false) }
            view.onClose = { [weak self] in self?.picking = false; self?.changing = false; self?.publish() }
            view.onSample = { [weak self] in self?.picking = false; self?.sampling = true; self?.publish() }
            return EmbeddedView(view)
        }
        if name == "canvas:eyedropper" {
            let view = PaintEyedropper(self)
            view.onPick = { [weak self] in self?.sampled($0) }
            return EmbeddedView(view)
        }
        return nil
    }
}
