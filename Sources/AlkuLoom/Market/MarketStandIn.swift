import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// A web server on 127.0.0.1 with invented answers, in place of the markets and explorers: for demo mode and tests.
/// `MarketService.local(port:)` are its addresses; a path starts with the site's name ("/portals/collections").
public final class MarketStandIn {
    public struct Request {
        public var method = "", path = "", query: [String: String] = [:], headers: [String: String] = [:], body = Data()
        public var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
    }
    public struct Reply {
        var status = 200, headers: [String: String] = [:], body = Data()
        public init(_ json: Any) { body = (try? JSONSerialization.data(withJSONObject: json, options: .fragmentsAllowed)) ?? Data() }
        public init(status: Int = 200, headers: [String: String] = [:], text: String = "") { (self.status, self.headers, body) = (status, headers, Data(text.utf8)) }
    }

    public let port: UInt16
    private let listener: Int32
    private let lock = NSLock()
    private var requests: [Request] = [], answer: (Request) -> Reply
    /// Everything asked so far.
    public var seen: [Request] { lock.withLock { requests } }
    public func reply(_ answer: @escaping (Request) -> Reply) { lock.withLock { self.answer = answer } }

    public init(_ answer: @escaping (Request) -> Reply) throws {
        self.answer = answer
        let listener = socket(AF_INET, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        self.listener = listener
        var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7f000001).bigEndian
        let bound = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) == 0 && listen(listener, 16) == 0 && getsockname(listener, $0, &size) == 0 } }
        guard bound else { close(listener); throw POSIXError(.EADDRNOTAVAIL) }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                defer { close(client) }
                guard let request = Self.read(client), let self else { continue }
                let answer = self.lock.withLock { self.requests.append(request); return self.answer }
                let reply = answer(request)
                let head = "HTTP/1.1 \(reply.status) Answer\r\n" + reply.headers.map { "\($0.key): \($0.value)\r\n" }.joined() + "Content-Length: \(reply.body.count)\r\nConnection: close\r\n\r\n"
                let bytes = Array(head.utf8) + reply.body
                var sent = 0
                while sent < bytes.count {
                    let count = bytes[sent...].withUnsafeBytes { send(client, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL)) }
                    if count <= 0 { break }
                    sent += count
                }
            }
        }
    }

    deinit { shutdown(listener, Int32(SHUT_RDWR)); close(listener) }

    private static func read(_ client: Int32) -> Request? {
        var data = Data(), buffer = [UInt8](repeating: 0, count: 16384), end: Range<Data.Index>?
        func more() -> Bool {
            let count = recv(client, &buffer, buffer.count, 0)
            if count > 0 { data.append(contentsOf: buffer[0..<count]) }
            return count > 0 && data.count < 1 << 20
        }
        while end == nil { guard more() else { return nil }; end = data.range(of: Data("\r\n\r\n".utf8)) }
        guard let end else { return nil }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n"), first = lines[0].split(separator: " ")
        guard first.count == 3, let url = URLComponents(string: String(first[1])) else { return nil }
        var request = Request(method: String(first[0]), path: url.path)
        for item in url.queryItems ?? [] { request.query[item.name] = item.value }
        for line in lines.dropFirst() { if let colon = line.firstIndex(of: ":") { request.headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces) } }
        let length = Int(request.headers["content-length"] ?? "") ?? 0
        while data.count - end.upperBound < length { guard more() else { return nil } }
        request.body = Data(data[end.upperBound...])
        return request
    }
}
