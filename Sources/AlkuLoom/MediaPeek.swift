import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// The press-and-hold preview of the panels' stickers, emoji and GIFs (StickerPreviewHandler): what is under the pointer
/// large over the window until the button is let go; moving over other cells shows them.
public final class MediaPeek {
    public static let shared = MediaPeek()
    /// Shows the cell under the pointer; set by the host.
    public var onPeek: (() -> Void)?
    /// Leaves out what is no sticker (the history's photos and videos); set by the host.
    public var accepts: (LoomView, CGPoint) -> Bool = { _, _ in true }
    public private(set) var isOpen = false
    public private(set) var view: LoomView?
    private weak var source: LoomView?
    private var shown = "", turn = 0

    public func install(_ view: LoomView) {
        self.view = view
        view.isHidden = true
    }

    /// The media cell of a view at a point of the view.
    public static func cell(_ view: LoomView, at point: CGPoint) -> (name: String, emoji: String, size: CGSize)? {
        guard let element = view.deepestElement(at: point, where: { element in
            let name = element.style.image
            return ["stickerPanel:", "gifPanel:", "stickerPreview:", InlinePictures.prefix, CustomEmoji.mediaPrefix, "media:visual:f:", "media:visual:m:"].contains { name.hasPrefix($0) } || name.hasPrefix("sticker:") || name.hasPrefix("anim:")
        }) else { return nil }
        var node: Element? = element, label = ""
        for _ in 0..<3 {
            if let text = node?.style.accessibilityLabel, !text.isEmpty { label = text; break }
            node = node?.parent
        }
        // "GIF" and the like are no emoji.
        let isEmoji = !label.isEmpty && label.count <= 2 && label.unicodeScalars.contains { $0.properties.isEmoji && $0.value > 0x2000 }
        return (element.style.image, isEmoji ? label : "", view.rect(of: element).size)
    }

    /// Shows what a view has at a window point; false when there is nothing to show there.
    @discardableResult
    public func show(_ source: LoomView, at window: CGPoint, in size: CGSize) -> Bool {
        guard let view, accepts(source, source.convert(window, from: nil)), let cell = Self.cell(source, at: source.convert(window, from: nil)) else { return false }
        guard !isOpen || cell.name != shown else { return true }
        if !isOpen || self.source !== source {
            view.hostedLayers = { [weak source] in source?.hostedLayers?($0) }
            self.source = source
        }
        shown = cell.name
        turn += 1
        let box = min(size.width - 50, size.height - 50, 500), isGif = cell.name.hasPrefix("gifPanel:") || cell.name.hasPrefix(InlinePictures.prefix)
        let bounds = isGif ? CGSize(width: box, height: box - 40) : CGSize(width: min(300, box), height: min(300, box))
        let fit = isGif ? min(bounds.width / max(1, cell.size.width), bounds.height / max(1, cell.size.height)) : 0
        let media = isGif ? CGSize(width: (cell.size.width * fit).rounded(), height: (cell.size.height * fit).rounded()) : bounds
        for (name, value) in ["media": Value.string(cell.name), "emoji": .string(isGif ? "" : cell.emoji), "w": .num(media.width), "h": .num(media.height), "box": .num(box),
                              "radius": .double(isGif ? 6 : 0), "turn": .int(turn)] { view.runtime.set(name, value) }
        view.isHidden = false
        isOpen = true
        return true
    }

    /// The pointer moved with the button down.
    public func move(_ window: CGPoint, in size: CGSize) {
        if isOpen, let source { show(source, at: window, in: size) }
    }

    public func close() {
        guard isOpen else { return }
        isOpen = false
        shown = ""
        view?.isHidden = true
        view?.runtime.set("media", .string(""))
    }
}
