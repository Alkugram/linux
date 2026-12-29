public enum ChaCha20Poly1305 {
    public static let keyLength = 32, nonceLength = 12, tagLength = 16

    public static func seal(_ text: [UInt8], key: [UInt8], nonce: [UInt8], authenticating header: [UInt8]) -> [UInt8]? {
        guard key.count == keyLength, nonce.count == nonceLength else { return nil }
        let sealed = applying(text, key, nonce)
        return sealed + tag(sealed, key, nonce, header)
    }

    public static func open(_ box: [UInt8], key: [UInt8], nonce: [UInt8], authenticating header: [UInt8]) -> [UInt8]? {
        guard key.count == keyLength, nonce.count == nonceLength, box.count >= tagLength else { return nil }
        let sealed = Array(box.dropLast(tagLength)), expected = tag(sealed, key, nonce, header)
        guard zip(expected, box.suffix(tagLength)).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0 else { return nil }
        return applying(sealed, key, nonce)
    }

    private static func applying(_ text: [UInt8], _ key: [UInt8], _ nonce: [UInt8]) -> [UInt8] {
        var output = text
        for start in stride(from: 0, to: text.count, by: 64) {
            let stream = block(key, UInt32(start / 64 + 1), nonce)
            for index in start ..< min(start + 64, text.count) { output[index] ^= stream[index - start] }
        }
        return output
    }

    static func block(_ key: [UInt8], _ counter: UInt32, _ nonce: [UInt8]) -> [UInt8] {
        let start = [0x6170_7865, 0x3320_646e, 0x7962_2d32, 0x6b20_6574] + words(key) + [counter] + words(nonce)
        var state = start
        func quarter(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
            func turn(_ x: Int, _ y: Int, _ z: Int, _ bits: UInt32) {
                state[x] &+= state[y]
                let mixed = state[z] ^ state[x]
                state[z] = mixed << bits | mixed >> (32 - bits)
            }
            turn(a, b, d, 16)
            turn(c, d, b, 12)
            turn(a, b, d, 8)
            turn(c, d, b, 7)
        }
        for _ in 0 ..< 10 {
            for column in 0 ..< 4 { quarter(column, column + 4, column + 8, column + 12) }
            for column in 0 ..< 4 { quarter(column, (column + 1) % 4 + 4, (column + 2) % 4 + 8, (column + 3) % 4 + 12) }
        }
        return zip(state, start).flatMap { pair in bytes(pair.0 &+ pair.1) }
    }

    private static func tag(_ sealed: [UInt8], _ key: [UInt8], _ nonce: [UInt8], _ header: [UInt8]) -> [UInt8] {
        func padded(_ bytes: [UInt8]) -> [UInt8] { bytes + [UInt8](repeating: 0, count: (16 - bytes.count % 16) % 16) }
        func length(_ bytes: [UInt8]) -> [UInt8] { (0 ..< 8).map { UInt8(truncatingIfNeeded: UInt64(bytes.count) >> ($0 * 8)) } }
        return poly1305(padded(header) + padded(sealed) + length(header) + length(sealed), key: Array(block(key, 0, nonce).prefix(32)))
    }

    static func poly1305(_ message: [UInt8], key: [UInt8]) -> [UInt8] {
        let mask: UInt64 = 0x3ff_ffff, k = words(key).map(UInt64.init)
        let r = [k[0] & 0x3ff_ffff, (k[0] >> 26 | k[1] << 6) & 0x3ff_ff03, (k[1] >> 20 | k[2] << 12) & 0x3ff_c0ff, (k[2] >> 14 | k[3] << 18) & 0x3f0_3fff, k[3] >> 8 & 0xf_ffff]
        var h = [UInt64](repeating: 0, count: 5)
        for start in stride(from: 0, to: message.count, by: 16) {
            var part = Array(message[start ..< min(start + 16, message.count)])
            part += [1] + [UInt8](repeating: 0, count: 16 - part.count)
            let m = words(part[..<16]).map(UInt64.init)
            h[0] += m[0] & mask
            h[1] += (m[0] >> 26 | m[1] << 6) & mask
            h[2] += (m[1] >> 20 | m[2] << 12) & mask
            h[3] += (m[2] >> 14 | m[3] << 18) & mask
            h[4] += m[3] >> 8 | UInt64(part[16]) << 24
            var product = [UInt64](repeating: 0, count: 5)
            for i in 0 ..< 5 { for j in 0 ..< 5 { product[(i + j) % 5] += h[i] * r[j] * (i + j < 5 ? 1 : 5) } }
            var carry: UInt64 = 0
            for i in 0 ..< 5 {
                product[i] += carry
                h[i] = product[i] & mask
                carry = product[i] >> 26
            }
            h[0] += carry * 5
            h[1] += h[0] >> 26
            h[0] &= mask
        }
        var carry: UInt64 = 0
        for _ in 0 ..< 2 {
            for i in 0 ..< 5 {
                h[i] += carry
                carry = h[i] >> 26
                h[i] &= mask
            }
            carry *= 5
        }
        h[0] += carry
        var reduced = h
        carry = 5
        for i in 0 ..< 5 {
            reduced[i] += carry
            carry = reduced[i] >> 26
            reduced[i] &= mask
        }
        let choice = 0 &- carry
        for i in 0 ..< 5 { h[i] = h[i] & ~choice | reduced[i] & choice }
        let sum = [h[0] | h[1] << 26, h[1] >> 6 | h[2] << 20, h[2] >> 12 | h[3] << 14, h[3] >> 18 | h[4] << 8].map { $0 & 0xffff_ffff }
        carry = 0
        return (0 ..< 4).flatMap { index -> [UInt8] in
            carry += sum[index] + k[index + 4]
            defer { carry >>= 32 }
            return bytes(UInt32(truncatingIfNeeded: carry))
        }
    }

    private static func words<Bytes: Collection>(_ bytes: Bytes) -> [UInt32] where Bytes.Element == UInt8 {
        let bytes = Array(bytes)
        return stride(from: 0, to: bytes.count, by: 4).map { start in (0 ..< 4).reduce(0) { $0 | UInt32(bytes[start + $1]) << UInt32($1 * 8) } }
    }

    private static func bytes(_ word: UInt32) -> [UInt8] { (0 ..< 4).map { UInt8(truncatingIfNeeded: word >> UInt32($0 * 8)) } }
}
