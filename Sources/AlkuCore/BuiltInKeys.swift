import Foundation

/// The keys a finished package brings: Telegram's api_id and api_hash, and AlkuGram's client key. `scripts/linux/package.sh` puts
/// them beside the program (`alkugram.keys`, scripts/linux/packaging/keys.py) when it is told to; a build from source has none.
/// Masked so they are no plain strings, as in the Mac's program; whoever takes the package apart can recover them all the same.
/// The user's own (the environment, `~/.config/AlkuGram`) come first.
public struct BuiltInKeys {
    public let api: ApiCredentials
    public let client: [UInt8]

    static let magic = Array("ALKEYS1\n".utf8), length = 52 // api_id (4, little-endian), api_hash (16), client key (32)

    /// The magic, a random mask of `length` bytes, and the keys under it.
    public init?(_ data: Data) {
        let bytes = [UInt8](data), start = Self.magic.count
        guard bytes.count == start + 2 * Self.length, Array(bytes.prefix(start)) == Self.magic else { return nil }
        let plain = (0..<Self.length).map { bytes[start + $0] ^ bytes[start + Self.length + $0] }
        let id = plain[0..<4].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        guard id > 0 else { return nil }
        api = ApiCredentials(id: id, hash: plain[4..<20].map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined())
        client = Array(plain[20...])
    }

    static var file: URL? {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")).map { URL(fileURLWithPath: $0).deletingLastPathComponent().appendingPathComponent("alkugram.keys") }
    }

    public static let shared: BuiltInKeys? = file.flatMap { try? Data(contentsOf: $0) }.flatMap(BuiltInKeys.init)
}
