import AlkuCore
import CAlkuFetch
import Foundation

/// AlkuGram's own servers (docs/alkugram-service.md has every request). THE ONLY WAY to them: the update check, the Alk
/// badge, hidden messages, statistics and crash reports all ask here, and nothing else in the program knows the address.
///
/// While it is shut (`OutsideGate`: a shot, demo mode, a test) no request can leave, whatever the settings say: `request` ends
/// before anything is opened, and what a feature would first ask Telegram for (the proof of the account) is not asked for either.
@MainActor public final class AlkuGramService {
    /// The user decided that this client asks AlkuGram's servers as the Mac does. False would shut every request for good.
    public nonisolated static let mayContactServers = true

    private nonisolated static let address = "https://push.alkugram.lol"

    /// Where the requests go: the address above, or a stand-in on this computer.
    public let base: String
    /// Whether a request may leave at all.
    public let isOpen: Bool

    /// The real servers. `allowed` false: not in this run.
    public init(allowed: Bool = OutsideGate.isOpen) {
        base = Self.address
        isOpen = Self.mayContactServers && allowed
    }

    /// A stand-in on 127.0.0.1, for tests and the demo. There is no way to name another address.
    public init(standIn port: UInt16, isOpen: Bool = true) {
        base = "http://127.0.0.1:\(port)"
        self.isOpen = isOpen
    }

    private var isLocal: Bool { base.hasPrefix("http://127.0.0.1:") }

    public struct Answer {
        public var status: Int
        /// By lowercase name.
        public var headers: [String: String]
        public var body: Data
        public var json: Any? { try? JSONSerialization.jsonObject(with: body) }
        public var object: [String: Any] { json as? [String: Any] ?? [:] }
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case switchedOff
        case network(String)
        /// An answer of 400 or more, with what the server said.
        case refused(Int, String)
        case invalid

        public var description: String {
            switch self {
            case .switchedOff: return alkuL("В этом запуске AlkuGram не обращается к своим серверам.", "This run of AlkuGram does not ask its servers.")
            case let .network(text): return text
            case let .refused(status, text): return text.isEmpty ? "HTTP \(status)" : text
            case .invalid: return alkuL("Сервер ответил непонятно.", "The server’s answer makes no sense.")
            }
        }
    }

    /// What the server learns of the program from every request.
    nonisolated static let userAgent = "AlkuGram/\(AlkuGramVersion.string) (Linux)"
    /// An answer may be this large: the list of the Alk badge is the only one that comes near.
    public nonisolated static let answerLimit = 1 << 20

    /// JSON as it is sent; the pages that show what is sent use it too.
    public nonisolated static func json(_ body: [String: Any], pretty: Bool = false) -> Data {
        (try? JSONSerialization.data(withJSONObject: body, options: pretty ? [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted] : [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    }

    /// One request, answered whatever its status is. Redirects are not followed: a signature or a token goes to this server only.
    public func request(_ method: String, _ path: String, headers: [String: String] = [:], body: [String: Any]? = nil, timeout: Double = 20, limit: Int = answerLimit) async -> Result<Answer, Failure> {
        // The gate counts again here, whatever `isOpen` was made with.
        guard isOpen, isLocal || OutsideGate.isOpen else { return .failure(.switchedOff) }
        var headers = headers
        headers["User-Agent"] = Self.userAgent
        if body != nil { headers["Content-Type"] = "application/json" }
        let lines = headers.map { "\($0.key): \($0.value)" }
        guard path.hasPrefix("/"), !(lines + [path]).contains(where: { $0.unicodeScalars.contains { $0.value < 32 || $0.value == 127 } }) else { return .failure(.invalid) }
        let url = base + path, data = body.map { [UInt8](Self.json($0)) }, local = isLocal
        return await withCheckedContinuation { next in
            DispatchQueue.global(qos: .utility).async {
                next.resume(returning: Self.run(url: url, method: method, headers: lines, body: data, timeout: timeout, limit: limit, local: local))
            }
        }
    }

    /// `alkuGramServiceRequest`: a JSON object, or why there is none.
    public func object(_ method: String, _ path: String, body: [String: Any]? = nil) async -> Result<[String: Any], Failure> {
        switch await request(method, path, body: body) {
        case let .failure(failure): return .failure(failure)
        case let .success(answer):
            guard (200..<300).contains(answer.status) else {
                let detail = (answer.object["detail"] as? String ?? "").unicodeScalars.filter { $0.value >= 32 }.prefix(200)
                return .failure(.refused(answer.status, String(String.UnicodeScalarView(detail))))
            }
            return .success(answer.object)
        }
    }

    private nonisolated static func run(url: String, method: String, headers: [String], body: [UInt8]?, timeout: Double, limit: Int, local: Bool) -> Result<Answer, Failure> {
        var pointers = headers.map { UnsafePointer(strdup($0)) }
        pointers.append(nil)
        defer { for pointer in pointers { free(UnsafeMutableRawPointer(mutating: pointer)) } }
        var answer = alkufetch_answer()
        defer { alkufetch_free(&answer) }
        (body ?? []).withUnsafeBytes { bytes in
            url.withCString { url in
                method.withCString { method in
                    var request = alkufetch_request()
                    request.url = url
                    request.method = method
                    request.body = body == nil ? nil : bytes.baseAddress?.assumingMemoryBound(to: CChar.self)
                    request.body_length = bytes.count
                    request.limit = limit
                    request.timeout_ms = Int(timeout * 1000)
                    request.allow_local = local ? 1 : 0
                    request.no_redirects = 1
                    pointers.withUnsafeBufferPointer { list in
                        request.headers = list.baseAddress
                        alkufetch_run(&request, &answer)
                    }
                }
            }
        }
        if let error = answer.error { return .failure(.network(String(cString: error))) }
        var named: [String: String] = [:]
        for line in String(decoding: UnsafeRawBufferPointer(start: answer.headers, count: answer.headers.map { strlen($0) } ?? 0), as: UTF8.self).split(whereSeparator: \.isNewline).dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            named[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return .success(Answer(status: answer.status, headers: named, body: answer.body.map { Data(bytes: $0, count: answer.body_length) } ?? Data()))
    }
}

extension LocalSettings {
    /// `alkuGramInstallId`: a random number of this installation, made when a report first needs one. It says nothing of the
    /// account; the server tells installations apart by it.
    var installId: String {
        if let id = string("alkugram.installId"), !id.isEmpty { return id }
        let id = UUID().uuidString.lowercased()
        set("alkugram.installId", id)
        return id
    }
}
