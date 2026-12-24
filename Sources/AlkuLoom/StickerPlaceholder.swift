import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore
import TDClient

/// How a sticker's slot plays it (LottiePlayPolicy).
enum StickerPlay: Hashable {
    case loop
    /// Once, then the last picture stays (onceEnd).
    case once
    /// A still from its beginning (framesCount): a gift's card.
    case first
    /// A still of its end (toEnd): a paid Premium gift's card. Video stickers stand at their beginning.
    case last
    /// A gift in a message: like its stickers, looped or once by Settings ▸ Stickers.
    case chat
}

/// What stands where a sticker will be until its first picture is here: its own outline (or a rounded square where TDLib
/// knows none) in a pale gray with a light passing over it, as on the Mac. An emoji of the font never does.
final class StickerPlaceholder {
    /// The Mac's three: GiftStickerHost, ShimmerLayer, and SilhouetteShimmerLayer up to 48 points.
    enum Look { case gift, sticker, small }

    static let base = RGBA(hex: 0x748391).withAlpha(0.2), shine = RGBA(hex: 0x748391).withAlpha(0.35)

    let layer = LoomCALayer()
    private let band = LoomCALayer(), shape = LoomCALayer()
    private var look = Look.sticker, size = CGSize.zero, moving = false
    private var key = ""

    static func look(gift: Bool, width: CGFloat) -> Look { gift ? .gift : width <= 48 ? .small : .sticker }

    /// `size`: the picture's; `box`: the sticker's own, which the outline is drawn in.
    func show(_ outline: StickerOutline?, file: Int64, look: Look, size: CGSize, box: CGSize, scale: CGFloat) {
        let key = "\(file) \(look) \(size) \(scale) \(outline == nil)"
        guard key != self.key else { return }
        (self.key, self.look, self.size) = (key, look, size)
        let radius: CGFloat = look == .gift ? 10 : 4
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: "shimmer")
        band.removeAnimation(forKey: "shimmer")
        let picture = StickerOutline.picture(outline, size: size, box: box, scale: scale, radius: radius, color: look == .small ? Self.base.withAlpha(1) : .black)
        if look == .small {
            // The whole outline brightens and pales.
            band.removeFromSuperlayer()
            layer.mask = nil
            layer.backgroundColor = nil
            layer.contents = picture
            layer.opacity = Float(Self.base.a)
        } else {
            layer.contents = nil
            layer.opacity = 1
            layer.backgroundColor = Self.base.loom
            shape.frame = CGRect(origin: .zero, size: size)
            shape.contents = picture
            layer.mask = shape
            band.contents = look == .gift ? Self.fallingLight : Self.passingLight
            band.contentsGravity = .resize
            band.frame = look == .gift ? CGRect(x: 0, y: -250, width: size.width, height: 250) : CGRect(x: -320, y: 0, width: 320, height: size.height)
            if band.superlayer == nil { layer.addSublayer(band) }
        }
        LoomCATransaction.commit()
        if moving { move() }
    }

    /// The light passes only while the slot is on screen.
    func setMoving(_ moving: Bool) {
        guard moving != self.moving else { return }
        self.moving = moving
        if moving { move() } else {
            layer.removeAnimation(forKey: "shimmer")
            band.removeAnimation(forKey: "shimmer")
        }
    }

    private func move() {
        guard size.width > 0 else { return }
        let animation: LoomPropertyAnimation
        if look == .small {
            let peak = Self.base.a + Self.shine.a * (1 - Self.base.a), rest = Self.base.a, travel = size.width + 320, middle = size.width / 2
            let steps = LoomKeyframeAnimation(keyPath: "opacity")
            steps.values = [rest, rest, peak, rest, rest].map { NSNumber(value: $0) }
            steps.keyTimes = [0, middle / travel, (middle + 160) / travel, (middle + 320) / travel, 1].map { NSNumber(value: Double($0)) }
            animation = steps
        } else {
            let slide = LoomCABasicAnimation(keyPath: look == .gift ? "position.y" : "position.x")
            slide.fromValue = NSNumber(value: 0)
            slide.toValue = NSNumber(value: Double(look == .gift ? size.height + 250 : size.width + 320))
            slide.isAdditive = true
            animation = slide
        }
        animation.duration = 1.5
        animation.timingFunction = LoomCAMediaTimingFunction(name: .easeOut)
        animation.repeatCount = .infinity
        // Counted from the clock's start: every placeholder on screen is at the same point of its round.
        animation.beginTime = 1
        (look == .small ? layer : band).add(animation, forKey: "shimmer")
    }

    /// Gives way to the picture: at once in a gift's place, elsewhere fading over it.
    func leave() {
        guard look != .gift else { return layer.removeFromSuperlayer() }
        let layer = layer, fade = LoomCABasicAnimation(keyPath: "opacity")
        layer.removeAnimation(forKey: "shimmer")
        fade.fromValue = NSNumber(value: Double(layer.opacity))
        fade.toValue = NSNumber(value: 0)
        fade.duration = 0.2
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        layer.opacity = 0
        LoomCATransaction.commit()
        layer.add(fade, forKey: "leave")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { layer.removeFromSuperlayer() }
    }

    private static let fallingLight = light(width: 16, height: 250), passingLight = light(width: 320, height: 16)
    private static func light(width: Int, height: Int) -> LoomCGImage? {
        guard let canvas = Canvas(width: width, height: height) else { return nil }
        for (at, alpha) in [(0.0, 0.0), (0.5, shine.a), (1, 0)] { canvas.addStop(at, shine.withAlpha(alpha).canvas) }
        let path = PathBuilder()
        path.rect(0, 0, Double(width), Double(height))
        canvas.pushClip(path, false)
        if width > height { canvas.fillLinearGradient(0, 0, Double(width), 0) } else { canvas.fillLinearGradient(0, 0, 0, Double(height)) }
        canvas.popClip()
        return LoomCGImage.bgra(canvas.pixels(), width: width, height: height)
    }
}

/// A sticker's outline, which TDLib knows before the file is here (`getStickerOutline`).
struct StickerOutline: Equatable {
    enum Step: Equatable { case line(CGPoint), curve(CGPoint, CGPoint, CGPoint) }
    var paths: [[Step]]

    init?(_ outline: TDObject) {
        func point(_ object: TDObject?) -> CGPoint { CGPoint(x: object?.double("x") ?? 0, y: object?.double("y") ?? 0) }
        paths = outline.objects("paths").map { path in
            path.objects("commands").map { step in
                step.type == "vectorPathCommandCubicBezierCurve" ? .curve(point(step.object("start_control_point")), point(step.object("end_control_point")), point(step.object("end_point")))
                    : .line(point(step.object("end_point")))
            }
        }.filter { !$0.isEmpty }
        if outline.type != "outline" || paths.isEmpty { return nil }
    }

    /// Filled in one colour; without an outline a square with round corners.
    static func picture(_ outline: StickerOutline?, size: CGSize, box: CGSize, scale: CGFloat, radius: CGFloat, color: RGBA) -> LoomCGImage? {
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        guard w > 0, h > 0, let canvas = Canvas(width: w, height: h) else { return nil }
        guard let outline else {
            canvas.fillPath(SettingsImages.rounded(0, 0, Double(w), Double(h), Double(min(radius, size.width / 2, size.height / 2) * scale)), false, color.canvas)
            return LoomCGImage.bgra(canvas.pixels(), width: w, height: h)
        }
        let k = Double(max(size.width, size.height) / max(box.width, box.height, 1) * scale)
        let path = PathBuilder()
        for steps in outline.paths {
            // A closed path starts where its last step ends.
            switch steps[steps.count - 1] {
            case let .line(p), let .curve(_, _, p): path.moveTo(p.x * k, p.y * k)
            }
            for step in steps {
                switch step {
                case let .line(p): path.lineTo(p.x * k, p.y * k)
                case let .curve(a, b, p): path.cubicTo(a.x * k, a.y * k, b.x * k, b.y * k, p.x * k, p.y * k)
                }
            }
            path.close()
        }
        canvas.fillPath(path, false, color.canvas)
        return LoomCGImage.bgra(canvas.pixels(), width: w, height: h)
    }
}
