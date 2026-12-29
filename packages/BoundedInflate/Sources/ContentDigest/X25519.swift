public enum X25519 {
    public static let keyLength = 32

    public static func publicKey(of secret: [UInt8]) -> [UInt8]? { multiple(of: Curve25519Field(9), by: secret) }

    public static func sharedSecret(_ secret: [UInt8], with publicKey: [UInt8]) -> [UInt8]? {
        guard publicKey.count == keyLength else { return nil }
        var point = publicKey
        point[31] &= 127
        guard let shared = multiple(of: Curve25519Field(words: Ed25519.littleEndianWords(point[...])), by: secret), shared.reduce(0, |) != 0 else { return nil }
        return shared
    }

    private static func multiple(of u: Curve25519Field, by secret: [UInt8]) -> [UInt8]? {
        guard secret.count == keyLength else { return nil }
        var scalar = secret
        defer { scalar.overwrite(with: 0) }
        scalar[0] &= 248
        scalar[31] = scalar[31] & 127 | 64
        return MontgomeryPoint.multiple(of: u, bySecret: Ed25519.littleEndianWords(scalar[...])).words.flatMap { word in (0 ..< 8).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) } }
    }
}
