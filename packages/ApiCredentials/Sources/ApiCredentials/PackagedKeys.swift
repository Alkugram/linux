import Foundation

/// The keys a finished AlkuGram package brings beside its program: Telegram's api_id and api_hash, and AlkuGram's client key.
/// Masked so they are no plain strings; whoever takes the package apart can recover them all the same. A build from source has none.
public struct PackagedKeys {
    public let apiId: Int32
    public let apiHash: String
    public let client: String

    static let magic = Array("ALKEYS1\n".utf8), length = 52

    public init?(_ data: Data) {
        let bytes = [UInt8](data), start = Self.magic.count
        guard bytes.count == start + 2 * Self.length, Array(bytes.prefix(start)) == Self.magic else { return nil }
        let plain = (0..<Self.length).map { bytes[start + $0] ^ bytes[start + Self.length + $0] }
        let id = plain[0..<4].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
        guard let id = Int32(exactly: id), id > 0 else { return nil }
        func text(_ part: ArraySlice<UInt8>) -> String { part.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined() }
        (apiId, apiHash, client) = (id, text(plain[4..<20]), text(plain[20...]))
    }

    public static let shared: PackagedKeys? = Bundle.main.executableURL
        .map { $0.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("alkugram.keys") }
        .flatMap { try? Data(contentsOf: $0) }.flatMap(PackagedKeys.init)
}
