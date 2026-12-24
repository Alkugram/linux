import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// A sent text on its way from the field to its bubble (ChatTextSendFlight.swift): the bubble starts as the field and becomes
/// itself, across in 0.185 seconds on easeInEaseOut, up and in height on a spring that starts 0.07 seconds later; the field's
/// text fades into the message's, the time comes last. The Mac moves the row's own layers; here pictures of its parts fly over
/// the composer, and the row is drawn again when they have landed.
public final class SendFlight {
    static let horizontal = 0.185, delay = 0.07, stiffness: CGFloat = 272, damping: CGFloat = 33
    /// ChatVoiceSendFlightMotion.handOverTimeout: no row by then, no flight.
    static let patience = 1.0
    static let hiding = "flight.hidden"

    struct Source { let picture: PictureView, field: CGRect, text: CGPoint, chat: Int64 }
    private final class Flight {
        let view: LoomCoreView, key: Int, isMedia: Bool
        var row: CGRect
        init(view: LoomCoreView, key: Int, row: CGRect, isMedia: Bool = false) { self.view = view; self.key = key; self.row = row; self.isMedia = isMedia }
    }

    private let motion: HistoryMotion
    private let history: ChatHistoryLibrary
    private unowned let host: LoomCoreView
    private let composer: LoomView
    private var pending: Source?, landing: Int?
    private var turn = 0
    private var flights: [Flight] = []

    /// Pictures fly in `host`, over `composer`.
    public init(_ motion: HistoryMotion, history: ChatHistoryLibrary, in host: LoomCoreView, composer: LoomView) {
        self.motion = motion
        self.history = history
        self.host = host
        self.composer = composer
        motion.onPlan = { [weak self] _, arrived in self?.take(arrived) ?? [] }
        motion.onMoved = { [weak self] in self?.moved() }
    }

    public var isFlying: Bool { !flights.isEmpty }

    /// The text is about to leave the field `id`; `first`: the rectangle of its first line in the composer.
    public func launch(field id: String, first: CGRect?) {
        pending = nil
        guard Motion.allowed, host.window != nil, let chat = history.chatId, let first, motion.isAtEnd,
              let field = composer.textInputResponder(id: id) as? LoomPlatformView, let picture = PictureView(of: field),
              let glass = composer.element(id: "glass.text") else { return }
        picture.frame = host.convert(field.bounds, from: field)
        let line = host.convert(first, from: composer)
        pending = Source(picture: picture, field: host.convert(composer.rect(of: glass), from: composer), text: CGPoint(x: line.minX, y: line.midY), chat: chat)
        turn += 1
        let mine = turn
        Motion.after(Self.patience) { [weak self] in if let self, self.turn == mine { self.pending = nil } }
    }

    // MARK: - Stickers and GIFs

    /// A sticker or a GIF on its way from its cell in the panel to its place in the chat (ChatMediaSendFlight): the same ways as a text's, its size in 0.185 seconds.
    private struct Media { let picture: LoomCALayer, rect: CGRect, chat: Int64 }
    private var media: Media?

    /// The cell at a point of `host` was picked.
    public func launchMedia(at point: CGPoint) {
        media = nil
        guard Motion.allowed, let window = host.window, let chat = history.chatId, history.palette.bubbled, motion.isAtEnd else { return }
        // As the pointer's hit tests: past the catcher of dropped files.
        ShellView.pointerEvents += 1
        defer { ShellView.pointerEvents -= 1 }
        var node = window.contentView?.hitTest(host.convert(point, to: nil))
        while let current = node, !(current is LoomView) { node = current.superview }
        guard let view = node as? LoomView, let root = view.layer else { return }
        let place = view.convert(point, from: host)
        var found: Element?
        func visit(_ element: Element) {
            if element.kind == .media, element.rendered, view.rect(of: element).contains(place) { found = element }
            for child in element.children { visit(child) }
        }
        visit(view.runtime.root)
        guard let found, let layer = view.nativeView(for: found)?.layer ?? found.renderObject as? LoomCALayer,
              let picture = HistoryMotion.picture(.init(layers: [layer], frame: view.rect(of: found)), root) else { return }
        media = Media(picture: picture, rect: host.convert(view.rect(of: found), from: view), chat: chat)
        turn += 1
        let mine = turn
        Motion.after(Self.patience) { [weak self] in if let self, self.turn == mine { self.media = nil } }
    }

    // MARK: - Voice messages

    /// ChatVoiceSendFlight.swift:9: the record button becomes the play button of the message, 0.3 seconds, across and up on curves of their own.
    static let voiceSeconds = 0.3, voiceFade = 0.06
    static let voiceAcross = LoomCAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
    static let voiceUp = LoomCAMediaTimingFunction(controlPoints: 0.1992, 0.0106, 0.2792, 0.9103)
    /// ChatInputRecordingFloatingLayout: the circle inside the record button's waves.
    static let voiceCentre: CGFloat = 60, voiceReach: CGFloat = 134
    private struct Voice { let view: PictureHost, chat: Int64 }
    private var voice: Voice?

    /// A recording is about to be sent: the button at `centre` of the overlay waits there for its row, a second at most.
    public func launchVoice(from overlay: LoomView, centre: CGPoint) {
        dropVoice()
        guard Motion.allowed, let window = host.window, overlay.window === window, let chat = history.chatId, motion.isAtEnd, let layer = overlay.layer else { return }
        let side = Self.voiceReach, scale = max(1, window.backingScaleFactor)
        let place = CGRect(x: centre.x - side / 2, y: centre.y - side / 2, width: side, height: side)
        let context = LoomCGContext(width: Int(side * scale), height: Int(side * scale))
        context.translateBy(x: 0, y: side * scale)
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -place.minX, y: -place.minY)
        layer.render(in: context, presented: true)
        let view = PictureHost(frame: host.convert(place, from: overlay))
        view.wantsLayer = true
        view.layer?.contents = context.makeImage()
        host.addSubview(view)
        voice = Voice(view: view, chat: chat)
        Motion.after(Self.patience) { [weak self, weak view] in if let self, let view, self.voice?.view === view { self.dropVoice(); LoomTransaction.flush() } }
    }

    /// No row came: the button shrinks away (ChatVoiceSendFlight.cancel).
    private func dropVoice() {
        guard let voice else { return }
        self.voice = nil
        guard let layer = voice.view.layer else { return voice.view.removeFromSuperview() }
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        layer.opacity = 0
        voiceMotion(layer, "transform.scale", from: 1, to: 0.1, additive: false, LoomCAMediaTimingFunction(name: .easeOut), 0.3)
        voiceMotion(layer, "opacity", from: 1, to: 0, additive: false, LoomCAMediaTimingFunction(name: .easeOut), 0.18)
        LoomCATransaction.commit()
        Motion.after(0.3) { voice.view.removeFromSuperview() }
    }

    /// The round button of a voice message's row: the first 40-point circle in it.
    private func playButton(_ key: Int) -> (layers: [LoomCALayer], rect: CGRect)? {
        let view = motion.view
        func find(_ element: Element) -> Element? {
            let rect = view.rect(of: element)
            if element.rendered, abs(rect.width - 40) < 1, abs(rect.height - 40) < 1, !HistoryMotion.layers(in: element, view).isEmpty { return element }
            for child in element.children { if let found = find(child) { return found } }
            return nil
        }
        for row in view.runtime.lazyForEaches.first?.children ?? [] where view.runtime.rowKey(of: row)?.asDouble == Double(key) {
            return find(row).map { (HistoryMotion.layers(in: $0, view), view.rect(of: $0)) }
        }
        return nil
    }

    private func start(_ voice: Voice, _ key: Int) {
        guard let root = motion.view.layer, let button = playButton(key), motion.view.bounds.contains(CGPoint(x: button.rect.midX, y: button.rect.midY)),
              let picture = HistoryMotion.picture(.init(layers: button.layers, frame: button.rect), root), let blob = voice.view.layer else { return dropVoice() }
        self.voice = nil
        let to = host.convert(button.rect, from: motion.view), view = PictureHost(frame: to)
        view.wantsLayer = true
        picture.frame = CGRect(origin: .zero, size: to.size)
        guard let layer = view.layer else { return voice.view.removeFromSuperview() }
        layer.addSublayer(picture)
        host.addSubview(view)
        let from = CGPoint(x: voice.view.frame.midX, y: voice.view.frame.midY)
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        let sizes: [(LoomCALayer, CGFloat, CGFloat)] = [(layer, Self.voiceCentre / to.width, 1), (blob, 1, to.width / Self.voiceCentre)]
        for (layer, start, end) in sizes {
            let back: CGFloat = layer === blob ? 0 : 1
            // The button comes from the blob, the blob goes to the button.
            voiceMotion(layer, "position.x", from: (from.x - to.midX) * back, to: (to.midX - from.x) * (1 - back), additive: true, Self.voiceAcross, Self.voiceSeconds)
            voiceMotion(layer, "position.y", from: (from.y - to.midY) * back, to: (to.midY - from.y) * (1 - back), additive: true, Self.voiceUp, Self.voiceSeconds)
            voiceMotion(layer, "transform.scale", from: start, to: end, additive: false, Self.voiceUp, Self.voiceSeconds)
        }
        let ease = LoomCAMediaTimingFunction(name: .easeInEaseOut)
        voiceMotion(layer, "opacity", from: 0, to: 1, additive: false, ease, Self.voiceFade)
        blob.opacity = 0
        voiceMotion(blob, "opacity", from: 1, to: 0, additive: false, ease, Self.voiceFade)
        LoomCATransaction.commit()
        hide(button.layers)
        Motion.after(Self.voiceSeconds) { [weak self] in
            view.removeFromSuperview()
            voice.view.removeFromSuperview()
            for layer in self?.playButton(key)?.layers ?? [] { layer.removeAnimation(forKey: Self.hiding) }
            for layer in button.layers { layer.removeAnimation(forKey: Self.hiding) }
            LoomTransaction.flush()
        }
    }

    private func voiceMotion(_ layer: LoomCALayer, _ path: String, from: CGFloat, to: CGFloat, additive: Bool, _ curve: LoomCAMediaTimingFunction, _ seconds: Double) {
        let animation = LoomCABasicAnimation(keyPath: path)
        animation.fromValue = NSNumber(value: Double(from))
        animation.toValue = NSNumber(value: Double(to))
        animation.duration = seconds
        animation.timingFunction = curve
        animation.isAdditive = additive
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: "flight." + path)
    }

    private func mediaPlace(_ key: Int) -> CGRect? {
        guard let row = motion.target(key: key)?.frame,
              let rect = history.pictureFrame(row: key) ?? history.hits(row: key).first(where: { $0.target.hasPrefix("media:") })?.rect else { return nil }
        return rect.offsetBy(dx: row.minX, dy: row.minY)
    }

    private func start(_ source: Media, _ key: Int) {
        guard let target = motion.target(key: key), let there = mediaPlace(key), there.width > 1, there.height > 1 else { return }
        let to = host.convert(there, from: motion.view), view = PictureHost(frame: to)
        view.wantsLayer = true
        source.picture.frame = CGRect(origin: .zero, size: to.size)
        source.picture.opacity = 1
        guard let layer = view.layer else { return }
        layer.addSublayer(source.picture)
        host.addSubview(view)
        LoomCATransaction.begin()
        across(layer, "position.x", from: source.rect.midX - to.midX, to: 0)
        up(layer, "position.y", from: source.rect.midY - to.midY, to: 0)
        across(layer, "transform.scale.x", from: source.rect.width / to.width, to: 1, additive: false)
        across(layer, "transform.scale.y", from: source.rect.height / to.height, to: 1, additive: false)
        LoomCATransaction.commit()
        let flight = Flight(view: view, key: key, row: view.frame, isMedia: true)
        flights.append(flight)
        hide(target.layers)
        Motion.after(Self.delay + Self.spring("position").settlingDuration) { [weak self, weak flight] in
            guard let self, let flight else { return }
            self.finish(flight)
            LoomTransaction.flush()
        }
    }

    private func take(_ arrived: [Int]) -> Set<Int> {
        if let voice, voice.chat == history.chatId {
            landing = arrived.last { history.rowKinds[$0]?.outgoing == true }
            return []
        }
        if let media, media.chat == history.chatId, let key = arrived.last(where: { history.rowKinds[$0]?.outgoing == true }) { landing = key; return [key] }
        landing = nil
        guard let pending, pending.chat == history.chatId,
              let key = arrived.last(where: { history.rowKinds[$0]?.outgoing == true }),
              case let .record(row)? = history.presentations[key], row["direct"]?.isTruthy == true, row["list"]?.isTruthy != true, row["hb"]?.isTruthy != true
        else { return [] }
        landing = key
        return [key]
    }

    private func moved() {
        for flight in flights { follow(flight) }
        if let key = landing, let source = voice { landing = nil; start(source, key) }
        if let key = landing, let source = media { landing = nil; media = nil; start(source, key) }
        if let key = landing, let source = pending { landing = nil; pending = nil; start(source, key) }
    }

    private func number(_ row: LoomRecord, _ name: String) -> CGFloat { CGFloat(row[name]?.asDouble ?? 0) }

    private func start(_ source: Source, _ key: Int) {
        guard let root = motion.view.layer, let target = motion.target(key: key), case let .record(row)? = history.presentations[key] else { return }
        // The row's own places are those of its record.
        let place = target.frame, x = place.minX, y = place.minY
        let bubbleRect = CGRect(x: x + number(row, "x"), y: y + number(row, "y"), width: number(row, "w"), height: number(row, "h"))
        let visible = motion.view.bounds
        guard bubbleRect.width > 1, bubbleRect.height > 1, visible.contains(bubbleRect) else { return }
        let stampAt = CGPoint(x: x + number(row, "dx") - 2, y: y + number(row, "dy") - 3)
        var bubble: LoomCALayer?, stamp: [LoomCALayer] = [], body: [LoomCALayer] = []
        // The row's own layers only hold the bubble and what is in it.
        func pieces(_ layers: [LoomCALayer]) -> [LoomCALayer] {
            layers.flatMap { layer -> [LoomCALayer] in
                guard let frame = HistoryMotion.frame(of: layer, false, root), !layer.isHidden else { return [] }
                return frame.width >= place.width - 1 && frame.height >= place.height - 1 && layer.sublayers?.isEmpty == false ? pieces(layer.sublayers ?? []) : [layer]
            }
        }
        for layer in pieces(target.layers) {
            guard let frame = HistoryMotion.frame(of: layer, false, root) else { continue }
            if bubble == nil, abs(frame.width - bubbleRect.width) < 1.5, abs(frame.height - bubbleRect.height) < 1.5 { bubble = layer }
            else if frame.minX >= stampAt.x, frame.minY >= stampAt.y, frame.maxX <= bubbleRect.maxX + 1 { stamp.append(layer) }
            else { body.append(layer) }
        }
        guard let bubble else { return }
        for flight in flights where flight.key == key { finish(flight) }

        let view = PictureHost(frame: host.convert(place, from: motion.view))
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        layer.masksToBounds = false
        host.addSubview(view)
        func picture(_ layers: [LoomCALayer], _ rect: CGRect) -> LoomCALayer? {
            HistoryMotion.picture(.init(layers: layers, frame: rect), root).map { made in
                made.frame = view.convert(rect, from: motion.view)
                layer.addSublayer(made)
                return made
            }
        }
        let to = view.convert(bubbleRect, from: motion.view), field = view.convert(source.field, from: host)
        let offset = CGPoint(x: field.minX - to.minX, y: field.maxY - to.maxY)
        let from = CGRect(x: to.minX, y: to.maxY - field.height, width: field.width, height: field.height)
        let first = CGPoint(x: x + number(row, "tx"), y: y + number(row, "ty") + Self.lineHeight(row["text"]) / 2)
        let line = view.convert(first, from: motion.view), typed = view.convert(source.text, from: host)
        let text = CGPoint(x: typed.x - offset.x - line.x, y: typed.y - offset.y - line.y)

        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        // The whole goes from the field to its place, cut to the bubble as it grows.
        let mask = LoomCALayer()
        mask.backgroundColor = LoomCGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        mask.frame = to
        layer.mask = mask
        frame(mask, from: from, to: to)
        across(layer, "position.x", from: offset.x, to: 0)
        up(layer, "position.y", from: offset.y, to: 0)

        if let made = picture([bubble], bubbleRect) {
            if let insets = row["slice"]?.asString?.split(separator: " ").compactMap({ Double($0) }), insets.count == 4 {
                let w = bubbleRect.width, h = bubbleRect.height
                let left = min(insets[1], w / 2 - 0.5), right = min(insets[3], w / 2 - 0.5), top = min(insets[0], h / 2 - 0.5), bottom = min(insets[2], h / 2 - 0.5)
                made.contentsScale = max(1, root.contentsScale)
                made.contentsCenter = CGRect(x: left / w, y: top / h, width: (w - left - right) / w, height: (h - top - bottom) / h)
            }
            frame(made, from: from, to: to)
            fade(made, from: 0, to: 1, 0.1)
        }
        let words = source.picture
        if let picture = words.layer?.contents {
            let old = LoomCALayer()
            old.contents = picture
            old.frame = view.convert(words.frame, from: host).offsetBy(dx: -offset.x, dy: -offset.y)
            old.opacity = 0
            layer.addSublayer(old)
            across(old, "position.x", from: 0, to: -text.x, stays: true)
            up(old, "position.y", from: 0, to: -text.y, stays: true)
            fade(old, from: 1, to: 0, 0.1)
        }
        if let made = picture(body, place) {
            across(made, "position.x", from: text.x, to: 0)
            up(made, "position.y", from: text.y, to: 0)
            fade(made, from: 0, to: 1, 0.08)
        }
        if !stamp.isEmpty, let made = picture(stamp, place) {
            across(made, "position.x", from: field.width - to.width, to: 0)
            fade(made, from: 0, to: 1, 0.25)
        }
        LoomCATransaction.commit()

        let flight = Flight(view: view, key: key, row: view.frame)
        flights.append(flight)
        hide(target.layers)
        Motion.after(Self.delay + Self.spring("position").settlingDuration) { [weak self, weak flight] in
            guard let self, let flight else { return }
            self.finish(flight)
            LoomTransaction.flush()
        }
    }

    /// The row has been drawn anew or stands elsewhere: what flies goes there, and it stays unseen.
    private func follow(_ flight: Flight) {
        guard let target = motion.target(key: flight.key), let place = flight.isMedia ? mediaPlace(flight.key) : target.frame, place.size == flight.row.size else { return finish(flight) }
        hide(target.layers)
        let next = host.convert(place, from: motion.view), before = flight.view.frame
        guard next != before, let layer = flight.view.layer else { return }
        for row in target.layers { row.removeAnimation(forKey: HistoryMotion.moveKey) }
        flight.view.frame = next
        let spring = Self.spring("position.y")
        spring.fromValue = NSNumber(value: Double(before.minY - next.minY))
        spring.toValue = NSNumber(value: 0)
        spring.isAdditive = true
        spring.duration = spring.settlingDuration
        turn += 1
        layer.add(spring, forKey: "flight.follow\(turn)")
    }

    private func finish(_ flight: Flight) {
        guard let index = flights.firstIndex(where: { $0 === flight }) else { return }
        flights.remove(at: index)
        flight.view.removeFromSuperview()
        for layer in motion.target(key: flight.key)?.layers ?? [] { layer.removeAnimation(forKey: Self.hiding) }
    }
    /// Another chat, another size of the window: nothing flies on.
    public func finishAll() { pending = nil; media = nil; voice?.view.removeFromSuperview(); voice = nil; for flight in flights { finish(flight) } }

    private func hide(_ layers: [LoomCALayer]) {
        for layer in layers where layer.animation(forKey: Self.hiding) == nil {
            layer.removeAnimation(forKey: "history.opacity")
            let nothing = LoomCABasicAnimation(keyPath: "opacity")
            nothing.fromValue = NSNumber(value: 0)
            nothing.toValue = NSNumber(value: 0)
            nothing.duration = 5
            layer.add(nothing, forKey: Self.hiding)
        }
    }

    // MARK: - Motions

    private static func spring(_ path: String) -> LoomCASpringAnimation {
        let spring = LoomCASpringAnimation(keyPath: path)
        spring.mass = 1
        spring.stiffness = stiffness
        spring.damping = damping
        spring.initialVelocity = 0
        return spring
    }

    private func across(_ layer: LoomCALayer, _ path: String, from: CGFloat, to: CGFloat, additive: Bool = true, stays: Bool = false) {
        let animation = LoomCABasicAnimation(keyPath: path)
        animation.fromValue = NSNumber(value: Double(from))
        animation.toValue = NSNumber(value: Double(to))
        animation.duration = Self.horizontal
        animation.timingFunction = LoomCAMediaTimingFunction(name: .easeInEaseOut)
        animation.isAdditive = additive
        if stays { animation.fillMode = .forwards; animation.isRemovedOnCompletion = false }
        layer.add(animation, forKey: "flight." + path)
    }

    private func up(_ layer: LoomCALayer, _ path: String, from: CGFloat, to: CGFloat, additive: Bool = true, stays: Bool = false) {
        let spring = Self.spring(path)
        spring.fromValue = NSNumber(value: Double(from))
        spring.toValue = NSNumber(value: Double(to))
        spring.duration = spring.settlingDuration
        spring.beginTime = layer.convertTime(LoomCACurrentMediaTime(), from: nil) + Self.delay
        spring.fillMode = .both
        spring.isAdditive = additive
        if stays { spring.isRemovedOnCompletion = false }
        layer.add(spring, forKey: "flight." + path)
    }

    private func frame(_ layer: LoomCALayer, from: CGRect, to: CGRect) {
        across(layer, "position.x", from: from.midX, to: to.midX, additive: false)
        up(layer, "position.y", from: from.midY, to: to.midY, additive: false)
        across(layer, "bounds.size.width", from: from.width, to: to.width, additive: false)
        up(layer, "bounds.size.height", from: from.height, to: to.height, additive: false)
    }

    private func fade(_ layer: LoomCALayer, from: Float, to: Float, _ seconds: Double) {
        let animation = LoomCABasicAnimation(keyPath: "opacity")
        animation.fromValue = NSNumber(value: from)
        animation.toValue = NSNumber(value: to)
        animation.duration = seconds
        animation.timingFunction = LoomCAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(animation, forKey: "flight.opacity")
    }

    /// The height of the first line of spans: the field's and the bubble's lines have their letters in the middle.
    static func lineHeight(_ spans: Value?) -> CGFloat {
        guard case let .record(first)? = spans?.asList?.first else { return 17 }
        return CGFloat(first["lh"]?.asDouble ?? 17)
    }
}

/// What flies is not there for the pointer.
final class PictureHost: LoomCoreView {
    override func hitTest(_ point: CGPoint) -> LoomCoreView? { nil }
}
