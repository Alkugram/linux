import Foundation

/// How AlkuGram's hidden messages travel (AlkuGramHiddenCrypto of iOS, Android and the Mac): behind an ordinary "cover" text,
/// every byte of the sealed text is one Unicode variation selector, which no client draws: 0–15 are U+FE00–U+FE0F, 16–255 are
/// U+E0100–U+E01EF.
public enum HiddenCarrier {
    public static let magic: [UInt8] = [0xA1, 0x6B]
    /// Magic, version, flags, the sender's key, the count, the nonce and the tag.
    static let shortest = 2 + 2 + 32 + 1 + 12 + 16

    public static func invisible(_ bytes: [UInt8]) -> String {
        var scalars = String.UnicodeScalarView()
        for byte in bytes { scalars.append(Unicode.Scalar(byte < 16 ? 0xFE00 + UInt32(byte) : 0xE0100 + UInt32(byte) - 16)!) }
        return String(scalars)
    }

    private static func byte(_ scalar: Unicode.Scalar) -> UInt8? {
        switch scalar.value {
        case 0xFE00...0xFE0F: return UInt8(scalar.value - 0xFE00)
        case 0xE0100...0xE01EF: return UInt8(scalar.value - 0xE0100 + 16)
        default: return nil
        }
    }

    /// The cover and what is hidden behind it. The cover's own selectors (an emoji's U+FE0F) stay in it: the sealed part starts
    /// at the magic.
    public static func split(_ text: String) -> (cover: String, payload: [UInt8])? {
        var bytes: [UInt8] = []
        for scalar in text.unicodeScalars.reversed() {
            guard let byte = byte(scalar) else { break }
            bytes.append(byte)
        }
        guard bytes.count >= shortest else { return nil }
        bytes.reverse()
        guard let start = (0..<bytes.count - 1).first(where: { bytes[$0] == magic[0] && bytes[$0 + 1] == magic[1] }) else { return nil }
        return (String(String.UnicodeScalarView(text.unicodeScalars.dropLast(bytes.count - start))), Array(bytes[start...]))
    }

    public static func isIn(_ text: String) -> Bool { split(text) != nil }
    public static func coverOnly(_ text: String) -> String { split(text)?.cover ?? text }
}
