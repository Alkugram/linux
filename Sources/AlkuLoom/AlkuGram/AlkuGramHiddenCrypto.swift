import AlkuCore
import CAlkuCloud
import CCrypto
import Foundation

/// The sealed text of AlkuGram's hidden messages, version 1, byte for byte as iOS, Android and the Mac have it:
///
///     A1 6B | 01 | flags | ephemeral X25519 key (32) | count n (1)
///     n × [ SHA-256(recipient's key)[0..<4] | wrapped content key (32) ]
///     nonce (12) | ChaCha20-Poly1305 of the body | tag (16)
///
/// All before the nonce is authenticated too. Wrapped key = content key XOR HKDF-SHA256(X25519(ephemeral, recipient), salt:
/// ephemeral ‖ recipient, info: "alkugram-hidden-v1 wrap"). The body is a 1 and the text in UTF-8; flag 1: the text is deflated.
public enum AlkuGramHiddenCrypto {
    static let maxRecipients = 32
    /// A message of 4096 characters cannot unpack to more than this in good faith.
    static let largestText = 1 << 18

    // MARK: Keys

    static func newKey() -> Data? {
        var bytes = [UInt8](repeating: 0, count: 32)
        return RAND_bytes(&bytes, 32) == 1 ? Data(bytes) : nil
    }

    static func publicKey(of key: Data) -> Data? {
        guard key.count == 32, let pair = EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, nil, [UInt8](key), 32) else { return nil }
        defer { EVP_PKEY_free(pair) }
        var out = [UInt8](repeating: 0, count: 32), length = 32
        return EVP_PKEY_get_raw_public_key(pair, &out, &length) == 1 ? Data(out) : nil
    }

    private static func shared(_ key: Data, _ other: Data) -> [UInt8]? {
        guard key.count == 32, other.count == 32, let mine = EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, nil, [UInt8](key), 32) else { return nil }
        defer { EVP_PKEY_free(mine) }
        guard let theirs = EVP_PKEY_new_raw_public_key(EVP_PKEY_X25519, nil, [UInt8](other), 32) else { return nil }
        defer { EVP_PKEY_free(theirs) }
        guard let context = EVP_PKEY_CTX_new(mine, nil) else { return nil }
        defer { EVP_PKEY_CTX_free(context) }
        var out = [UInt8](repeating: 0, count: 32), length = 32
        // It refuses keys of small order (a secret of zeros).
        guard EVP_PKEY_derive_init(context) == 1, EVP_PKEY_derive_set_peer(context, theirs) == 1, EVP_PKEY_derive(context, &out, &length) == 1, length == 32 else { return nil }
        return out
    }

    static func sha256(_ data: Data) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 32), length: UInt32 = 0
        _ = EVP_Digest([UInt8](data), data.count, &out, &length, EVP_sha256(), nil)
        return out
    }

    private static func hmac(_ key: [UInt8], _ message: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 32), length: UInt32 = 0
        HMAC(EVP_sha256(), key, Int32(key.count), message, message.count, &out, &length)
        return out
    }

    /// What the content key is wrapped with for one recipient.
    private static func wrapping(_ key: Data, _ other: Data, ephemeral: Data, recipient: Data) -> [UInt8]? {
        guard let secret = shared(key, other) else { return nil }
        // HKDF with one block of output.
        return hmac(hmac([UInt8](ephemeral + recipient), secret), Array("alkugram-hidden-v1 wrap".utf8) + [1])
    }

    // MARK: Seal and open

    private static func packed(_ text: String) -> (content: [UInt8], isDeflated: Bool) {
        let content = Array(text.utf8)
        guard content.count > 64 else { return (content, false) }
        var out = [UInt8](repeating: 0, count: content.count)
        let length = alkucloud_deflate(content, content.count, &out, out.count - 1)
        return length > 0 ? (Array(out.prefix(length)), true) : (content, false)
    }

    /// The sealed bytes, or nil when a key is no key. Doubled recipients count once.
    static func seal(_ text: String, for recipients: [Data]) -> [UInt8]? {
        let unique = recipients.reduce(into: [Data]()) { if !$0.contains($1) { $0.append($1) } }
        guard (1...maxRecipients).contains(unique.count), let ephemeral = newKey(), let ephemeralPublic = publicKey(of: ephemeral), let contentKey = newKey(), let nonce = newKey()?.prefix(12) else { return nil }
        let (content, isDeflated) = packed(text)
        var header = HiddenCarrier.magic + [1, isDeflated ? 1 : 0] + [UInt8](ephemeralPublic) + [UInt8(unique.count)]
        for recipient in unique {
            guard let wrap = wrapping(ephemeral, recipient, ephemeral: ephemeralPublic, recipient: recipient) else { return nil }
            header += sha256(recipient).prefix(4)
            header += zip(contentKey, wrap).map { $0 ^ $1 }
        }
        guard let box = chacha([1] + content, key: [UInt8](contentKey), nonce: [UInt8](nonce), header: header) else { return nil }
        return header + nonce + box
    }

    /// The text, when it was sealed for this key and nobody changed it.
    static func open(_ payload: [UInt8], with key: Data) -> String? {
        let fixed = 37
        guard payload.count >= fixed + 28, Array(payload.prefix(3)) == HiddenCarrier.magic + [1], let own = publicKey(of: key) else { return nil }
        let ephemeral = Data(payload[4..<36]), count = Int(payload[36]), end = fixed + count * 36
        guard count > 0, payload.count >= end + 28 else { return nil }
        let header = Array(payload[..<end]), nonce = Array(payload[end..<end + 12]), box = Array(payload[(end + 12)...]), id = Array(sha256(own).prefix(4))
        for index in 0..<count {
            let entry = fixed + index * 36
            guard Array(payload[entry..<entry + 4]) == id, let wrap = wrapping(key, ephemeral, ephemeral: ephemeral, recipient: own) else { continue }
            let contentKey = zip(payload[entry + 4..<entry + 36], wrap).map { $0 ^ $1 }
            guard let body = unchacha(box, key: contentKey, nonce: nonce, header: header), body.first == 1 else { continue }
            let content = Array(body.dropFirst())
            guard payload[3] & 1 != 0 else { return String(validatingUTF8: content.map { CChar(bitPattern: $0) } + [0]) }
            var out = [UInt8](repeating: 0, count: largestText)
            let length = alkucloud_inflate(content, content.count, &out, out.count)
            return length < 0 ? nil : String(validatingUTF8: out.prefix(length).map { CChar(bitPattern: $0) } + [0])
        }
        return nil
    }

    private static func chacha(_ plain: [UInt8], key: [UInt8], nonce: [UInt8], header: [UInt8]) -> [UInt8]? {
        guard let context = EVP_CIPHER_CTX_new() else { return nil }
        defer { EVP_CIPHER_CTX_free(context) }
        var out = [UInt8](repeating: 0, count: plain.count), tag = [UInt8](repeating: 0, count: 16), count: Int32 = 0
        guard EVP_EncryptInit_ex(context, EVP_chacha20_poly1305(), nil, key, nonce) == 1,
              EVP_EncryptUpdate(context, nil, &count, header, Int32(header.count)) == 1,
              EVP_EncryptUpdate(context, &out, &count, plain, Int32(plain.count)) == 1, count == Int32(plain.count),
              EVP_EncryptFinal_ex(context, &tag, &count) == 1,
              EVP_CIPHER_CTX_ctrl(context, EVP_CTRL_AEAD_GET_TAG, 16, &tag) == 1 else { return nil }
        return out + tag
    }

    private static func unchacha(_ box: [UInt8], key: [UInt8], nonce: [UInt8], header: [UInt8]) -> [UInt8]? {
        guard box.count > 16, let context = EVP_CIPHER_CTX_new() else { return nil }
        defer { EVP_CIPHER_CTX_free(context) }
        let sealed = Array(box.dropLast(16))
        var tag = Array(box.suffix(16)), out = [UInt8](repeating: 0, count: sealed.count), rest = [UInt8](repeating: 0, count: 16), count: Int32 = 0
        guard EVP_DecryptInit_ex(context, EVP_chacha20_poly1305(), nil, key, nonce) == 1,
              EVP_DecryptUpdate(context, nil, &count, header, Int32(header.count)) == 1,
              EVP_DecryptUpdate(context, &out, &count, sealed, Int32(sealed.count)) == 1,
              EVP_CIPHER_CTX_ctrl(context, EVP_CTRL_AEAD_SET_TAG, 16, &tag) == 1,
              EVP_DecryptFinal_ex(context, &rest, &count) == 1 else { return nil }
        return out
    }

    // MARK: Verification

    private static let fingerprintEmoji: [String] = [
        "😀", "😎", "🤖", "👻", "🐶", "🐱", "🦊", "🐼", "🐸", "🐵", "🦁", "🐯", "🐨", "🐷", "🐙", "🦄",
        "🐝", "🦋", "🐢", "🐬", "🐳", "🦀", "🌵", "🌲", "🌻", "🌹", "🍀", "🍁", "🍄", "🌈", "⭐", "🌙",
        "☀️", "⚡", "🔥", "❄️", "🌊", "🍎", "🍋", "🍉", "🍇", "🍓", "🍒", "🍕", "🍔", "🍩", "🍪", "🎂",
        "⚽", "🏀", "🎾", "🎲", "🎯", "🎸", "🎺", "🎧", "📷", "💡", "🔑", "🔔", "🎁", "🚀", "⛵", "🚲"
    ]

    /// Four emoji from both sides' keys: the two people see the same four only when nobody put in a key of their own.
    static func fingerprint(_ first: [Data], _ second: [Data]) -> [String] {
        func joined(_ keys: [Data]) -> Data { keys.sorted { $0.lexicographicallyPrecedes($1) }.reduce(Data(), +) }
        let a = joined(first), b = joined(second)
        let digest = sha256(Data("alkugram-hidden-v1 fingerprint".utf8) + (a.lexicographicallyPrecedes(b) ? a + b : b + a))
        return digest.prefix(4).map { fingerprintEmoji[Int($0) % fingerprintEmoji.count] }
    }
}
