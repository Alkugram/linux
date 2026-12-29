import Foundation

public enum OldDigest {
    private static let turns: [[UInt32]] = [[7, 12, 17, 22], [5, 9, 14, 20], [4, 11, 16, 23], [6, 10, 15, 21]]
    private static let sines: [UInt32] = (0 ..< 64).map { UInt32(abs(sin(Double($0 + 1))) * 4_294_967_296) }

    private static func padded(_ bytes: [UInt8], bigEndian: Bool) -> [UInt8] {
        var message = bytes + [0x80]
        message += [UInt8](repeating: 0, count: (120 - message.count % 64) % 64)
        let length = UInt64(bytes.count) * 8
        return message + (0 ..< 8).map { UInt8(truncatingIfNeeded: length >> UInt64(8 * (bigEndian ? 7 - $0 : $0))) }
    }

    private static func turn(_ value: UInt32, _ count: UInt32) -> UInt32 { value << count | value >> (32 - count) }

    private static func words(_ message: [UInt8], at start: Int, bigEndian: Bool) -> [UInt32] {
        (0 ..< 16).map { word in (0 ..< 4).reduce(UInt32(0)) { $0 | UInt32(message[start + word * 4 + $1]) << UInt32(8 * (bigEndian ? 3 - $1 : $1)) } }
    }

    private static func bytes(_ state: [UInt32], bigEndian: Bool) -> [UInt8] {
        state.flatMap { word in (0 ..< 4).map { UInt8(truncatingIfNeeded: word >> UInt32(8 * (bigEndian ? 3 - $0 : $0))) } }
    }

    public static func md5(_ input: [UInt8]) -> [UInt8] {
        let message = padded(input, bigEndian: false)
        var state: [UInt32] = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476]
        for start in stride(from: 0, to: message.count, by: 64) {
            let words = words(message, at: start, bigEndian: false)
            var (a, b, c, d) = (state[0], state[1], state[2], state[3])
            for step in 0 ..< 64 {
                let mixed: UInt32, index: Int
                switch step / 16 {
                case 0: (mixed, index) = (b & c | ~b & d, step)
                case 1: (mixed, index) = (d & b | ~d & c, (5 * step + 1) % 16)
                case 2: (mixed, index) = (b ^ c ^ d, (3 * step + 5) % 16)
                default: (mixed, index) = (c ^ (b | ~d), 7 * step % 16)
                }
                (a, d, c, b) = (d, c, b, b &+ turn(a &+ mixed &+ sines[step] &+ words[index], turns[step / 16][step % 4]))
            }
            state = zip(state, [a, b, c, d]).map { $0 &+ $1 }
        }
        return bytes(state, bigEndian: false)
    }

    public static func sha1(_ input: [UInt8]) -> [UInt8] {
        let message = padded(input, bigEndian: true)
        var state: [UInt32] = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0]
        for start in stride(from: 0, to: message.count, by: 64) {
            var words = words(message, at: start, bigEndian: true)
            for step in 16 ..< 80 { words.append(turn(words[step - 3] ^ words[step - 8] ^ words[step - 14] ^ words[step - 16], 1)) }
            var (a, b, c, d, e) = (state[0], state[1], state[2], state[3], state[4])
            for step in 0 ..< 80 {
                let mixed: UInt32
                switch step / 20 {
                case 0: mixed = (b & c | ~b & d) &+ 0x5a827999
                case 1: mixed = (b ^ c ^ d) &+ 0x6ed9eba1
                case 2: mixed = (b & c | b & d | c & d) &+ 0x8f1bbcdc
                default: mixed = (b ^ c ^ d) &+ 0xca62c1d6
                }
                (e, d, c, b, a) = (d, c, turn(b, 30), a, turn(a, 5) &+ mixed &+ e &+ words[step])
            }
            state = zip(state, [a, b, c, d, e]).map { $0 &+ $1 }
        }
        return bytes(state, bigEndian: true)
    }
}
