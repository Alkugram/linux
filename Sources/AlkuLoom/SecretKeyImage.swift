import AlkuCore
import Foundation
import LoomCore
import LoomPlatform

/// The picture of a secret chat's key: `secretChatKey:row:…` in a profile's row carries the key's bytes in its name;
/// `secretChatKey:identicon:…` is the Mac's peerinfo.secretkey.loom, whose name has a part of them, so it draws `shown`.
public enum SecretKeyImage {
    public static var shown: SecretChatKey?

    static func name(_ key: SecretChatKey, points: Int) -> String {
        "secretChatKey:row:" + key.bytes.map { String(format: "%02x", $0) }.joined() + ":\(points)"
    }

    public static func image(_ name: String, scale: Double) -> LoomCGImage? {
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count == 4 else { return nil }
        if parts[1] == "identicon" { return shown.flatMap { draw($0, pixels: Int(264 * scale)) } }
        let digits = Array(parts[2])
        let bytes = stride(from: 0, to: digits.count - 1, by: 2).compactMap { UInt8(String(digits[$0...$0 + 1]), radix: 16) }
        guard let points = Double(parts[3]), let key = SecretChatKey(Data(bytes).base64EncodedString()) else { return nil }
        return draw(key, pixels: Int(points * scale))
    }

    /// Whole pixels to a square, so that the edges stay sharp.
    static func draw(_ key: SecretChatKey, pixels: Int) -> LoomCGImage? {
        let side = SecretChatKey.side, size = max(side, pixels / side * side), squares = key.squares
        var data = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let color = squares[y * side / size * side + x * side / size], at = (y * size + x) * 4
                data[at] = UInt8(color & 255); data[at + 1] = UInt8(color >> 8 & 255); data[at + 2] = UInt8(color >> 16 & 255)
            }
        }
        return LoomCGImage.bgra(data, width: size, height: size)
    }
}
