import AlkuGramBase
import ContentDigest
import Foundation
import PlatformServices

public struct AlkuGramServiceKey {
    public enum Problem: Error, Equatable {
        case absent, damaged, readableByOthers

        public var words: String {
            switch self {
            case .absent: return alkuL("Нет ключа приложения AlkuGram, поэтому значок Alk выключен.", "AlkuGram’s client key is missing, so the Alk badge is off.")
            case .damaged: return alkuL("Ключ приложения AlkuGram повреждён.", "AlkuGram’s client key is damaged.")
            case .readableByOthers: return alkuL("Ключ приложения AlkuGram доступен другим пользователям компьютера: chmod 600.", "Other users of this computer can read AlkuGram’s client key: chmod 600.")
            }
        }
    }

    static let variable = "ALKUGRAM_CLIENT_KEY", length = 32
    static let file = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config/AlkuGram/client-key")
    private let bytes: [UInt8]

    init?(_ text: String) {
        let digits = Array(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard digits.count == Self.length * 2 else { return nil }
        let bytes = stride(from: 0, to: digits.count, by: 2).compactMap { UInt8(String(decoding: digits[$0 ... $0 + 1], as: UTF8.self), radix: 16) }
        guard bytes.count == Self.length else { return nil }
        self.bytes = bytes
    }

    public static func load(environment: [String: String] = ProcessInfo.processInfo.environment, packaged: () -> String? = { nil }) -> Result<AlkuGramServiceKey, Problem> {
        load(environment: environment, file: file, packaged: packaged)
    }

    static func load(environment: [String: String], file: URL, packaged: () -> String?) -> Result<AlkuGramServiceKey, Problem> {
        func read(_ text: String) -> Result<AlkuGramServiceKey, Problem> { AlkuGramServiceKey(text).map(Result.success) ?? .failure(.damaged) }
        if let text = environment[variable], !text.isEmpty { return read(text) }
        if PlatformFiles.exists(file) {
            #if !os(Windows)
            let permissions = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.posixPermissions] as? NSNumber
            guard let permissions, permissions.intValue & 0o077 == 0 else { return .failure(.readableByOthers) }
            #endif
            return PlatformFiles.contents(file, maximumLength: 1024).map { read(String(decoding: $0, as: UTF8.self)) } ?? .failure(.damaged)
        }
        return packaged().map(read) ?? .failure(.absent)
    }

    func signature(_ method: String, _ path: String, time: Int) -> String {
        "\(time)." + SHA256MAC(key: bytes).authenticate(Array("\(method)\n\(path)\n\(time)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
