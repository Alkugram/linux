import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// The layers the settings pages leave to the host: animations (`lottie:`), custom emoji (`peerStatus:`) and the profile
/// cover of Your Name Color (`profileCover:<top>-<bottom>:<icon>`).
public final class SettingsLayers {
    private let emoji: CustomEmoji
    public var palette: Palette
    public init(emoji: CustomEmoji, palette: Palette) {
        self.emoji = emoji
        self.palette = palette
    }

    public func layer(_ element: Element) -> LoomHostedLayer? {
        let name = element.style.image
        if name.hasPrefix("profileCover:") { return ProfileCoverLayer(emoji: emoji, text: { [weak self] in self?.palette["text"] ?? RGBA(0, 0, 0) }) }
        return AuthAnimationLayer.make(name) ?? emoji.hostedLayer(element)
    }
}

/// SelectColorProfileBgHost: the cover's radial gradient from its top, a light behind the avatar, and the icon in four
/// rings of eight around it.
final class ProfileCoverLayer: LoomHostedLayer {
    let layer = LoomCALayer()
    private let fill = LoomCALayer()
    private let icons = LoomCALayer()
    private var pictures: [StickerLayer] = []
    private let emoji: CustomEmoji
    private let text: () -> RGBA
    private var drawn = ""

    init(emoji: CustomEmoji, text: @escaping () -> RGBA) {
        self.emoji = emoji
        self.text = text
        layer.masksToBounds = true
        layer.addSublayer(fill)
        layer.addSublayer(icons)
    }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        let key = "\(element.style.image)|\(size)|\(text().hex)"
        guard key != drawn, size.width > 0, size.height > 0 else { return }
        drawn = key
        let parts = element.style.image.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let colors = (parts.count > 1 ? parts[1] : "").split(separator: "-").compactMap { UInt32($0, radix: 16) }
        let icon = parts.count > 2 ? parts[2] : ""
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        fill.frame = CGRect(origin: .zero, size: size)
        fill.contents = colors.isEmpty ? nil : Self.gradient(colors[0], colors.last!, size)
        icons.frame = CGRect(x: size.width / 2, y: 90, width: 0, height: 0)
        for picture in pictures { picture.layer.removeFromSuperlayer() }
        pictures.removeAll()
        if !icon.isEmpty {
            let covered = !colors.isEmpty, tint = covered ? RGBA(0, 0, 0) : text().withAlpha(0.3)
            var random = UInt32(123)
            for row in 0..<4 {
                for i in 0..<8 {
                    let distance = 80 + Double(row) * 28
                    let angle = -Double.pi / 2 + (Double(i) + (row % 2 == 0 ? 0 : 0.5)) * .pi / 4
                    let x = cos(angle) * distance, y = sin(angle) * distance
                    random = random &* 1_664_525 &+ 1_013_904_223
                    let side = (26 * (0.7 + 0.3 * Double(random >> 16) / 65536)).rounded(.down)
                    let picture = emoji.makeLayer()
                    picture.show(CustomEmoji.mediaPrefix + icon, size: CGSize(width: side, height: side), scale: scale, tint: tint.loom)
                    picture.layer.frame = CGRect(x: x - side / 2, y: y - side / 2, width: side, height: side)
                    // The Mac blends in overlay on a colour; black at this strength comes near it.
                    let falloff = max(0, 1 - hypot(x / 190, y / 90) / 2.0.squareRoot())
                    picture.layer.opacity = Float(covered ? 0.35 * falloff : 1 - Double(row) / 5)
                    icons.addSublayer(picture.layer)
                    pictures.append(picture)
                }
            }
        }
        LoomCATransaction.commit()
    }

    /// `top` at the middle of the upper edge to `bottom` at a cover's height from it, and white behind the avatar.
    static func gradient(_ top: UInt32, _ bottom: UInt32, _ size: CGSize) -> LoomCGImage? {
        let w = max(1, Int(size.width / 2)), h = max(1, Int(size.height / 2))
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        func channel(_ color: UInt32, _ shift: UInt32) -> Double { Double(color >> shift & 0xff) }
        for y in 0..<h { for x in 0..<w {
            let dx = (Double(x) + 0.5) / Double(w) - 0.5, dy = (Double(y) + 0.5) / Double(h)
            let t = min(1, (dx * dx * 4 + dy * dy).squareRoot())
            let ax = Double(x) * 2 - Double(size.width) / 2, ay = Double(y) * 2 - Double(size.height) / 2
            let glow = max(0, 1 - (ax * ax + ay * ay).squareRoot() / 150), light = 0.2 * glow * glow
            for (c, shift) in [(0, UInt32(0)), (1, 8), (2, 16)] {
                let value = channel(top, shift) * (1 - t) + channel(bottom, shift) * t
                pixels[(y * w + x) * 4 + c] = UInt8(value * (1 - light) + 255 * light)
            }
        } }
        return LoomCGImage.bgra(pixels, width: w, height: h)
    }
}

/// Custom emoji as `Image` names for documents that have an `Image` where Media would be needed: the first frame,
/// at 26 points. "customEmoji:<id>" while it is on its way, "customEmoji:<id>:1" once it is here.
public final class EmojiStills {
    private let emoji: CustomEmoji
    private let tint: () -> RGBA
    private var frames: [String: StickerFrames] = [:]
    public var onPicture: (() -> Void)?

    public init(emoji: CustomEmoji, tint: @escaping () -> RGBA) {
        self.emoji = emoji
        self.tint = tint
    }

    public func name(_ id: String) -> String {
        if frames[id] == nil { load(id) }
        return CustomEmoji.mediaPrefix + id + (frames[id]?.image == nil ? "" : ":" + tint().hex)
    }

    public func image(_ name: String) -> LoomCGImage? {
        let id = String(name.split(separator: ":").dropFirst().first ?? "")
        if frames[id]?.key.tint.map({ $0 != tint().hex }) == true { frames[id] = nil; load(id) }
        return frames[id]?.image
    }

    private var asked = Set<String>()
    private func load(_ id: String) {
        guard let number = Int64(id) else { return }
        guard let sticker = emoji.sticker(number), let path = emoji.path(sticker.object("sticker"), then: { [weak self] in self?.load(id) }) else {
            // The sticker itself is asked for in batches; look again until it has come.
            guard emoji.sticker(number) == nil, !emoji.isMissing(number), asked.insert(id).inserted else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.asked.remove(id); self?.load(id) }
            return
        }
        let color = sticker.object("full_type")?.bool("needs_repainting") == true ? tint().hex : nil
        let frame = StickerFrames.shared(.init(path: path, width: 52, height: 52, tint: color))
        guard frames[id] !== frame else { return }
        frames[id] = frame
        frame.add(self) { [weak self] _ in self?.onPicture?() }
    }
}
