import CAlkuCloud
import CCrypto
import Foundation

public enum HiddenSpaceError: Error, Equatable {
    case phraseTooShort, phraseInUse, noFreeSlot, slotChanged, headerUnavailable, lockUnavailable, cipherFailed
    case kdfFailed(Int32)
}

/// Bytes that are wiped when nobody holds them any more: phrases and keys of hidden chats.
public final class SecretBytes {
    public let count: Int
    private let storage: UnsafeMutableRawPointer
    private let capacity: Int

    init(count: Int) {
        self.count = count
        capacity = max(count, 1)
        storage = .allocate(byteCount: capacity, alignment: 16)
        storage.initializeMemory(as: UInt8.self, repeating: 0, count: capacity)
    }

    convenience init(copying bytes: UnsafeRawBufferPointer) {
        self.init(count: bytes.count)
        if let base = bytes.baseAddress, bytes.count > 0 { storage.copyMemory(from: base, byteCount: bytes.count) }
    }

    deinit {
        OPENSSL_cleanse(storage, capacity)
        storage.deallocate()
    }

    func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R { try body(UnsafeRawBufferPointer(start: storage, count: count)) }
    func withUnsafeMutableBytes<R>(_ body: (UnsafeMutableRawBufferPointer) throws -> R) rethrows -> R { try body(UnsafeMutableRawBufferPointer(start: storage, count: count)) }
    func copyData() -> Data { Data(bytes: storage, count: count) }
    func slice(_ range: Range<Int>) -> SecretBytes { SecretBytes(copying: UnsafeRawBufferPointer(start: storage + range.lowerBound, count: range.count)) }
    func isEqual(to other: SecretBytes) -> Bool { count == other.count && CRYPTO_memcmp(storage, other.storage, count) == 0 }
}

/// What the Mac derives a phrase's key with (HiddenSpaceKDF.swift).
struct HiddenSpaceKDFParameters: Equatable {
    var memoryKiB: UInt32
    var iterations: UInt32
    static let standard = HiddenSpaceKDFParameters(memoryKiB: 64 * 1024, iterations: 3)
}

/// The Mac's HiddenSpaceCrypto with OpenSSL: Argon2id, HKDF-SHA256, AES-256-CTR and HMAC-SHA256.
enum HiddenSpaceCrypto {
    static let tagSize = 32

    static func random(_ count: Int) -> Data {
        guard count > 0 else { return Data() }
        var bytes = [UInt8](repeating: 0, count: count)
        precondition(RAND_bytes(&bytes, Int32(count)) == 1, "no random bytes")
        return Data(bytes)
    }

    static func randomSecret(_ count: Int) -> SecretBytes {
        let secret = SecretBytes(count: count)
        secret.withUnsafeMutableBytes { precondition(RAND_bytes($0.baseAddress!.assumingMemoryBound(to: UInt8.self), Int32(count)) == 1, "no random bytes") }
        return secret
    }

    static func sha256(_ data: Data) -> Data {
        var out = [UInt8](repeating: 0, count: 32), length: UInt32 = 0
        _ = data.withUnsafeBytes { EVP_Digest($0.baseAddress, $0.count, &out, &length, EVP_sha256(), nil) }
        return Data(out)
    }

    static func hmac(_ key: SecretBytes, _ parts: [SecretBytes]) -> SecretBytes {
        let message = SecretBytes(count: parts.reduce(0) { $0 + $1.count })
        var offset = 0
        for part in parts {
            message.withUnsafeMutableBytes { to in part.withUnsafeBytes { from in (to.baseAddress! + offset).copyMemory(from: from.baseAddress!, byteCount: from.count) } }
            offset += part.count
        }
        let out = SecretBytes(count: tagSize)
        var length: UInt32 = 0
        key.withUnsafeBytes { key in message.withUnsafeBytes { message in out.withUnsafeMutableBytes { out in
            _ = HMAC(EVP_sha256(), key.baseAddress, Int32(key.count), message.baseAddress?.assumingMemoryBound(to: UInt8.self), message.count,
                     out.baseAddress!.assumingMemoryBound(to: UInt8.self), &length)
        } } }
        return out
    }

    static func hmac(_ key: SecretBytes, _ data: Data) -> SecretBytes { hmac(key, [secret(data)]) }
    static func secret(_ data: Data) -> SecretBytes { data.withUnsafeBytes { SecretBytes(copying: $0) } }

    static func hkdf(_ key: SecretBytes, salt: Data, info: Data, length: Int) -> SecretBytes {
        let pseudorandom = hmac(salt.isEmpty ? SecretBytes(count: 32) : secret(salt), [key])
        let out = SecretBytes(count: length), info = secret(info)
        var previous = SecretBytes(count: 0), offset = 0, counter: UInt8 = 1
        while offset < length {
            previous = hmac(pseudorandom, [previous, info, secret(Data([counter]))])
            let take = min(tagSize, length - offset)
            out.withUnsafeMutableBytes { to in previous.withUnsafeBytes { from in (to.baseAddress! + offset).copyMemory(from: from.baseAddress!, byteCount: take) } }
            offset += take
            counter &+= 1
        }
        return out
    }

    /// AES-256 in counter mode, which is its own inverse.
    static func ctr(key: SecretBytes, counter: Data, _ input: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer) throws {
        guard input.count > 0 else { return }
        guard key.count == 32, counter.count == 16, output.count >= input.count, let context = EVP_CIPHER_CTX_new() else { throw HiddenSpaceError.cipherFailed }
        defer { EVP_CIPHER_CTX_free(context) }
        var moved: Int32 = 0
        let done = key.withUnsafeBytes { key in
            EVP_EncryptInit_ex(context, EVP_aes_256_ctr(), nil, key.baseAddress!.assumingMemoryBound(to: UInt8.self), [UInt8](counter)) == 1
                && EVP_EncryptUpdate(context, output.baseAddress!.assumingMemoryBound(to: UInt8.self), &moved, input.baseAddress!.assumingMemoryBound(to: UInt8.self), Int32(input.count)) == 1
        }
        guard done, moved == input.count else { throw HiddenSpaceError.cipherFailed }
    }

    static func ctr(key: SecretBytes, counter: Data, _ input: Data) throws -> Data {
        var output = Data(count: input.count)
        try input.withUnsafeBytes { from in try output.withUnsafeMutableBytes { try ctr(key: key, counter: counter, from, into: $0) } }
        return output
    }

    static func argon2id(_ password: SecretBytes, salt: Data, _ parameters: HiddenSpaceKDFParameters) throws -> SecretBytes {
        let out = SecretBytes(count: 32)
        let result = password.withUnsafeBytes { password in salt.withUnsafeBytes { salt in out.withUnsafeMutableBytes { out in
            alkucloud_argon2id(parameters.iterations, parameters.memoryKiB, password.baseAddress, password.count, salt.baseAddress, salt.count, out.baseAddress, out.count)
        } } }
        guard result == 0 else { throw HiddenSpaceError.kdfFailed(result) }
        return out
    }
}

public enum HiddenSpacePhrase {
    public static let minimumLength = 8
    static let maximumByteCount = 1024

    /// The phrase as it is derived: composed letters, words with one space between them; nil when it is too short or long.
    public static func normalize(_ text: String) -> String? {
        let joined = text.precomposedStringWithCompatibilityMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return joined.count >= minimumLength && joined.utf8.count <= maximumByteCount ? joined : nil
    }

    static func bytes(_ text: String) -> SecretBytes? {
        guard var bytes = normalize(text).map({ Array($0.utf8) }) else { return nil }
        defer { OPENSSL_cleanse(&bytes, bytes.count) }
        return bytes.withUnsafeBytes { SecretBytes(copying: $0) }
    }
}
