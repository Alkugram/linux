import AlkuPluginKit
import CAlkuFetch
import Foundation

/// `fetch` and `requests`: the client asks for the plugin, which has no network of its own.
final class PluginNetwork {
    /// Tests talk to a server on this computer.
    var allowsLocal = false
    private var running = 0
    nonisolated(unsafe) private let cancelled = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    private let queue = DispatchQueue(label: "alkugram.plugin.fetch", attributes: .concurrent)
    static let bodyLimit = 8 << 20

    init() { cancelled.initialize(to: 0) }
    // `cancelled` stays allocated: a request on its way still looks at it.

    /// The plugin is gone: its requests end.
    func cancel() { cancelled.pointee = 1 }

    /// `done` (main thread) gets what the plugin is answered: status, url, headers and text, or error.
    func fetch(_ request: [String: Any], done: @escaping ([String: Any]) -> Void) {
        guard running < 6 else { done(["error": "Too many requests at once"]); return }
        let url = request["url"] as? String ?? "", method = (request["method"] as? String ?? "GET").uppercased()
        guard let parts = URLComponents(string: url), ["http", "https"].contains(parts.scheme?.lowercased()), parts.host?.isEmpty == false, url.utf8.count <= 16384, !Self.breaksLine(url) else {
            done(["error": "Invalid URL: \(url.prefix(200))"])
            return
        }
        guard (1...16).contains(method.count), method.allSatisfy({ $0.isASCII && $0.isLetter }) else { done(["error": "Invalid method"]); return }
        var headers: [String] = []
        for (name, value) in request["headers"] as? [String: Any] ?? [:] {
            let line = "\(name): \(value)"
            guard !name.isEmpty, !name.contains(":"), !Self.breaksLine(line) else { done(["error": "Invalid header"]); return }
            headers.append(line)
        }
        let body = (request["body"] as? String).map { Array($0.utf8) }
        let time = min(60_000, max(1000, (request["timeout"] as? NSNumber)?.doubleValue ?? 20_000))
        running += 1
        let lines = headers
        nonisolated(unsafe) let cancelled = cancelled
        queue.async { [allowsLocal] in
            let answer = Self.run(url: url, method: method, headers: lines, body: body, time: Int(time), local: allowsLocal, cancelled: cancelled)
            DispatchQueue.main.async { self.running -= 1; done(answer) }
        }
    }

    private static func breaksLine(_ text: String) -> Bool { text.unicodeScalars.contains { $0.value < 32 || $0.value == 127 } }

    private static func run(url: String, method: String, headers: [String], body: [UInt8]?, time: Int, local: Bool, cancelled: UnsafePointer<Int32>) -> [String: Any] {
        var pointers = headers.map { UnsafePointer(strdup($0)) }
        pointers.append(nil)
        defer { for pointer in pointers { free(UnsafeMutableRawPointer(mutating: pointer)) } }
        var answer = alkufetch_answer()
        (body ?? []).withUnsafeBytes { bytes in
            url.withCString { url in
                method.withCString { method in
                    // An empty body is still one.
                    "".withCString { empty in
                        var request = alkufetch_request()
                        request.url = url
                        request.method = method
                        request.body = body == nil ? nil : bytes.baseAddress?.assumingMemoryBound(to: CChar.self) ?? empty
                        request.body_length = bytes.count
                        request.limit = bodyLimit
                        request.timeout_ms = time
                        request.allow_local = local ? 1 : 0
                        request.cancelled = cancelled
                        pointers.withUnsafeBufferPointer { list in
                            request.headers = list.baseAddress
                            alkufetch_run(&request, &answer)
                        }
                    }
                }
            }
        }
        defer { alkufetch_free(&answer) }
        if let error = answer.error { return ["error": String(cString: error)] }
        var named: [String: String] = [:]
        for line in String(decoding: UnsafeRawBufferPointer(start: answer.headers, count: answer.headers.map { strlen($0) } ?? 0), as: UTF8.self).split(whereSeparator: \.isNewline).dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            named[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return ["status": answer.status, "url": answer.url.map { String(cString: $0) } ?? url, "headers": named,
                "text": String(decoding: UnsafeRawBufferPointer(start: answer.body, count: answer.body_length), as: UTF8.self)]
    }

    static func isPublic(_ address: UnsafePointer<sockaddr>) -> Bool { alkufetch_is_public(address) != 0 }
}
