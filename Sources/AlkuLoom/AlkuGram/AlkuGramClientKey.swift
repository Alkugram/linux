import AlkuCore
import CCrypto
import Foundation

/// AlkuGram's client key: it signs the requests to the registry of the Alk badge. It is not in the repository; a finished package
/// brings it masked (`BuiltInKeys`), which counts where the user has none of their own:
/// `ALKUGRAM_CLIENT_KEY`, or the file `client-key` beside api.json (`~/.config/AlkuGram/client-key`), which nobody else may
/// read (chmod 600): 64 hexadecimal digits. It is never printed.
public struct AlkuGramClientKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let bytes: [UInt8]

    public enum Problem: Error, Equatable {
        case missing, unsafe, malformed

        public var words: String {
            switch self {
            case .missing: return alkuL("Нет ключа клиента AlkuGram: положите его в ~/.config/AlkuGram/client-key (права 600).", "AlkuGram’s client key is missing: put it in ~/.config/AlkuGram/client-key (mode 600).")
            case .unsafe: return alkuL("Ключ клиента AlkuGram доступен другим: выполните chmod 600 ~/.config/AlkuGram/client-key.", "Others can read AlkuGram’s client key: run chmod 600 ~/.config/AlkuGram/client-key.")
            case .malformed: return alkuL("Ключ клиента AlkuGram записан неверно: нужны 64 шестнадцатеричных знака.", "AlkuGram’s client key is not written right: it has 64 hexadecimal digits.")
            }
        }
    }

    init?(bytes: [UInt8]) {
        guard bytes.count == 32 else { return nil }
        self.bytes = bytes
    }

    public init?(hex: String) {
        let digits = hex.trimmingCharacters(in: .whitespacesAndNewlines).utf8.map { UInt8($0) }
        guard digits.count == 64 else { return nil }
        var bytes: [UInt8] = []
        for i in stride(from: 0, to: 64, by: 2) {
            guard let high = Self.digit(digits[i]), let low = Self.digit(digits[i + 1]) else { return nil }
            bytes.append(high << 4 | low)
        }
        self.bytes = bytes
    }

    private static func digit(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: return byte - 48
        case 65...70: return byte - 55
        case 97...102: return byte - 87
        default: return nil
        }
    }

    public static var defaultFile: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/AlkuGram/client-key") }

    public static func load(environment: [String: String] = ProcessInfo.processInfo.environment, file: URL = defaultFile,
                            builtIn: [UInt8]? = BuiltInKeys.shared?.client) -> Result<AlkuGramClientKey, Problem> {
        if let hex = environment["ALKUGRAM_CLIENT_KEY"], !hex.isEmpty { return Self(hex: hex).map { .success($0) } ?? .failure(.malformed) }
        let handle = open(file.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard handle >= 0 else {
            guard errno == ENOENT else { return .failure(.unsafe) }
            return builtIn.flatMap(Self.init(bytes:)).map { .success($0) } ?? .failure(.missing)
        }
        defer { close(handle) }
        var info = stat()
        guard fstat(handle, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0 else { return .failure(.unsafe) }
        var bytes = [UInt8](repeating: 0, count: 256)
        let count = read(handle, &bytes, bytes.count)
        return Self(hex: String(decoding: bytes.prefix(max(0, count)), as: UTF8.self)).map { .success($0) } ?? .failure(.malformed)
    }

    /// `X-Alk-Sig`: "<unix time>.<HMAC-SHA256 of method, path and time>". The path is without its question.
    func signature(_ method: String, _ path: String, time: Int) -> String {
        let message = Array("\(method)\n\(path)\n\(time)".utf8)
        var out = [UInt8](repeating: 0, count: 32), length: UInt32 = 0
        HMAC(EVP_sha256(), bytes, Int32(bytes.count), message, message.count, &out, &length)
        return "\(time)." + out.hex
    }

    public var description: String { "AlkuGramClientKey" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

extension Sequence where Element == UInt8 {
    var hex: String { map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined() }
}
