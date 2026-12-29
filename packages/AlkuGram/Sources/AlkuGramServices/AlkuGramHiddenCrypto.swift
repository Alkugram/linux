import BoundedInflate
import ContentDigest
import Foundation
import PlatformServices

enum AlkuGramHiddenCarrier {
    static let magic: [UInt8] = [0xA1, 0x6B]
    private static let shortest = 2 + 2 + 32 + 1 + 12 + 16

    static func invisible(_ bytes: [UInt8]) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: bytes.compactMap { Unicode.Scalar($0 < 16 ? 0xFE00 + UInt32($0) : 0xE0100 + UInt32($0) - 16) })
        return String(scalars)
    }

    private static func byte(_ scalar: Unicode.Scalar) -> UInt8? {
        switch scalar.value {
        case 0xFE00 ... 0xFE0F: return UInt8(scalar.value - 0xFE00)
        case 0xE0100 ... 0xE01EF: return UInt8(scalar.value - 0xE0100 + 16)
        default: return nil
        }
    }

    static func split(_ text: String) -> (cover: String, payload: [UInt8])? {
        guard let last = text.unicodeScalars.last, byte(last) != nil else { return nil }
        let bytes = Array(text.unicodeScalars.reversed().lazy.map(byte).prefix { $0 != nil }.compactMap { $0 }.reversed())
        guard bytes.count >= shortest, let start = (0 ..< bytes.count - 1).first(where: { bytes[$0] == magic[0] && bytes[$0 + 1] == magic[1] }) else { return nil }
        return (String(String.UnicodeScalarView(text.unicodeScalars.dropLast(bytes.count - start))), Array(bytes[start...]))
    }

    static func coverOnly(_ text: String) -> String { split(text)?.cover ?? text }
}

enum AlkuGramHiddenCrypto {
    static let maxRecipients = 32, largestText = 1 << 18
    private static let fixed = 37, entry = 36, ending = ChaCha20Poly1305.nonceLength + ChaCha20Poly1305.tagLength

    static func random(_ count: Int) -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0 ..< count).map { _ in UInt8.random(in: 0 ... 255, using: &generator) }
    }

    private static func wrapping(_ secret: [UInt8], _ other: [UInt8], ephemeral: [UInt8], recipient: [UInt8]) -> [UInt8]? {
        guard let shared = X25519.sharedSecret(secret, with: other) else { return nil }
        return SHA256MAC(key: SHA256MAC(key: ephemeral + recipient).authenticate(shared)).authenticate(Array("alkugram-hidden-v1 wrap".utf8) + [1])
    }

    private static func packed(_ text: String) -> (content: [UInt8], isDeflated: Bool) {
        let content = Array(text.utf8)
        guard content.count > 64, let deflated = PlatformDeflate.compress(content, isRaw: true), !deflated.isEmpty, deflated.count < content.count else { return (content, false) }
        return (deflated, true)
    }

    static func seal(_ text: String, for recipients: [Data]) -> [UInt8]? {
        let unique = recipients.reduce(into: [[UInt8]]()) { if !$0.contains([UInt8]($1)) { $0.append([UInt8]($1)) } }
        let secret = random(32), contentKey = random(32), nonce = random(ChaCha20Poly1305.nonceLength), (content, isDeflated) = packed(text)
        guard (1 ... maxRecipients).contains(unique.count), content.count < largestText, let ephemeral = X25519.publicKey(of: secret) else { return nil }
        var header = AlkuGramHiddenCarrier.magic + [1, isDeflated ? 1 : 0] + ephemeral + [UInt8(unique.count)]
        for recipient in unique {
            guard let wrap = wrapping(secret, recipient, ephemeral: ephemeral, recipient: recipient) else { return nil }
            header += SHA256Digest.hash(recipient).prefix(4) + zip(contentKey, wrap).map { $0 ^ $1 }
        }
        return ChaCha20Poly1305.seal([1] + content, key: contentKey, nonce: nonce, authenticating: header).map { header + nonce + $0 }
    }

    static func open(_ payload: [UInt8], with secret: [UInt8]) -> String? {
        guard payload.count > fixed + ending, Array(payload.prefix(3)) == AlkuGramHiddenCarrier.magic + [1], let own = X25519.publicKey(of: secret) else { return nil }
        let ephemeral = Array(payload[4 ..< 36]), count = Int(payload[36]), end = fixed + count * entry, id = Array(SHA256Digest.hash(own).prefix(4))
        guard count > 0, payload.count > end + ending else { return nil }
        let header = Array(payload[..<end]), nonce = Array(payload[end ..< end + 12]), box = Array(payload[(end + 12)...])
        for start in stride(from: fixed, to: end, by: entry) where Array(payload[start ..< start + 4]) == id {
            guard let wrap = wrapping(secret, ephemeral, ephemeral: ephemeral, recipient: own),
                  let body = ChaCha20Poly1305.open(box, key: zip(payload[start + 4 ..< start + entry], wrap).map { $0 ^ $1 }, nonce: nonce, authenticating: header), body.first == 1 else { continue }
            let content = Data(body.dropFirst())
            guard payload[3] & 1 != 0 else { return String(data: content, encoding: .utf8) }
            return BoundedInflate.decompress(content, format: .raw, maximumOutputSize: largestText).flatMap { String(data: $0, encoding: .utf8) }
        }
        return nil
    }

    private static let emoji = [
        "😀", "😎", "🤖", "👻", "🐶", "🐱", "🦊", "🐼", "🐸", "🐵", "🦁", "🐯", "🐨", "🐷", "🐙", "🦄",
        "🐝", "🦋", "🐢", "🐬", "🐳", "🦀", "🌵", "🌲", "🌻", "🌹", "🍀", "🍁", "🍄", "🌈", "⭐", "🌙",
        "☀️", "⚡", "🔥", "❄️", "🌊", "🍎", "🍋", "🍉", "🍇", "🍓", "🍒", "🍕", "🍔", "🍩", "🍪", "🎂",
        "⚽", "🏀", "🎾", "🎲", "🎯", "🎸", "🎺", "🎧", "📷", "💡", "🔑", "🔔", "🎁", "🚀", "⛵", "🚲"
    ]

    static func fingerprint(_ first: [Data], _ second: [Data]) -> [String] {
        let sides = [first, second].map { $0.map { [UInt8]($0) }.sorted { $0.lexicographicallyPrecedes($1) }.flatMap { $0 } }.sorted { $0.lexicographicallyPrecedes($1) }
        return SHA256Digest.hash(Array("alkugram-hidden-v1 fingerprint".utf8) + sides[0] + sides[1]).prefix(4).map { emoji[Int($0) % emoji.count] }
    }
}
