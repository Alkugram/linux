import Foundation

/// The two spellings of a TON address: raw "workchain:hash" and user-friendly base64.
public enum AlkuGramTonAddress {
    /// "workchain:hash" in lower case, for comparing two spellings; nil when it is no address.
    public static func raw(_ address: String) -> String? {
        let text = address.trimmingCharacters(in: .whitespaces)
        if text.contains(":") {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let workchain = Int8(parts[0]), parts[1].count == 64, parts[1].allSatisfy(\.isHexDigit) else { return nil }
            return "\(workchain):\(parts[1].lowercased())"
        }
        guard text.count == 48, let data = base64(text), data.count == 36, checksum(data.prefix(34)) == Array(data.suffix(2)) else { return nil }
        return "\(Int8(bitPattern: data[1])):" + data[2 ..< 34].map { hex($0) }.joined()
    }

    public static func isSame(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = raw(lhs), let right = raw(rhs) else { return lhs == rhs }
        return left == right
    }

    /// The non-bounceable form (UQ…) of a raw address, as wallets show it.
    public static func friendly(raw address: String) -> String? {
        guard let raw = raw(address) else { return nil }
        let parts = raw.split(separator: ":")
        guard parts.count == 2, let workchain = Int8(parts[0]), let hash = bytes(hex: String(parts[1])) else { return nil }
        let head = [0x51, UInt8(bitPattern: workchain)] + hash
        return Data(head + checksum(head)).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    static func base64(_ text: String) -> Data? {
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: plain.padding(toLength: (plain.count + 3) / 4 * 4, withPad: "=", startingAt: 0))
    }

    static func bytes(hex text: String) -> [UInt8]? {
        let digits = text.compactMap(\.hexDigitValue)
        guard digits.count == text.count, digits.count % 2 == 0 else { return nil }
        return stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] * 16 + digits[$0 + 1]) }
    }

    static func hex(_ byte: UInt8) -> String {
        let text = String(byte, radix: 16)
        return byte < 16 ? "0" + text : text
    }

    private static func checksum<Bytes: Sequence>(_ bytes: Bytes) -> [UInt8] where Bytes.Element == UInt8 {
        var crc: UInt16 = 0
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0 ..< 8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
        }
        return [UInt8(crc >> 8), UInt8(crc & 0xff)]
    }
}
