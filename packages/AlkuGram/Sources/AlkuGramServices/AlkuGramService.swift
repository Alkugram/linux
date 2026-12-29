import AlkuGramBase
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import PlatformServices

public final class AlkuGramService {
    public static let address = "https://push.alkugram.lol"
    public static let shared = AlkuGramService()
    public static let answerLimit = 1 << 20
    static let userAgent = "AlkuGram/\(AlkuGramVersion.string) (\(AlkuGramSystem.name))"

    public struct Answer {
        public let status: Int, headers: [String: String], body: Data
        var json: Any? { try? JSONSerialization.jsonObject(with: body) }
        var object: [String: Any] { json as? [String: Any] ?? [:] }
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case switchedOff, invalid, network(String), refused(Int, String)

        public var description: String {
            switch self {
            case .switchedOff: return alkuL("В этом запуске AlkuGram не обращается к своим серверам.", "This run of AlkuGram does not ask its servers.")
            case .invalid: return alkuL("Сервер ответил непонятно.", "The server’s answer makes no sense.")
            case let .network(text): return text
            case let .refused(status, text): return text.isEmpty ? "HTTP \(status)" : text
            }
        }
    }

    public let base: String
    private let isAllowed: () -> Bool, network: () -> PlatformNetwork

    public init(network: @escaping () -> PlatformNetwork = { Platform.current.network }) {
        (base, isAllowed, self.network) = (Self.address, { AlkuGramGate.isOpen }, network)
    }

    init(standIn network: PlatformNetwork, isOpen: @escaping () -> Bool = { true }) {
        (base, isAllowed, self.network) = ("http://127.0.0.1:9", isOpen, { network })
    }

    public var isOpen: Bool { isAllowed() }

    static func json(_ body: [String: Any], pretty: Bool = false) -> Data {
        let options: JSONSerialization.WritingOptions = pretty ? [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted] : [.sortedKeys, .withoutEscapingSlashes]
        return (try? JSONSerialization.data(withJSONObject: body, options: options)) ?? Data("{}".utf8)
    }

    public func request(_ method: String, _ path: String, headers: [String: String] = [:], body: [String: Any]? = nil, timeout: TimeInterval = 20, limit: Int = AlkuGramService.answerLimit,
                        completion: @escaping (Result<Answer, Failure>) -> Void) {
        let end = { result in DispatchQueue.main.async { completion(result) } }
        guard isOpen else { return end(.failure(.switchedOff)) }
        let isClean = ([path] + headers.flatMap { [$0.key, $0.value] }).allSatisfy { $0.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 } }
        guard path.hasPrefix("/"), isClean, let url = URL(string: base + path) else { return end(.failure(.invalid)) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.json(body)
        }
        guard AlkuGramExchange(limit: limit, end: end).start(request, network: network(), timeout: timeout) else { return end(.failure(.network("No network"))) }
    }

    public func object(_ method: String, _ path: String, body: [String: Any]? = nil, completion: @escaping (Result<[String: Any], Failure>) -> Void) {
        request(method, path, body: body) { result in
            completion(result.flatMap { answer in
                if (200 ..< 300).contains(answer.status) { return .success(answer.object) }
                let detail = (answer.object["detail"] as? String ?? "").unicodeScalars.filter { $0.value >= 32 }.prefix(200)
                return .failure(.refused(answer.status, String(String.UnicodeScalarView(detail))))
            })
        }
    }
}

private final class AlkuGramExchange {
    private let limit: Int, end: (Result<AlkuGramService.Answer, AlkuGramService.Failure>) -> Void
    private let lock = NSLock()
    private var session: URLSession?, status: Int?, headers: [String: String] = [:], body = Data(), isTooLong = false

    init(limit: Int, end: @escaping (Result<AlkuGramService.Answer, AlkuGramService.Failure>) -> Void) { (self.limit, self.end) = (limit, end) }

    func start(_ request: URLRequest, network: PlatformNetwork, timeout: TimeInterval) -> Bool {
        let configuration = URLSessionConfiguration.ephemeral
        (configuration.urlCache, configuration.httpCookieStorage, configuration.httpShouldSetCookies, configuration.urlCredentialStorage) = (nil, nil, false, nil)
        configuration.timeoutIntervalForResource = timeout
        var handlers = PlatformSessionHandlers()
        handlers.respond = { [self] in accept($0) }
        handlers.receive = { [self] in receive($0) }
        handlers.complete = { [self] in finish($0) }
        guard let session = network.session(configuration, handlers: handlers) else { return false }
        lock.withLock { self.session = session }
        session.dataTask(with: request).resume()
        return true
    }

    private func accept(_ response: URLResponse) -> Bool {
        guard let response = response as? HTTPURLResponse else { return false }
        return lock.withLock {
            status = response.statusCode
            for case let (name as String, value as String) in response.allHeaderFields { headers[name.lowercased()] = value }
            isTooLong = response.expectedContentLength > limit
            return !isTooLong
        }
    }

    private func receive(_ data: Data) -> Bool {
        lock.withLock {
            isTooLong = data.count > limit - body.count
            if !isTooLong { body.append(data) }
            return !isTooLong
        }
    }

    private func finish(_ error: Error?) {
        let (session, result) = lock.withLock { () -> (URLSession?, Result<AlkuGramService.Answer, AlkuGramService.Failure>) in
            defer { self.session = nil }
            if isTooLong { return (self.session, .failure(.invalid)) }
            if let error { return (self.session, .failure(.network(error.localizedDescription))) }
            return (self.session, status.map { .success(.init(status: $0, headers: headers, body: body)) } ?? .failure(.invalid))
        }
        session?.finishTasksAndInvalidate()
        if session != nil { end(result) }
    }
}
