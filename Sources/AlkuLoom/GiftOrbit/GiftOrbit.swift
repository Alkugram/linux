import AlkuTheme
import CAlkuOrbit
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The collectibles that circle a profile's photo (the Mac's SpawnGiftsView): `ProfileOrbit` says where each is, `back` holds
/// those behind the photo and `front`, over the page, those before it. They can be taken, thrown and spun with the pointer;
/// a click opens one. Nothing runs while there is nothing to see or nothing moves.
///
/// Points are the header's (the photo's middle at 82), `offset` is how far the page is scrolled.
public final class GiftOrbit {
    static let most = 12
    weak var library: ProfileLibrary?
    /// Gives the frames: they stop when the page cannot be seen.
    private let page: LoomView
    let back = LoomCoreView(frame: .zero)
    let front = Front()
    /// The light the drops throw on the photo's edge.
    let rim = LoomCoreView(frame: .zero)
    /// The photo grows with the beat.
    var onBeat: ((CGFloat) -> Void)?
    /// The night the music makes of a coloured page: how dark, the pulse, seven numbers a drop (page points).
    var onNight: ((_ night: CGFloat, _ pulse: ProfileOrbitPulse, _ lights: [Float]) -> Void)?
    /// The song the profile's owner plays here.
    public var song: ((_ user: Int64) -> SoundPlayer?)?

    private let orbit = ProfileOrbit(ids: [], keepsHeldGiftCentered: true)
    private let music = ProfileGiftMusic()
    private var drops: [String: GiftDrop] = [:]
    private var pointer: ProfileGiftDrag?
    private var stopFrames: (() -> Void)?
    /// They wait for a worn gift's entrance.
    private var waits = false

    var avatarFrame = CGRect.zero
    var offset: CGFloat = 0
    /// How far the gifts went into the photo: 0 they circle, 1 they are gone.
    private(set) var fraction: CGFloat = 1
    var isColored = false

    /// Takes the pointer where a gift or the rings can be taken; the page has everything else.
    final class Front: LoomCoreView {
        weak var owner: GiftOrbit?
        override func hitTest(_ point: CGPoint) -> LoomCoreView? {
            guard !isHiddenOrHasHiddenAncestor, let owner, owner.takes(convert(point, from: superview)) else { return nil }
            return self
        }
        override func mouseDownCanMoveWindow(at point: CGPoint) -> Bool { false }
        override func mouseDown(with event: LoomInputEvent) { owner?.press(convert(event.locationInWindow, from: nil), event) }
        override func mouseDragged(with event: LoomInputEvent) { owner?.drag(convert(event.locationInWindow, from: nil), event) }
        override func mouseUp(with event: LoomInputEvent) { owner?.release(convert(event.locationInWindow, from: nil), event) }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); owner?.refresh() }
        override func viewDidHide() { super.viewDidHide(); owner?.refresh() }
        override func viewDidUnhide() { super.viewDidUnhide(); owner?.refresh() }
    }

    init(page: LoomView) {
        self.page = page
        front.owner = self
        front.clipsToBounds = true
    }

    deinit { stopFrames?() }

    private var scale: CGFloat { min(1, max(0.25, (front.bounds.width - 16) / 408)) }
    /// The page as the header sees it.
    private var area: CGRect { front.bounds.offsetBy(dx: 0, dy: offset) }

    private var isShown: Bool {
        front.window != nil && !front.isHiddenOrHasHiddenAncestor && fraction < 1 && !waits && !avatarFrame.isEmpty && !front.bounds.isEmpty && library?.isOpen == true
    }
    private var canInteract: Bool { isShown && fraction < 0.05 && drops.values.contains { $0.layer.opacity > 0.3 } }
    /// The gifts are drawn frame by frame (for the tests).
    var isRunning: Bool { stopFrames != nil }

    // MARK: - Gifts

    static func key(_ received: TDObject) -> String {
        let gift = received.object("gift")?.object("gift")
        return gift?.string("name") ?? String(gift?.int("id") ?? 0)
    }

    func set(_ gifts: [TDObject]) {
        guard let library, let file = library.stickerFile else { return }
        var ids: [String] = []
        for received in gifts.prefix(Self.most) {
            let id = Self.key(received)
            guard !ids.contains(id) else { continue }
            if let drop = drops[id] { drop.received = received } else {
                let pixels = front.layer?.contentsScale ?? 1
                guard let drop = GiftDrop(received: received, id: id, scale: max(1, pixels), file: file, changed: { [weak self] in self?.pictureChanged() }) else { continue }
                back.layer?.addSublayer(drop.layer)
                drops[id] = drop
            }
            ids.append(id)
        }
        orbit.setIds(ids)
        if !orbit.hasTouch { pointer = nil }
        if !isShown { drop(Set(drops.keys).subtracting(ids)) }
        refresh()
    }

    /// Another profile: its gifts come in anew.
    func reset() {
        orbit.cancelTouch()
        pointer = nil
        orbit.setIds([])
        // What is still leaving goes at once.
        orbit.restore({ var state = orbit.snapshot(); state.satellites = []; return state }())
        drop(Set(drops.keys))
        music.reset()
        waits = false
        fraction = 1
        refresh()
    }

    private func drop(_ ids: Set<String>) {
        for id in ids { drops.removeValue(forKey: id)?.layer.removeFromSuperlayer() }
    }

    /// The Mac shows a worn gift's profile with a small entrance: the gifts come out of the photo.
    func enter() {
        waits = true
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.waits else { return }
            self.waits = false
            self.refresh()
            guard !self.orbit.reduceMotion else { return }
            for drop in self.drops.values {
                let from = LoomBasicAnimation(keyPath: "position")
                from.fromValue = self.place(CGPoint(x: self.avatarFrame.midX, y: self.avatarFrame.midY), in: drop.layer.superlayer === self.front.layer)
                from.toValue = drop.layer.position
                from.duration = 0.3
                from.timingFunction = LoomMediaTimingFunction(name: .easeOut)
                drop.layer.add(from, forKey: "position")
            }
            LoomTransaction.flush()
        }
    }

    /// The middle of the gift nearest to the eye, in the window (checks drive the pointer there).
    public var frontGift: CGPoint? {
        drops.values.filter { $0.layer.superlayer === front.layer && $0.layer.opacity > 0.3 }.max { $0.layer.zPosition < $1.layer.zPosition }.map { front.convert($0.layer.position, to: nil) }
    }

    // MARK: - The pointer

    private func orbitPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - avatarFrame.midX) / scale, y: (point.y - avatarFrame.midY) / scale)
    }

    /// Where on the orbits a press at a header point takes a drop drawn in front of the page or behind the photo.
    private func grabPoint(at point: CGPoint, inFront: Bool) -> CGPoint? {
        let overAvatar = hypot(point.x - avatarFrame.midX, point.y - avatarFrame.midY) < avatarFrame.width / 2
        let host = inFront ? front.layer : back.layer, target = place(point, in: inFront)
        let hit = drops.values.filter { drop in
            drop.layer.superlayer === host && drop.layer.opacity > 0.3 && (!overAvatar || drop.layer.zPosition > 0)
                && hypot(target.x - drop.layer.position.x, target.y - drop.layer.position.y) < drop.radius * 2 * 0.55
        }.max { $0.layer.zPosition < $1.layer.zPosition }
        guard let hit else { return nil }
        let on = CGPoint(x: hit.orbitPosition.x + (target.x - hit.layer.position.x) / scale, y: hit.orbitPosition.y + (target.y - hit.layer.position.y) / scale)
        if orbit.hitTest(on) == hit.id { return on }
        return orbit.hitTest(hit.orbitPosition) == hit.id ? hit.orbitPosition : nil
    }

    /// `point` is on the page.
    func takes(_ point: CGPoint) -> Bool {
        guard front.bounds.contains(point), canInteract else { return false }
        if orbit.hasTouch { return true }
        let local = CGPoint(x: point.x, y: point.y + offset)
        if grabPoint(at: local, inFront: true) != nil || grabPoint(at: local, inFront: false) != nil { return true }
        // Beside the photo the rings are taken.
        return CGRect(x: avatarFrame.midX - 204 * scale, y: 0, width: 408 * scale, height: avatarFrame.maxY).contains(local) && !avatarFrame.contains(local)
    }

    private func press(_ point: CGPoint, _ event: LoomInputEvent) {
        guard canInteract, !event.modifierFlags.contains(.control) else { return }
        let local = CGPoint(x: point.x, y: point.y + offset)
        pointer = ProfileGiftDrag(at: orbitPoint(local), time: event.timestamp)
        let target = grabPoint(at: local, inFront: true) ?? grabPoint(at: local, inFront: false) ?? CGPoint(x: orbit.bounds.maxX + 200, y: orbit.bounds.minY)
        _ = orbit.drag(translation: .zero, from: target, now: MediaClock.now())
        refresh()
    }

    private func drag(_ page: CGPoint, _ event: LoomInputEvent) {
        guard canInteract, var pointer else { return }
        let point = orbitPoint(CGPoint(x: page.x, y: page.y + offset))
        let translation = CGSize(width: point.x - pointer.start.x, height: point.y - pointer.start.y)
        _ = pointer.record(point, at: event.timestamp)
        pointer.dragged = pointer.dragged || hypot(translation.width, translation.height) >= 8
        self.pointer = pointer
        _ = orbit.drag(translation: translation, from: pointer.start, now: MediaClock.now())
        refresh()
    }

    private func release(_ page: CGPoint, _ event: LoomInputEvent) {
        guard var pointer else { return }
        self.pointer = nil
        let point = orbitPoint(CGPoint(x: page.x, y: page.y + offset))
        let translation = CGSize(width: point.x - pointer.start.x, height: point.y - pointer.start.y)
        let velocity = pointer.record(point, at: event.timestamp)
        let outcome = orbit.release(translation: translation, velocity: velocity, now: MediaClock.now(), wasDragged: pointer.dragged)
        refresh()
        if !pointer.dragged, front.bounds.contains(page), case let .tapped(id)? = outcome, let drop = drops[id], let library, let owner = library.userId ?? library.mediaChatId {
            library.onOpenGift?(drop.received, owner)
        }
    }

    // MARK: - Frames

    func update(fraction: CGFloat) {
        self.fraction = min(1, max(0, fraction))
        refresh()
    }

    func refresh() {
        orbit.reduceMotion = PlatformAccessibilitySettings.reduceMotion
        let cruise = orbit.reduceMotion ? 0 : 0.35
        if orbit.cruise != cruise { orbit.cruise = cruise }
        updateMusic()
        if !isShown || fraction >= 0.05 {
            if orbit.hasTouch { orbit.cancelTouch() }
            pointer = nil
        }
        render(dt: 0)
        setRunning(isShown && orbit.isMoving)
    }

    private func setRunning(_ on: Bool) {
        if on, stopFrames == nil {
            stopFrames = page.loomFrames(maxFps: 0) { [weak self] dt in
                guard let self else { return }
                self.updateMusic()
                self.render(dt: dt)
                if !self.isShown || !self.orbit.isMoving { self.setRunning(false) }
            }
        } else if !on, let stop = stopFrames {
            stopFrames = nil
            stop()
        }
    }

    private func updateMusic() {
        guard isShown, !drops.isEmpty, !orbit.reduceMotion, let user = library?.userId else {
            if music.player != nil || music.club != 0 { music.reset() }
            return
        }
        // Between two songs, and when it stops, the lights go down by themselves.
        music.setPlayer(song?(user))
    }

    /// A drop's picture is ready: put on the screen by the next frame, or now when none is coming.
    private func pictureChanged() { if stopFrames == nil { refreshSoon() } }
    private var soon = false
    private func refreshSoon() {
        guard !soon else { return }
        soon = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.soon = false
            self.render(dt: 0)
            LoomTransaction.flush()
        }
    }

    /// A header point in one of the two views.
    private func place(_ point: CGPoint, in inFront: Bool) -> CGPoint { inFront ? CGPoint(x: point.x, y: point.y - offset) : point }

    /// Not above the page's top, eased over 8 points.
    static func displayed(_ position: CGPoint, top: CGFloat, height: CGFloat, clearance: CGFloat) -> CGPoint {
        let minimum = top + min(clearance, height / 2), rolloff: CGFloat = 8
        let overlap = max(0, rolloff - abs(position.y - minimum))
        return CGPoint(x: position.x, y: max(position.y, minimum) + overlap * overlap / (4 * rolloff))
    }

    private var wasShown = false
    private func render(dt: Double) {
        LoomTransaction.begin()
        LoomTransaction.setDisableActions(true)
        defer { LoomTransaction.commit() }
        guard isShown else {
            guard wasShown else { return }
            wasShown = false
            for drop in drops.values { drop.hide() }
            rim.isHidden = true
            onBeat?(1)
            onNight?(0, .silence, [])
            return
        }
        wasShown = true
        let scale = scale, area = area, origin = orbitPoint(area.origin), now = MediaClock.now()
        orbit.bounds = CGRect(x: origin.x, y: origin.y, width: area.width / scale, height: area.height / scale)
        orbit.center = .zero
        orbit.avatarRadius = avatarFrame.width / (2 * scale)
        let pulse = music.step(dt: dt, now: now)
        let fade = max(0, min(1, 2 * (1 - fraction)))
        let groove = min(max(CGFloat(music.club), 0), 1) * fade * fade * (3 - 2 * fade), night = isColored ? groove : 0
        onBeat?(1 + 0.05 * CGFloat(pulse.ripple(delay: 0)) * groove)
        var orbitPulse = pulse
        orbitPulse.on *= Double(groove)
        let moments = orbit.step(dt: dt, now: now, pulse: orbitPulse)
        let pixels = max(1, front.layer?.contentsScale ?? 1), dances = groove > 0.01
        let rimFrame = avatarFrame.insetBy(dx: -7, dy: -7)
        var lights: [Float] = [], club: [Float] = []
        for var moment in moments {
            guard let drop = drops[moment.id] else { continue }
            let distance = hypot(moment.position.x, moment.position.y) * scale
            let delay = max(0, min(0.5, (distance - avatarFrame.width / 2) / 144))
            let suck = fraction == 0 ? 0 : CGFloat(ProfileLibrary.patternScale(Double(min(1, fraction * 1.33)), Double(delay)))
            let visible = 1 - suck, radius = moment.radius * scale * (1 - 0.7 * suck), inFront = moment.z >= 0
            let on = CGPoint(x: avatarFrame.midX + moment.position.x * scale * visible, y: avatarFrame.midY + moment.position.y * scale * visible)
            let at = Self.displayed(on, top: inFront ? area.minY : max(area.minY, 0), height: area.height, clearance: GiftGlass.topClearance(radius: radius, moment: moment))
            if let host = inFront ? front.layer : back.layer, drop.layer.superlayer !== host {
                drop.layer.removeFromSuperlayer()
                host.addSublayer(drop.layer)
            }
            drop.layer.position = place(at, in: inFront)
            drop.layer.zPosition = moment.z
            drop.orbitPosition = moment.position
            guard visible > 0.01, radius > 0.5 else { drop.hide(); continue }
            let glow = moment.glow
            moment.glow = glow * (1 + 1.3 * Double(night)) + 0.25 * Double(night)
            drop.update(moment, radius: radius, scale: pixels, opacity: visible, dt: dt, now: now, reduceMotion: orbit.reduceMotion, dances: dances) { [weak self] in self?.pictureChanged() }
            let color = [Float(drop.color.r), Float(drop.color.g), Float(drop.color.b)]
            lights += [Float(at.x - rimFrame.minX), Float(at.y - rimFrame.minY), Float(radius)] + color + [Float(visible * (inFront ? 1 : 0.55))]
            if night > 0.001 { club += [Float(at.x), Float(at.y - offset), Float(radius * visible)] + color + [Float(glow)] }
        }
        drawRim(lights, frame: rimFrame, pixels: pixels, now: now, eager: orbit.hasTouch || dances)
        onNight?(night, music.lightingPulse, club)
        drop(Set(drops.keys).subtracting(moments.map(\.id)))
    }

    /// The photo is on its way to or from the page's width: the light belongs to the round one.
    var hidesRim = false { didSet { if hidesRim { rim.isHidden = true } } }
    private var rimBusy = false, rimDue = 0.0
    private func drawRim(_ lights: [Float], frame: CGRect, pixels: CGFloat, now: Double, eager: Bool) {
        rim.isHidden = lights.isEmpty || hidesRim
        guard !lights.isEmpty else { return }
        rim.frame = frame
        rim.layer?.opacity = Float(1 - fraction)
        guard !rimBusy, eager || now >= rimDue else { return }
        // The light glides slowly: thirty times a second is as smooth as it gets.
        rimDue = now + 1 / 30
        rimBusy = true
        let radius = avatarFrame.width / 2, side = Int((frame.width * pixels).rounded())
        GiftGlass.queue.async { [weak self] in
            let image = GiftGlass.rim(radius: radius, scale: pixels, side: side, lights: lights)
            DispatchQueue.main.async {
                guard let self else { return }
                self.rimBusy = false
                LoomTransaction.begin()
                LoomTransaction.setDisableActions(true)
                self.rim.layer?.contents = image
                LoomTransaction.commit()
                self.pictureShown()
            }
        }
    }
    private func pictureShown() { if stopFrames == nil { LoomTransaction.flush() } }
}

/// The night a song makes of a coloured page (the Mac's ProfileClubLight): over the backdrop, under the photo and the gifts.
/// Soft light, so it is drawn at an eighth of the page's size.
final class ProfileNightView: LoomCoreView {
    private var busy = false, shown = false
    override func hitTest(_ point: CGPoint) -> LoomCoreView? { nil }

    func update(_ night: CGFloat, avatar: CGRect, pulse: ProfileOrbitPulse, lights: [Float], fallback: RGBA) {
        guard night > 0.001 else {
            guard shown else { return }
            shown = false
            LoomTransaction.begin()
            LoomTransaction.setDisableActions(true)
            layer?.contents = nil
            LoomTransaction.commit()
            return
        }
        shown = true
        guard !busy, bounds.width > 8, bounds.height > 8 else { return }
        busy = true
        let small: CGFloat = 1.0 / 8, w = Int((bounds.width * small).rounded(.up)), h = Int((bounds.height * small).rounded(.up))
        var club = ao_club()
        club.avatar = (Float(avatar.midX), Float(avatar.midY))
        club.radius = Float(avatar.width / 2)
        club.night = Float(night)
        club.beat = Float(pulse.on * pulse.beat)
        club.bass = Float(pulse.on * pulse.bass)
        club.scale = Float(small)
        club.fallback = (Float(fallback.r), Float(fallback.g), Float(fallback.b))
        GiftGlass.queue.async { [weak self] in
            var out = [UInt8](repeating: 0, count: w * h * 4), club = club
            ao_club_render(&club, lights, Int32(lights.count), Int32(w), Int32(h), &out)
            let image = LoomCGImage.bgra(out, width: w, height: h)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                guard self.shown else { return }
                LoomTransaction.begin()
                LoomTransaction.setDisableActions(true)
                self.layer?.contentsGravity = .resize
                self.layer?.contents = image
                LoomTransaction.commit()
            }
        }
    }
}
