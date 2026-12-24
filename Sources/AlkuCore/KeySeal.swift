import CCrypto
import Foundation

/// The little cryptography of the database keys: random keys, their check, and AES-256-GCM for wrapping one key with another.
enum KeySeal {
    static func random(_ count: Int = 32) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        precondition(RAND_bytes(&bytes, Int32(count)) == 1, "no random bytes")
        return Data(bytes)
    }

    /// Tells whether a key read back is the one that was made. The key is 32 random bytes: its hash gives nothing away.
    static func check(_ key: Data) -> Data {
        Data(derive(key, for: "AlkuGram database key check").prefix(16))
    }

    /// Another key made from this random one, for one purpose.
    static func derive(_ key: Data, for purpose: String) -> Data {
        var out = [UInt8](repeating: 0, count: 32), length: UInt32 = 0
        let input = [UInt8](Data((purpose + "\n").utf8) + key)
        _ = EVP_Digest(input, input.count, &out, &length, EVP_sha256(), nil)
        return Data(out)
    }

    private static let nonceSize = 12, tagSize = 16

    /// `key` under `wrap` (nonce, ciphertext, tag); `name` is bound to it, so a sealed key fits its own account only.
    static func seal(_ key: Data, with wrap: Data, name: String) -> Data? {
        guard wrap.count == 32, let context = EVP_CIPHER_CTX_new() else { return nil }
        defer { EVP_CIPHER_CTX_free(context) }
        let nonce = [UInt8](random(nonceSize)), wrap = [UInt8](wrap), plain = [UInt8](key), aad = [UInt8](name.utf8)
        var out = [UInt8](repeating: 0, count: plain.count), tag = [UInt8](repeating: 0, count: tagSize), count: Int32 = 0
        guard EVP_EncryptInit_ex(context, EVP_aes_256_gcm(), nil, wrap, nonce) == 1,
              EVP_EncryptUpdate(context, nil, &count, aad, Int32(aad.count)) == 1,
              EVP_EncryptUpdate(context, &out, &count, plain, Int32(plain.count)) == 1, count == Int32(plain.count),
              EVP_EncryptFinal_ex(context, &tag, &count) == 1,
              EVP_CIPHER_CTX_ctrl(context, EVP_CTRL_GCM_GET_TAG, Int32(tagSize), &tag) == 1 else { return nil }
        return Data(nonce) + Data(out) + Data(tag)
    }

    static func open(_ sealed: Data, with wrap: Data, name: String) -> Data? {
        let sealed = [UInt8](sealed), size = sealed.count - nonceSize - tagSize
        guard wrap.count == 32, size > 0, let context = EVP_CIPHER_CTX_new() else { return nil }
        defer { EVP_CIPHER_CTX_free(context) }
        let nonce = Array(sealed.prefix(nonceSize)), body = Array(sealed[nonceSize ..< nonceSize + size]), wrap = [UInt8](wrap), aad = [UInt8](name.utf8)
        var tag = Array(sealed.suffix(tagSize)), out = [UInt8](repeating: 0, count: size), rest = [UInt8](repeating: 0, count: 16), count: Int32 = 0
        guard EVP_DecryptInit_ex(context, EVP_aes_256_gcm(), nil, wrap, nonce) == 1,
              EVP_DecryptUpdate(context, nil, &count, aad, Int32(aad.count)) == 1,
              EVP_DecryptUpdate(context, &out, &count, body, Int32(size)) == 1,
              EVP_CIPHER_CTX_ctrl(context, EVP_CTRL_GCM_SET_TAG, Int32(tagSize), &tag) == 1,
              EVP_DecryptFinal_ex(context, &rest, &count) == 1 else { return nil }
        return Data(out)
    }
}
