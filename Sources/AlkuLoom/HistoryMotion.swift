import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// What a history row is, for how it comes and goes (ChatHistoryChangeEvents.row).
struct HistoryRowKind: Equatable {
    enum Kind { case message, service, date, accessory, spacer }
    var kind = Kind.accessory
    var outgoing = false
}

/// How the rows of the open chat change places, as the Mac's list does it: what happened is told from the rows before and after
/// (HistoryChangeClassifier), each happening has its motion (HistoryMotionPlanner), and the rows' layers are moved from where
/// they were seen to where they stand (ChatLoomHistoryRowMotion): 0.2 seconds on easeOut.
struct HistoryPlan: Equatable {
    /// Rows go from their old places to the new ones; rows with another height open or close.
    var slides = false, resizes = false
    /// New rows: from so far below, or faded in where they stand.
    var enter: [Int: CGFloat] = [:], fadeIn: Set<Int> = []
    var fadeOut: Set<Int> = [], reshaped: Set<Int> = []
    var isEmpty: Bool { !slides && !resizes && enter.isEmpty && fadeIn.isEmpty && fadeOut.isEmpty }

    /// A message of one's own starts this much below the composer's top (ChatHistoryChangeEvents.composerRise).
    static let composerRise: CGFloat = 48

    struct Row: Equatable { var key: Int, height: CGFloat, kind = HistoryRowKind() }

    /// `visible`: the keys on screen before; `follows`: the list stood at its end. Rows come oldest first.
    static func make(from old: [Row], to new: [Row], visible: Set<Int>, follows: Bool, composer: CGFloat, room: CGFloat) -> HistoryPlan {
        var plan = HistoryPlan()
        let before = Dictionary(old.map { ($0.key, $0) }, uniquingKeysWith: { $1 }), after = Dictionary(new.map { ($0.key, $0) }, uniquingKeysWith: { $1 })
        func isRow(_ row: Row) -> Bool { row.kind.kind != .spacer }
        let common = new.indices.filter { isRow(new[$0]) && before[new[$0].key] != nil }
        // Another chat, or another part of this one.
        guard let first = common.first, let last = common.last else { return plan }
        func content(_ index: Int) -> Bool { new[index].kind.kind != .date }
        let lastContent = common.last(where: content) ?? last, firstContent = common.first(where: content) ?? first
        var arrivals: [Row] = [], outgoing = false
        for (index, row) in new.enumerated() where isRow(row) && before[row.key] == nil {
            if row.kind.kind == .date {
                if index > firstContent { plan.fadeIn.insert(row.key) }
            } else if index > lastContent {
                arrivals.append(row)
                outgoing = outgoing || row.kind.outgoing
            } else if index > firstContent {
                plan.fadeIn.insert(row.key) // among the others
            }
            // Above the first: older messages, read in without motion.
        }
        if !arrivals.isEmpty {
            if follows {
                let way = min(room, arrivals.reduce(0) { $0 + $1.height } + (outgoing ? min(composer, composerRise) : 0))
                for row in arrivals { plan.enter[row.key] = way }
                plan.slides = true
            } else { for row in arrivals { plan.fadeIn.insert(row.key) } }
        }
        for row in old where isRow(row) && after[row.key] == nil && visible.contains(row.key) { plan.fadeOut.insert(row.key) }
        for row in new where isRow(row) {
            guard let was = before[row.key], abs(was.height - row.height) > 0.5, visible.contains(row.key) else { continue }
            plan.reshaped.insert(row.key)
            plan.resizes = true
        }
        if !plan.fadeIn.isEmpty || !plan.fadeOut.isEmpty || plan.resizes { plan.slides = true }
        // The composer or the panels over the chat take another height: the messages go along.
        if !plan.slides, old.filter({ !isRow($0) }) != new.filter({ !isRow($0) }) { plan.slides = true }
        return plan
    }
}

public final class HistoryMotion {
    static let duration = 0.2
    static let moveKey = "history.position", innerKey = "history.inner", clipKey = "history.clip"

    let view: LoomView
    private let history: ChatHistoryLibrary
    private var rows: [HistoryPlan.Row] = []
    private var records: [Int: Value] = [:]
    private var place: String?
    private var opened = 0.0
    private var keepMargin: CGFloat?
    private var keeps = 0
    /// Told what a publication does before the rows move: a flight or the dust may take some of them (the keys it returns are left alone).
    public var onPlan: ((_ removed: Set<Int>, _ arrived: [Int]) -> Set<Int>)?
    public var onMoved: (() -> Void)?

    /// Turns a deleted row's picture, seen at a place in the view, to dust; false: it fades (MessageDust).
    public var dust: ((LoomCALayer, CGRect) -> Bool)?
    /// The user deleted it, here (synchronouslyIsMessageDeletedInteractively).
    private func dissolves(_ key: Int) -> Bool {
        guard dust != nil, kinds[key]?.kind == .message, let chat = history.chatId else { return false }
        return history.names(of: key).contains { $0.hasPrefix("m") && Int64($0.dropFirst()).map { history.wasDeletedHere(chat, $0) } == true }
    }
    private var kinds: [Int: HistoryRowKind] = [:]

    /// A chat's first moments bring its rows in pieces: they stand at once.
    static let settling = 0.35

    public init(_ history: ChatHistoryLibrary, view: LoomView) {
        self.history = history
        self.view = view
        // The rows are moved here, what is in them by the document.
        view.suppressesRowMotion = true
    }

    /// Where a message's picture or video is drawn, in the view; nil: its row is not rendered.
    public func mediaRect(row key: Int, message: Int64) -> CGRect? {
        guard let target = target(key: key), let hit = history.hits(row: key).first(where: { $0.target.hasPrefix("media:") && $0.target.hasSuffix(":\(message)") }) else { return nil }
        return hit.rect.offsetBy(dx: target.frame.minX, dy: target.frame.minY)
    }
    public func height(of key: Int) -> CGFloat { rows.first { $0.key == key }?.height ?? 0 }
    /// Within 20 points of the newest message (ChatTextSendFlight.canLaunch).
    var isAtEnd: Bool { view.firstScroll().map { $0.contentSize.height - $0.frame.height - $0.scrollOffset.y < 20 } ?? true }

    /// Another chat's rows: the Mac opens a new list for it, whose texts stand there at once. This one stays, and the document
    /// would fade a text it has not shown before in, unless its row says that it comes by itself.
    static func standing(_ list: Value, known: Set<Int>, revision: Int) -> Value {
        .list((list.asList ?? []).map { value in
            guard case var .record(row) = value, row["ins"] != nil, let key = row["k"]?.asDouble, !known.contains(Int(key)) else { return value }
            row["ins"] = .num(Double(max(1, revision)))
            return .record(row)
        })
    }

    public func publish(_ list: Value) {
        let published = list.asList ?? []
        let next = published.compactMap { value -> HistoryPlan.Row? in
            guard case let .record(row) = value, let key = row["k"]?.asDouble else { return nil }
            return .init(key: Int(key), height: CGFloat(row["h"]?.asDouble ?? 0), kind: row["spacer"] == .bool(true) ? .init(kind: .spacer) : history.rowKinds[Int(key)] ?? .init())
        }
        let place = "\(history.chatId ?? 0) \(history.thread.map { "\($0.chatId) \($0.threadId) \($0.postId)" } ?? "") \(Int(history.width))"
        let now = ProcessInfo.processInfo.systemUptime
        if place != self.place { opened = now }
        let same = place == self.place && now - opened > Self.settling
        defer { (rows, self.place, records, kinds) = (next, place, history.presentations, history.rowKinds) }
        guard same, !rows.isEmpty, Motion.allowed, !Motion.isHeld, let root = view.layer, view.window != nil, !view.isHidden, view.bounds.height > 0 else { return land(same ? list : Self.standing(list, known: Set(rows.map(\.key)), revision: history.revision)) }

        let before = targets(root, presented: true)
        let visible = Set(before.filter { $0.value.frame.maxY > 0 && $0.value.frame.minY < view.bounds.height }.keys)
        let scroll = view.firstScroll()
        let follows = scroll.map { $0.contentSize.height - $0.frame.height - $0.scrollOffset.y <= 2 } ?? true
        var plan = HistoryPlan.make(from: rows, to: next, visible: visible, follows: follows, composer: history.bottomInset, room: view.bounds.height)
        let changed = Set(next.compactMap { row in visible.contains(row.key) && records[row.key] != nil && records[row.key] != history.presentations[row.key] ? row.key : nil })
        guard !plan.isEmpty || !changed.isEmpty else { return land(list) }
        let removed = plan.fadeOut
        let taken = onPlan?(removed, next.filter { plan.enter[$0.key] != nil }.map(\.key)) ?? []
        plan.fadeOut.subtract(taken)

        // Rows that leave the screen stay drawn while they move.
        let margins = view.renderMargins
        if margins.keep < view.bounds.height { keepMargin = keepMargin ?? margins.keep; view.renderMargins = (margins.create, view.bounds.height) }
        var ghosts: [LoomCALayer] = []
        for key in plan.fadeOut {
            guard let target = before[key], let ghost = Self.picture(target, root) else { continue }
            if target.frame.height < 300, dissolves(key), dust?(ghost, target.frame) == true { continue }
            ghosts.append(ghost)
        }
        var inner: [ObjectIdentifier: CGFloat] = [:]
        for key in plan.reshaped { for layer in before[key]?.layers ?? [] { Self.captureInner(layer, root, &inner) } }

        view.runtime.set("rows", .list(published.map { value in
            guard case var .record(row) = value, let key = row["k"]?.asDouble.map({ Int($0) }) else { return value }
            if plan.enter[key] != nil || plan.fadeIn.contains(key) { row["ins"] = .num(Double(history.revision)) }
            // ChatHistoryListLoomLibrary.drawnMorph
            if changed.contains(key) { row["upd"] = .record(["duration": .double(Self.duration), "curve": .string("easeOut")]) }
            return .record(row)
        }))
        var above: [(layer: LoomCALayer, keys: Set<String>)] = [], node = before.values.first?.layers.first?.superlayer
        while let layer = node, layer !== root { above.append((layer, Set(layer.animationKeys() ?? []))); node = layer.superlayer }
        view.updateNow()
        // A list that sticks to its end slides its whole content as well (Loom's ScrollLayer.addResidual), which a held one does
        // not (the Mac's, by ChatHistoryPositionBridge): the rows go the way here, once.
        for (layer, keys) in above { for key in layer.animationKeys() ?? [] where key.hasPrefix("loom.scroll.") && !keys.contains(key) { layer.removeAnimation(forKey: key) } }

        LoomCATransaction.begin()
        for (key, target) in targets(root, presented: false) {
            let was = before[key]
            if was == nil { target.layers.forEach(Self.settle) }
            if taken.contains(key) { continue }
            if let was, plan.slides {
                let reshaped = plan.reshaped.contains(key)
                for layer in target.layers {
                    guard let to = Self.frame(of: layer, false, root) else { continue }
                    let from = was.drawn[ObjectIdentifier(layer)]?.minY ?? was.frame.minY + to.minY - target.frame.minY
                    Self.move(layer, by: from - to.minY, root)
                    if reshaped {
                        Self.holdInner(layer, start: from, end: to.minY, inner, root)
                        Self.clip(layer, row: target.frame, from: was.frame.height, root)
                    }
                }
            } else if was == nil, plan.enter[key] != nil || plan.fadeIn.contains(key) {
                for layer in target.layers {
                    if let way = plan.enter[key] { Self.move(layer, by: way, root) }
                    Self.fade(layer, from: 0, to: layer.opacity)
                }
            } else if was == nil, plan.slides, let way = shift(before, root) {
                // It was outside the rendered part: it comes with its neighbours.
                for layer in target.layers { Self.move(layer, by: way, root) }
            }
        }
        for ghost in ghosts {
            root.addSublayer(ghost)
            ghost.opacity = 0
            Self.fade(ghost, from: 1, to: 0)
            Motion.after(Self.duration) { [weak ghost] in ghost?.removeFromSuperlayer() }
        }
        LoomCATransaction.commit()
        restoreMargin()
        onMoved?()
    }

    private func land(_ list: Value) {
        let structural = view.structuralAnimation
        view.structuralAnimation = 0
        view.runtime.set("rows", list)
        view.updateNow()
        view.structuralAnimation = structural
    }

    private func restoreMargin() {
        guard let keepMargin else { return }
        keeps += 1
        let turn = keeps
        Motion.after(Self.duration) { [weak self] in
            guard let self, turn == self.keeps else { return }
            self.view.renderMargins = (self.view.renderMargins.create, keepMargin)
            self.keepMargin = nil
        }
    }

    /// How far the rows on screen are from where they were: the nearest to the middle tells.
    private func shift(_ before: [Int: Target], _ root: LoomCALayer) -> CGFloat? {
        let after = targets(root, presented: false), middle = view.bounds.midY
        return after.compactMap { key, target in before[key].map { (abs(target.frame.midY - middle), $0.frame.minY - target.frame.minY) } }.min { $0.0 < $1.0 }?.1
    }

    /// A new row's parts are there with it: Loom fades every inserted layer in on its own, one in the other, and what is
    /// pictured of the row now (SendFlight) would be clear.
    static func settle(_ layer: LoomCALayer) {
        for key in ["appear", "appearOpacity"] where layer.animation(forKey: key) != nil { layer.removeAnimation(forKey: key) }
        layer.sublayers?.forEach(settle)
    }

    // MARK: - Layers

    struct Target {
        var layers: [LoomCALayer], frame: CGRect
        var drawn: [ObjectIdentifier: CGRect] = [:]
    }

    /// The rows that are rendered now, by key, in the view.
    func targets(_ root: LoomCALayer, presented: Bool) -> [Int: Target] {
        var result: [Int: Target] = [:]
        for row in view.runtime.lazyForEaches.first?.children ?? [] {
            guard let key = view.runtime.rowKey(of: row)?.asDouble, let target = target(row, root, presented: presented) else { continue }
            result[Int(key)] = target
        }
        return result
    }

    private func target(_ row: Element, _ root: LoomCALayer, presented: Bool) -> Target? {
        let layers = Self.layers(in: row, view)
        guard !layers.isEmpty else { return nil }
        var target = Target(layers: layers, frame: Self.place(of: row, view))
        for layer in layers { target.drawn[ObjectIdentifier(layer)] = Self.frame(of: layer, presented, root) }
        if presented, let moving = layers.first(where: { $0.animation(forKey: Self.moveKey) != nil }),
           let from = target.drawn[ObjectIdentifier(moving)], let to = Self.frame(of: moving, false, root) { target.frame.origin.y += from.minY - to.minY }
        return target
    }
    func target(key: Int, presented: Bool = false) -> Target? { view.layer.flatMap { targets($0, presented: presented)[key] } }

    /// Where a row stands: the row itself is a choice of documents and has no place, the first elements drawn in it do.
    public static func place(of row: Element, _ view: LoomView) -> CGRect {
        var place = CGRect.null
        func visit(_ element: Element) {
            if element.rendered { place = place.union(view.rect(of: element)) } else { element.children.forEach(visit) }
        }
        visit(row)
        return place.isNull ? view.rect(of: row) : place
    }

    /// The topmost layers of a row's elements: a row has none of its own.
    static func layers(in row: Element, _ view: LoomView) -> [LoomCALayer] {
        var layers: [LoomCALayer] = []
        func inside(_ layer: LoomCALayer, _ above: LoomCALayer) -> Bool {
            var node: LoomCALayer? = layer
            while let current = node { if current === above { return true }; node = current.superlayer }
            return false
        }
        func collect(_ element: Element, under cover: LoomCALayer?) {
            var cover = cover
            let native = element.kind == .media ? view.nativeView(for: element)?.layer : nil
            for layer in [element.renderObject as? LoomCALayer, native].compactMap({ $0 }) where element.rendered && layer.superlayer != nil && cover.map({ !inside(layer, $0) }) ?? true {
                layers.append(layer)
                cover = layer
            }
            for child in element.children { collect(child, under: cover) }
        }
        collect(row, under: nil)
        return layers
    }

    static func frame(of layer: LoomCALayer, _ presented: Bool, _ root: LoomCALayer) -> CGRect? {
        guard let above = layer.superlayer else { return nil }
        guard presented else { return root.convert(layer.frame, from: above) }
        // A presented copy knows no layers around it: the frame it shows, taken up through the real ones, and what those have moved by.
        var frame = root.convert(layer.presentation()?.frame ?? layer.frame, from: above), node: LoomCALayer? = above
        while let current = node, current !== root {
            defer { node = current.superlayer }
            guard current.animationKeys()?.isEmpty == false, let shown = current.presentation() else { continue }
            func add(_ way: CGPoint, in space: LoomCALayer?) {
                guard let space, way != .zero else { return }
                let zero = root.convert(CGPoint.zero, from: space), end = root.convert(way, from: space)
                frame = frame.offsetBy(dx: end.x - zero.x, dy: end.y - zero.y)
            }
            add(CGPoint(x: shown.position.x - current.position.x, y: shown.position.y - current.position.y), in: current.superlayer)
            add(CGPoint(x: current.bounds.minX - shown.bounds.minX, y: current.bounds.minY - shown.bounds.minY), in: current)
        }
        return frame
    }

    /// 1 or -1: whether a layer's y runs as the view's.
    private static func sign(_ root: LoomCALayer, _ layer: LoomCALayer) -> CGFloat {
        layer.convert(CGPoint(x: 0, y: 1), from: root).y >= layer.convert(CGPoint.zero, from: root).y ? 1 : -1
    }

    static func ease(_ animation: LoomCAAnimation, _ seconds: Double = duration) {
        animation.duration = seconds
        animation.timingFunction = LoomCAMediaTimingFunction(name: .easeOut)
        animation.isRemovedOnCompletion = true
    }

    static func move(_ layer: LoomCALayer, by delta: CGFloat, _ root: LoomCALayer, key: String = moveKey) {
        layer.removeAnimation(forKey: key)
        guard abs(delta) > 0.25, let above = layer.superlayer else { return }
        let animation = LoomCABasicAnimation(keyPath: "position.y")
        animation.fromValue = NSNumber(value: Double(delta * sign(root, above)))
        animation.toValue = NSNumber(value: 0)
        animation.isAdditive = true
        ease(animation)
        layer.add(animation, forKey: key)
    }

    static func fade(_ layer: LoomCALayer, from: Float, to: Float) {
        let animation = LoomCABasicAnimation(keyPath: "opacity")
        animation.fromValue = NSNumber(value: from)
        animation.toValue = NSNumber(value: to)
        ease(animation)
        layer.add(animation, forKey: "history.opacity")
    }

    /// A row as it is drawn now, in a layer of its own at the same place.
    static func picture(_ target: Target, _ root: LoomCALayer) -> LoomCALayer? {
        let rect = target.frame, scale = max(1, root.contentsScale)
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        let context = LoomCGContext(width: Int(rect.width * scale), height: Int(rect.height * scale))
        context.translateBy(x: 0, y: rect.height * scale)
        context.scaleBy(x: scale, y: -scale)
        for layer in target.layers {
            guard let frame = frame(of: layer, true, root), !layer.isHidden, layer.opacity > 0 else { continue }
            context.saveGState()
            context.translateBy(x: frame.minX - rect.minX, y: frame.minY - rect.minY)
            layer.render(in: context, presented: true)
            context.restoreGState()
        }
        let ghost = LoomCALayer()
        ghost.contents = context.makeImage()
        ghost.frame = rect
        ghost.zPosition = 1
        return ghost
    }

    // MARK: - A row that gets another height

    private static func captureInner(_ layer: LoomCALayer, _ root: LoomCALayer, _ result: inout [ObjectIdentifier: CGFloat], depth: Int = 0) {
        guard depth < 12 else { return }
        for child in layer.sublayers ?? [] {
            guard result.count < 480 else { return }
            if let frame = frame(of: child, true, root) { result[ObjectIdentifier(child)] = frame.minY }
            captureInner(child, root, &result, depth: depth + 1)
        }
    }

    private static func movesItself(_ layer: LoomCALayer) -> Bool {
        (layer.animationKeys() ?? []).contains { key in
            guard key != innerKey, key != moveKey, let path = (layer.animation(forKey: key) as? LoomCAPropertyAnimation)?.keyPath else { return false }
            return path.hasPrefix("position") || path.hasPrefix("transform") || path.hasPrefix("bounds")
        }
    }

    /// What is in the row goes on its own way from where it was seen, whatever way the row goes.
    private static func holdInner(_ layer: LoomCALayer, start: CGFloat, end: CGFloat, _ captured: [ObjectIdentifier: CGFloat], _ root: LoomCALayer, depth: Int = 0) {
        guard depth < 12 else { return }
        for child in layer.sublayers ?? [] {
            guard let target = frame(of: child, false, root) else { continue }
            let carried = start + target.minY - end
            var from = carried
            if let old = captured[ObjectIdentifier(child)] {
                if !movesItself(child) { move(child, by: abs(old - carried) > 0.5 ? old - carried : 0, root, key: innerKey) }
                from = old
            }
            holdInner(child, start: from, end: target.minY, captured, root, depth: depth + 1)
        }
    }

    /// The row opens or closes from its top: what is over its height is cut off meanwhile.
    private static func clip(_ layer: LoomCALayer, row: CGRect, from old: CGFloat, _ root: LoomCALayer) {
        let reused = layer.mask?.name == clipKey ? layer.mask : nil
        guard layer.mask == nil || reused != nil, abs(old - row.height) > 0.5 else { return }
        func region(_ height: CGFloat) -> CGRect { layer.convert(CGRect(x: row.minX - row.width, y: row.minY, width: row.width * 3, height: height), from: root) }
        let start = region(old), end = region(row.height), mask = reused ?? LoomCALayer()
        mask.name = clipKey
        mask.backgroundColor = LoomCGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        mask.frame = end
        layer.mask = mask
        for (path, from, to) in [("bounds.size.height", start.height, end.height), ("position.y", start.midY, end.midY)] {
            let animation = LoomCABasicAnimation(keyPath: path)
            animation.fromValue = NSNumber(value: Double(from))
            animation.toValue = NSNumber(value: Double(to))
            ease(animation)
            mask.add(animation, forKey: path)
        }
        Motion.after(duration) { [weak layer, weak mask] in if let mask, layer?.mask === mask { layer?.mask = nil } }
    }
}
