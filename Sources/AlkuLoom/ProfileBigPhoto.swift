import CAlkuOrbit
import Foundation
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore

/// When the photo in the profile's header opens to the page's width and closes again: the Mac's avatar gesture
/// (PeerInfoProfileHeader.avatarGestureStarted … resetAvatarPull and its wheel handler). Offsets are the page's, below
/// nought when it is pulled past its top.
struct PhotoPull {
    enum Step: Equatable { case none, expand, collapse, pull }
    /// How far the page is pulled for the photo to open.
    static let distance: CGFloat = 12
    /// How far the pull has gone, 0…1: the photo grows by 0.15 of it.
    private(set) var progress: CGFloat = 0
    var scale: CGFloat { 1 + progress * 0.15 }

    private var start: CGFloat?
    private var didExpand = false, didCollapse = false, overshoot = false
    private var baseline: CGFloat?
    private var lastScrolled: TimeInterval = -.infinity

    /// Two fingers were put down; `down`: they move the page down at once.
    mutating func began(at offset: CGFloat, down: Bool, expanded: Bool, toggling: Bool) -> Step {
        start = offset
        didExpand = false; didCollapse = false
        baseline = nil
        guard down, expanded, !toggling else { return .none }
        return toggle(false)
    }

    mutating func changed(to offset: CGFloat, at now: TimeInterval, expanded: Bool, toggling: Bool, canExpand: Bool) -> Step {
        guard let start else { return .none }
        if offset > 5 { lastScrolled = now }
        // A fling that reached the top pulls nothing.
        if offset >= 0 { overshoot = false } else if now - lastScrolled < 0.15 { overshoot = true }
        if didCollapse, offset > 30 { didCollapse = false; didExpand = false; baseline = nil }
        guard !didCollapse, !toggling else { return .none }
        if expanded {
            if didExpand {
                guard let baseline else { self.baseline = offset; return .none }
                return offset - baseline > 30 ? toggle(false) : .none
            }
            return offset - max(start, 0) > 4 ? toggle(false) : .none
        }
        guard !didExpand, !overshoot, canExpand else { return .none }
        let pulled = min(max(-offset / Self.distance, 0), 1)
        if pulled >= 1 { return toggle(true) }
        guard pulled != progress else { return .none }
        progress = pulled
        return .pull
    }

    mutating func ended() -> Step {
        start = nil
        guard progress > 0 else { return .none }
        progress = 0
        return .pull
    }

    /// A notch of a mouse wheel.
    static func notch(down: Bool, offset: CGFloat, expanded: Bool, canExpand: Bool) -> Step {
        if expanded { return down ? .collapse : .none }
        return !down && offset <= 0 && canExpand ? .expand : .none
    }

    private mutating func toggle(_ expand: Bool) -> Step {
        if expand { didExpand = true } else { didCollapse = true }
        progress = 0
        return expand ? .expand : .collapse
    }

    /// How far a page `height` tall gives way to fingers that went `distance` past its edge.
    static func give(_ distance: CGFloat, height: CGFloat) -> CGFloat {
        distance <= 0 ? 0 : (1 - 1 / (distance * 0.55 / max(1, height) + 1)) * height
    }
}

/// The photo over the page's width: sharp in the middle, blurred at the sides, fading into the page under the name.
final class ProfileBigPhoto: LoomCoreView {
    private struct Pictures: @unchecked Sendable { let sharp, plain, blur: LoomCGImage }
    private let blur = LoomCALayer(), sharp = LoomCALayer(), sides = LoomCAGradientLayer()
    private var path: String?
    private var pictures: Pictures?
    private var opening = true
    /// The picture is here.
    var onReady: (() -> Void)?
    var isReady: Bool { pictures != nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        for layer in [blur, sharp] { layer.masksToBounds = true; self.layer?.addSublayer(layer) }
        isHidden = true
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: CGPoint) -> LoomCoreView? { nil }

    /// The photo's file; nil: nothing is shown and nothing kept.
    func show(_ path: String?) {
        guard path != self.path else { return }
        self.path = path
        pictures = nil
        set { for layer in [blur, sharp] { layer.contents = nil } }
        guard let path else { isHidden = true; return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let made = Self.make(path)
            DispatchQueue.main.async {
                guard let self, self.path == path, let made else { return }
                self.pictures = made
                self.paint()
                self.onReady?()
                LoomTransaction.flush()
            }
        }
    }

    private static func make(_ path: String) -> Pictures? {
        guard let data = FileManager.default.contents(atPath: path), let photo = ImageCodec.decode([UInt8](data)), photo.width > 10, photo.height > 10,
              let plain = LoomCGImage.bgra(photo.bgra, width: photo.width, height: photo.height) else { return nil }
        var faded = [UInt8](photo.bgra)
        faded.withUnsafeMutableBufferPointer { ao_photo_fade($0.baseAddress, Int32(photo.width), Int32(photo.height)) }
        let k = min(1, 320 / Double(max(photo.width, photo.height))), w = max(1, Int(Double(photo.width) * k)), h = max(1, Int(Double(photo.height) * k))
        guard let small = ChatHistoryLibrary.sampled(plain, w, h) else { return nil }
        let tall = Int(ao_photo_blur_height(Int32(h)))
        var soft = [UInt8](repeating: 0, count: w * 2 * tall * 4)
        ao_photo_blur(small, Int32(w), Int32(h), &soft)
        guard let sharp = LoomCGImage.bgra(faded, width: photo.width, height: photo.height), let blur = LoomCGImage.bgra(soft, width: w * 2, height: tall) else { return nil }
        return Pictures(sharp: sharp, plain: plain, blur: blur)
    }

    private func paint() {
        set {
            sharp.contents = opening ? pictures?.sharp : pictures?.plain
            blur.contents = opening ? pictures?.blur : nil
        }
    }

    /// `amount`: from the round photo at `avatar` (0) to `size` (1); `round`: 0…1 of the corners' own, slower way.
    func place(amount: CGFloat, round: CGFloat, avatar: CGRect, radius: CGFloat, size: CGSize, opening: Bool) {
        isHidden = pictures == nil || amount <= 0
        if self.opening != opening { self.opening = opening; paint() }
        guard let picture = pictures?.plain else { return }
        let tall = size.height + ceil(size.height * 0.14)
        let k = min(size.width / CGFloat(picture.width), size.height / CGFloat(picture.height)), fit = CGSize(width: CGFloat(picture.width) * k, height: CGFloat(picture.height) * k)
        func between(_ rect: CGRect) -> CGRect {
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * amount }
            return CGRect(x: mix(avatar.minX, rect.minX), y: mix(avatar.minY, rect.minY), width: mix(avatar.width, rect.width), height: mix(avatar.height, rect.height))
        }
        let wide = max(size.width, fit.width * 2)
        set {
            sharp.frame = between(CGRect(x: (size.width - fit.width) / 2, y: (size.height - fit.height) / 2, width: fit.width, height: fit.height))
            sharp.cornerRadius = radius * (1 - round)
            soften(opening && size.width - fit.width > 1 ? round : 0)
            blur.frame = between(CGRect(x: (size.width - wide) / 2, y: 0, width: wide, height: tall))
            blur.opacity = Float(round)
        }
    }

    /// How much of its width the photo gives up at each side to the blur beside it.
    static let side = 0.1
    /// Not the Mac's: there the photo ends sharply where the blur begins, and what touches its side (a horizon) breaks off
    /// with a seam. The sides go over into the blur, which is of the same photo; `amount` 0: a sharp edge.
    private func soften(_ amount: CGFloat) {
        guard amount > 0 else { sharp.mask = nil; return }
        let clear = LoomCGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1 - amount), full = LoomCGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        sides.startPoint = CGPoint(x: 0, y: 0.5); sides.endPoint = CGPoint(x: 1, y: 0.5)
        sides.locations = [0, NSNumber(value: Self.side), NSNumber(value: 1 - Self.side), 1]
        sides.colors = [clear, full, full, clear]
        sides.frame = CGRect(origin: .zero, size: sharp.bounds.size)
        if sharp.mask !== sides { sharp.mask = sides }
    }

    private func set(_ body: () -> Void) {
        LoomTransaction.begin()
        LoomTransaction.setDisableActions(true)
        body()
        LoomTransaction.commit()
    }

    /// Core Animation's ease-out.
    static func easeOut(_ t: Double) -> Double {
        guard t > 0, t < 1 else { return min(1, max(0, t)) }
        var low = 0.0, high = 1.0
        func bezier(_ s: Double, _ a: Double, _ b: Double) -> Double { 3 * (1 - s) * (1 - s) * s * a + 3 * (1 - s) * s * s * b + s * s * s }
        for _ in 0..<20 { let mid = (low + high) / 2; if bezier(mid, 0, 0.58) < t { low = mid } else { high = mid } }
        return bezier((low + high) / 2, 0, 1)
    }
}
