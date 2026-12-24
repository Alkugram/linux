import Foundation
import LoomUI
import LoomUICore

/// Symbols the Mac draws as colour emoji without a variation selector (its fonts have no plain glyph for them), while Pango
/// takes a plain glyph: 🛡 🕊 🌶 👁 🖼 and their like. They are given the selector that asks for colour, or, in texts
/// whose places are counted, the font that has their pictures.
public enum ColorEmoji {
    /// What CoreText answers for the system font: every other text-style symbol (♥ ☎ ✔) stays plain on the Mac too.
    private static let ranges: [ClosedRange<UInt32>] = [
        0x1F321...0x1F321, 0x1F324...0x1F32C, 0x1F336...0x1F336, 0x1F37D...0x1F37D, 0x1F396...0x1F397, 0x1F399...0x1F39B, 0x1F39E...0x1F39F,
        0x1F3CB...0x1F3CE, 0x1F3D4...0x1F3DF, 0x1F3F3...0x1F3F3, 0x1F3F5...0x1F3F5, 0x1F3F7...0x1F3F7, 0x1F43F...0x1F43F, 0x1F441...0x1F441,
        0x1F4FD...0x1F4FD, 0x1F549...0x1F54A, 0x1F56F...0x1F570, 0x1F573...0x1F579, 0x1F587...0x1F587, 0x1F58A...0x1F58D, 0x1F590...0x1F590,
        0x1F5A5...0x1F5A5, 0x1F5A8...0x1F5A8, 0x1F5B1...0x1F5B2, 0x1F5BC...0x1F5BC, 0x1F5C2...0x1F5C4, 0x1F5D1...0x1F5D3, 0x1F5DC...0x1F5DE,
        0x1F5E1...0x1F5E1, 0x1F5E3...0x1F5E3, 0x1F5E8...0x1F5E8, 0x1F5EF...0x1F5EF, 0x1F5F3...0x1F5F3, 0x1F5FA...0x1F5FA, 0x1F6CB...0x1F6CB,
        0x1F6CD...0x1F6CF, 0x1F6E0...0x1F6E5, 0x1F6E9...0x1F6E9, 0x1F6F0...0x1F6F0, 0x1F6F3...0x1F6F3,
    ]

    static func wants(_ scalar: Unicode.Scalar) -> Bool {
        (0x1F321...0x1F6F3).contains(scalar.value) && ranges.contains { $0.contains(scalar.value) }
    }

    /// The text to draw. It may be longer than the original: not for texts whose places are counted afterwards.
    public static func drawn(_ text: String) -> String {
        guard text.utf8.contains(0xF0) else { return text } // all of them are outside the basic plane
        let scalars = Array(text.unicodeScalars)
        var result = String.UnicodeScalarView()
        for (i, scalar) in scalars.enumerated() {
            result.append(scalar)
            guard wants(scalar) else { continue }
            if i + 1 < scalars.count, [0xFE0E, 0xFE0F].contains(scalars[i + 1].value) || scalars[i + 1].properties.isEmojiModifier { continue }
            result.append("\u{FE0F}")
        }
        return String(result)
    }

    static let font = "Noto Color Emoji"

    /// The text, as long as it was, as runs of the style: these emoji are in the font that has their pictures.
    static func runs(_ text: String, _ style: LoomTextStyle) -> [LoomTextRun] {
        guard text.utf8.contains(0xF0), text.unicodeScalars.contains(where: wants) else { return [LoomTextRun(text: text, style: style)] }
        var runs: [LoomTextRun] = [], plain = ""
        for character in text {
            let scalars = character.unicodeScalars
            guard let first = scalars.first, wants(first), !scalars.contains("\u{FE0E}"), let face = LoomShapedFont(name: font, size: style.font.pointSize) else {
                plain.append(character)
                continue
            }
            if !plain.isEmpty { runs.append(LoomTextRun(text: plain, style: style)); plain = "" }
            var color = style
            color.font = face
            runs.append(LoomTextRun(text: String(character), style: color))
        }
        if !plain.isEmpty { runs.append(LoomTextRun(text: plain, style: style)) }
        return runs
    }
}
