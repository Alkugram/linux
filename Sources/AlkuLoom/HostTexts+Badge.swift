import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

extension HostTexts {
    /// A count on a pill as one text (ChatListFolderStripText.badge): 5 taller and 8 wider than the ink, at least a circle, the ink 1
    /// above the middle.
    public func badge(_ id: String, _ text: String, font: LoomShapedFont, ink: RGBA, fill: RGBA) -> (spans: Value, size: CGSize) {
        var style = LoomTextStyle(font: font, ink: .color(ink.loom))
        style.kern = 0
        let line = LoomTextLine(text, style: style), width = ceil(line.trimmedWidth)
        let inkHeight = floor(font.ascent + font.descent), height = inkHeight + 5
        let size = CGSize(width: max(width + 8, height), height: height), color = fill.loom
        let origin = CGPoint(x: (size.width - width) / 2, y: floor((height - inkHeight) / 2) - 1 + font.ascent.rounded())
        let pill = LoomHostTextDecoration(bounds: CGRect(origin: .zero, size: size)) { context, _, draw in
            context.setFillColor(color)
            context.addPath(LoomCGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: height / 2, cornerHeight: height / 2, transform: nil))
            context.fillPath()
            draw()
        }
        // The Linux host cuts the picture at the lines' own widths, whatever the decoration's: spaces at both ends widen it.
        let space = LoomTextLine(" ", style: style), end = CGPoint(x: size.width - space.width, y: origin.y)
        guard let layout = LoomHostTextLayout(lines: [line, space, space], origins: [origin, CGPoint(x: 0, y: origin.y), end], size: size, lineHeight: inkHeight, string: NSAttributedString(string: text),
                                              paletteIdentity: 0, supported: true, links: [], emojis: [], decoration: pill, inlineMediaTint: nil) else {
            return (.list([.record(["text": .string(text), "color": .string(ink.hex)])]), size)
        }
        return (LoomHostText.spans(id: id, generation: registry.register(id, layout.withFixedColors()), text: text), size)
    }
}
