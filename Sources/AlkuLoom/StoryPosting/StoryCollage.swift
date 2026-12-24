import AlkuCore
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI

/// How a collage divides the canvas: tiles in each row (the Mac's StoryPhotoCollage).
struct StoryCollageLayout: Equatable {
    /// In the order of the Mac's menu.
    static let all = [[2, 2], [1, 1], [2], [2, 1], [1, 2], [1, 1, 1], [3], [1, 2, 2], [2, 2, 1], [2, 2, 2]].map(Self.init)
    let rows: [Int]
    var count: Int { rows.reduce(0, +) }
    var key: String { rows.map(String.init).joined(separator: "-") }

    /// The tiles, row by row, each row and each tile of it equal.
    func frames(in size: CGSize) -> [CGRect] {
        rows.enumerated().flatMap { row, columns in
            (0..<columns).map { column in
                let w = size.width / CGFloat(columns), h = size.height / CGFloat(rows.count)
                return CGRect(x: CGFloat(column) * w, y: CGFloat(row) * h, width: w, height: h)
            }
        }
    }
}

/// A photo in its tile: it fills the tile, and can be moved and zoomed within it (StoryCollageFraming).
struct StoryCollageTile {
    let picture: PhotoPicture
    let bitmap: Bitmap
    /// 1 to 4; the offset in the tile's sizes.
    var zoom = 1.0
    var offset = CGPoint.zero

    init?(_ picture: PhotoPicture) {
        guard let bitmap = Bitmap(bgra: picture.pixels, width: picture.width, height: picture.height, stride: picture.width * 4) else { return nil }
        self.picture = picture
        self.bitmap = bitmap
    }

    private func shown(_ tile: CGSize) -> CGSize {
        let k = max(Double(tile.width) / Double(picture.width), Double(tile.height) / Double(picture.height)) * zoom
        return CGSize(width: Double(picture.width) * k, height: Double(picture.height) * k)
    }

    /// The whole photo's place when its tile is there; no edge comes inside the tile.
    func frame(in tile: CGRect) -> CGRect {
        let size = shown(tile.size), o = settled(offset, tile.size)
        return CGRect(x: tile.midX - size.width / 2 + o.x * tile.width, y: tile.midY - size.height / 2 + o.y * tile.height, width: size.width, height: size.height)
    }

    private func settled(_ o: CGPoint, _ tile: CGSize) -> CGPoint {
        let size = shown(tile), x = max(0, (size.width / tile.width - 1) / 2), y = max(0, (size.height / tile.height - 1) / 2)
        return CGPoint(x: min(x, max(-x, o.x)), y: min(y, max(-y, o.y)))
    }

    mutating func move(_ dx: CGFloat, _ dy: CGFloat, _ tile: CGSize) {
        let now = settled(offset, tile)
        offset = settled(CGPoint(x: now.x + dx / tile.width, y: now.y + dy / tile.height), tile)
    }

    mutating func zoom(by factor: Double, _ tile: CGSize) {
        zoom = min(4, max(1, zoom * factor))
        offset = settled(offset, tile)
    }
}

/// The window of a collage: photos in tiles become one picture for the composer. Videos are left out.
public final class StoryCollage {
    private let editors: PhotoEditors, strings: Strings
    private(set) var layout = StoryCollageLayout.all[0]
    private(set) var tiles: [StoryCollageTile?] = Array(repeating: nil, count: 4)
    private lazy var stage = StoryCollageStage(self, scale: editors.scale)
    private lazy var control = EmbeddedView(stage)
    public private(set) weak var modal: Modal?
    /// Asks for photos; the first goes to the tile that was clicked.
    public var onChoose: (@escaping ([String]) -> Void) -> Void = { _ in }
    /// The menu of a full tile, at a point of the window.
    public var onMenu: (Int, CGPoint) -> Void = { _, _ in }

    public init(editors: PhotoEditors, strings: Strings) {
        self.editors = editors
        self.strings = strings
    }

    var isFull: Bool { !tiles.contains { $0 == nil } }

    /// `done` gets a JPEG of the canvas's size in the temporary folder.
    public func open(_ done: @escaping (String) -> Void) {
        modal = editors.modals.open("alkugram.story.collage", title: strings("Story.CreationView.Collage"), button: strings("Navigation.Next"), width: 320) { _ in }
        guard let modal else { return }
        // The window keeps the collage as long as it is open.
        modal.onPrimary = { [self] in
            guard isFull else { return true }
            guard let path = write() else { editors.modals.toast(strings("UnknownError")); return true }
            self.modal?.finish(.bool(true))
            done(path)
            return true
        }
        modal.onEmit = { [weak self] name, args in
            guard name == "layout", let key = args.first?.text, let layout = StoryCollageLayout.all.first(where: { $0.key == key }) else { return }
            self?.choose(layout)
        }
        modal.view.media = { [weak self] element, _ in element.style.image == "storyCollage:stage" ? self?.control : nil }
        publish()
        modal.view.updateNow()
    }

    private func publish() {
        modal?.view.runtime.set("s", .record(["layout": .string(layout.key), "layouts": .list(StoryCollageLayout.all.map { .record(["key": .string($0.key), "rows": .list($0.rows.map { .int($0) })]) })]))
        modal?.view.runtime.set("full", .bool(isFull))
        editors.modals.layoutAll()
        stage.redraw()
    }

    /// The photos stay in their order; those without a tile go.
    func choose(_ new: StoryCollageLayout) {
        let kept = tiles.compactMap { $0 }.prefix(new.count).map { tile in var tile = tile; tile.zoom = 1; tile.offset = .zero; return Optional(tile) }
        layout = new
        tiles = kept + Array(repeating: nil, count: new.count - kept.count)
        publish()
    }

    public func choose(at index: Int) { onChoose { [weak self] in self?.put($0, at: index) } }

    /// The first photo into that tile, the others into the empty ones.
    public func put(_ paths: [String], at index: Int = 0) {
        let paths = paths.filter { let kind = OutgoingFile(path: $0)?.kind; return kind != .video && kind != .gif }
        guard !paths.isEmpty else { editors.modals.toast(strings("AlkuGram.Story.CollagePhotos")); return }
        guard tiles.indices.contains(index) else { return }
        let free = [index] + tiles.indices.filter { $0 != index && tiles[$0] == nil }
        if paths.count > free.count { editors.modals.toast(strings("StoryCreationController.CollageFileLimit")) }
        for (path, at) in zip(paths, free) {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let picture = OutgoingFile.editable(path)
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let tile = picture.flatMap(StoryCollageTile.init) { if self.tiles.indices.contains(at) { self.tiles[at] = tile } } else { self.editors.modals.toast(self.strings("UnknownError")) }
                    self.publish()
                    LoomTransaction.flush()
                }
            }
        }
    }

    public func remove(at index: Int) {
        guard tiles.indices.contains(index) else { return }
        tiles[index] = nil
        publish()
    }

    func swap(_ a: Int, _ b: Int) {
        guard a != b, tiles.indices.contains(a), tiles.indices.contains(b) else { return }
        tiles.swapAt(a, b)
        publish()
    }

    func alter(_ index: Int, _ body: (inout StoryCollageTile) -> Void) {
        guard tiles.indices.contains(index), var tile = tiles[index] else { return }
        body(&tile)
        tiles[index] = tile
        stage.redraw()
    }

    // MARK: The picture

    /// The tiles on black; `size` in the matrix's own points.
    func draw(_ canvas: Canvas, _ m: Matrix, _ size: CGSize) {
        canvas.fill(CGRect(origin: .zero, size: size), m, Color(r: 0, g: 0, b: 0, a: 1))
        for (tile, box) in zip(tiles, layout.frames(in: size)) {
            guard let tile else { continue }
            let path = PathBuilder(), corners = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)].map { m($0) }
            // Whole pixels, so that no seam shows between two photos.
            for (i, p) in corners.enumerated() { if i == 0 { path.moveTo(p.x.rounded(), p.y.rounded()) } else { path.lineTo(p.x.rounded(), p.y.rounded()) } }
            path.close()
            canvas.pushClip(path, false)
            // A little over the edge for the same reason.
            let r = tile.frame(in: box).insetBy(dx: -0.5, dy: -0.5)
            canvas.drawBitmap(tile.bitmap, Matrix(Double(r.width) / Double(tile.bitmap.width), 0, 0, Double(r.height) / Double(tile.bitmap.height), Double(r.minX), Double(r.minY)).then(m), alpha: 1, smooth: true)
            canvas.popClip()
        }
    }

    func write() -> String? {
        let size = StoryPlace.photo
        guard isFull, let canvas = Canvas(width: Int(size.width), height: Int(size.height)) else { return nil }
        draw(canvas, .identity, size)
        return OutgoingFile.write(.init(pixels: canvas.pixels(), width: canvas.width, height: canvas.height, turned: false), quality: 92)
    }
}

/// The tiles: an empty one takes a click, a photo moves in its tile, changes places with another when it is taken there,
/// and grows with the wheel.
final class StoryCollageStage: DrawnView {
    private unowned let collage: StoryCollage
    private var last = CGPoint.zero, held: Int?, target: Int?, moved = false
    /// The photo as it was before it was taken to another tile.
    private var before: StoryCollageTile?

    init(_ collage: StoryCollage, scale: CGFloat) {
        self.collage = collage
        super.init(scale: scale)
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { nil }

    private var frames: [CGRect] { collage.layout.frames(in: bounds.size) }
    private func index(at p: CGPoint) -> Int? { frames.firstIndex { $0.contains(p) } }

    override func draw(_ canvas: Canvas, _ m: Matrix) {
        collage.draw(canvas, m, bounds.size)
        let white = Color(r: 1, g: 1, b: 1, a: 1)
        for (index, box) in frames.enumerated() {
            if collage.tiles[index] == nil {
                canvas.fill(box, m, Color(r: 1, g: 1, b: 1, a: 0.07))
                canvas.fill(CGRect(x: box.midX - 9, y: box.midY - 1, width: 18, height: 2), m, white)
                canvas.fill(CGRect(x: box.midX - 1, y: box.midY - 9, width: 2, height: 18), m, white)
            }
            let line = Color(r: 1, g: 1, b: 1, a: 0.35)
            if box.minX > 0.5 { canvas.fill(CGRect(x: box.minX - 0.5, y: box.minY, width: 1, height: box.height), m, line) }
            if box.minY > 0.5 { canvas.fill(CGRect(x: box.minX, y: box.minY - 0.5, width: box.width, height: 1), m, line) }
        }
        if let target, frames.indices.contains(target) { canvas.ring(frames[target].insetBy(dx: 1, dy: 1), m, 2, white, radius: 0) }
    }

    override func mouseDown(with event: LoomInputEvent) {
        last = point(event)
        moved = false
        target = nil
        held = index(at: last)
        before = held.flatMap { collage.tiles[$0] }
    }

    override func mouseDragged(with event: LoomInputEvent) {
        let p = point(event)
        guard let held, before != nil, moved || hypot(p.x - last.x, p.y - last.y) > 3 else { return }
        moved = true
        let over = index(at: p), new = over == held ? nil : over
        if new == nil { let size = frames[held].size, dx = p.x - last.x, dy = p.y - last.y; collage.alter(held) { $0.move(dx, dy, size) } }
        last = p
        if new != target { target = new; redraw() }
    }

    override func mouseUp(with event: LoomInputEvent) {
        defer { held = nil; target = nil; before = nil; redraw() }
        guard let held else { return }
        if !moved { if before == nil { collage.choose(at: held) } else { collage.onMenu(held, event.locationInWindow) } }
        if let target, let before { collage.alter(held) { $0 = before }; collage.swap(held, target) }
    }

    override func rightMouseDown(with event: LoomInputEvent) {
        if let index = index(at: point(event)), collage.tiles[index] != nil { collage.onMenu(index, event.locationInWindow) }
    }

    override func scrollWheel(with event: LoomInputEvent) {
        guard let index = index(at: point(event)) else { return }
        let k = event.hasPreciseScrollingDeltas ? 1.0 : 30.0, size = frames[index].size
        collage.alter(index) { $0.zoom(by: exp(Double(event.scrollingDeltaY) * k / 200), size) }
    }
}
