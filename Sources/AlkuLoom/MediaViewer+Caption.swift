import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore

/// The caption over the viewer's picture (GalleryCaptionPanel, gallery.caption.loom): white 13-point text 5 inside a
/// black box (0.9, corners 5) 100 above the window's bottom, 120 points of it at most (the rest scrolls). Over a strip of
/// thumbnails it stands 20 higher than on the Mac, where the strip covers its lower half. It is shown for a while after a
/// picture opens, then while the pointer is near it.
extension MediaViewer {
    static let captionInset: CGFloat = 5, captionBottom: CGFloat = 100, captionReach: CGFloat = 120
    static let captionFont = LoomShapedFont.systemFont(ofSize: 13)

    /// GalleryPageController.captionWidth.
    static func captionWidth(picture: CGFloat, window: CGFloat) -> CGFloat { max(50, min(picture + 240, min(window - 200, 600))) }

    func captionRecord(_ item: HistoryMessage) -> Value? {
        captionLinks = []
        captionFrame = nil
        guard !fullscreen, let text = item.formattedText, let string = text.string("text") else { return nil }
        let white = RGBA(1, 1, 1)
        var style = MessageText(palette: Palette.builtIn("dark")!, incoming: true, font: Self.captionFont, copyLabel: "")
        style.text = white; style.code = white; style.pre = white
        let shaped = captionTexts.shape("viewer:caption", style.pieces(string, entities: text.objects("entities"), revealed: true),
                                        maxWidth: Self.captionWidth(picture: fittedSize.width, window: size.width))
        captionLinks = shaped.links.map(\.target)
        let inset = Self.captionInset
        let width = shaped.size.width + inset * 2, height = min(Self.captionReach, shaped.size.height) + inset * 2
        captionFrame = CGRect(x: ((size.width - width) / 2).rounded(.down), y: size.height - Self.captionBottom - (items.count > 1 ? 20 : 0) - height, width: width, height: height)
        return .record([
            "spans": shaped.spans, "tw": .num(shaped.size.width), "th": .num(shaped.size.height), "w": .num(width), "h": .num(height),
            "on": .bool(captionShown),
            "links": .list(shaped.links.enumerated().map { index, link in
                .record(["i": .int(index), "x": .num(link.rect.minX), "y": .num(link.rect.minY), "w": .num(link.rect.width), "h": .num(link.rect.height)])
            }),
        ])
    }

    /// Shown now, hidden after `seconds` unless something asks for it again (configureTextAutohide: 5 s over the picture).
    func showCaption(hidingAfter seconds: Double?) {
        captionShown = true
        captionNonce += 1
        guard let seconds else { return }
        let nonce = captionNonce
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.captionNonce == nonce, self.isOpen else { return }
            self.captionShown = false
            self.publish()
            LoomTransaction.flush()
        }
    }

    /// The pointer moved: the caption shows within 150 points of its corners or middle, and goes when the pointer is
    /// farther (GalleryPageController's mouseMoved).
    public func pointerMoved(to point: CGPoint) {
        guard isOpen, let frame = captionFrame else { return }
        let marks = [CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.maxY),
                     CGPoint(x: frame.minX, y: frame.maxY), CGPoint(x: frame.midX, y: frame.midY)]
        let near = marks.map { hypot($0.x - point.x, $0.y - point.y) }.min()! < max(150, frame.height)
        let was = captionShown
        captionNonce += 1
        captionShown = near
        // At rest it goes too, unless the pointer is on it.
        if near, !frame.contains(point) { showCaption(hidingAfter: 5) }
        if was != near { publish() }
    }

    func captionLink(_ index: Int) {
        guard captionLinks.indices.contains(index) else { return }
        let target = captionLinks[index]
        close()
        onTarget?(target)
    }
}
