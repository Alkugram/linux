import Foundation

/// A small HTTP server on 127.0.0.1 in place of AlkuGram's, for tests and the demo. It writes down what it was asked.
public final class AlkuGramStandIn: @unchecked Sendable {
    public struct Request {
        public var method: String, path: String
        /// By lowercase name.
        public var headers: [String: String]
        public var body: Data
        public var object: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
    }
    public struct Reply {
        public var status: Int, headers: [String: String], body: Data
        public init(_ status: Int, _ json: Any? = nil, headers: [String: String] = [:]) {
            self.status = status
            self.headers = headers
            body = json.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        }
    }

    public let port: UInt16
    private let socket: Int32
    private let lock = NSLock()
    private var log: [Request] = []
    private var answer: (Request) -> Reply

    public var requests: [Request] { lock.lock(); defer { lock.unlock() }; return log }

    /// `answer` runs on the server's own thread, one request at a time.
    public init?(_ answer: @escaping (Request) -> Reply) {
        self.answer = answer
        socket = Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
        let socket = socket
        let port = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer -> UInt16? in
                guard socket >= 0, bind(socket, pointer, size) == 0, listen(socket, 16) == 0, getsockname(socket, pointer, &size) == 0 else { return nil }
                return pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
            }
        }
        guard let port else { if socket >= 0 { close(socket) }; return nil }
        self.port = port
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(socket, nil, nil)
                guard client >= 0 else { return }
                self?.serve(client)
                close(client)
            }
        }
    }

    deinit { stop() }
    public func stop() { shutdown(socket, Int32(SHUT_RDWR)) }

    private func serve(_ client: Int32) {
        var data = Data(), end: Range<Data.Index>?
        func more() -> Bool {
            var bytes = [UInt8](repeating: 0, count: 65536)
            let count = read(client, &bytes, bytes.count)
            if count > 0 { data.append(contentsOf: bytes[0..<count]) }
            return count > 0
        }
        while end == nil { guard more() else { return }; end = data.range(of: Data("\r\n\r\n".utf8)) }
        let lines = String(decoding: data[..<end!.lowerBound], as: UTF8.self).components(separatedBy: "\r\n"), first = lines[0].components(separatedBy: " ")
        guard first.count == 3 else { return }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "") ?? 0
        while data.count - end!.upperBound < length { guard more() else { return } }
        let request = Request(method: first[0], path: first[1], headers: headers, body: Data(data[end!.upperBound...]))
        lock.lock()
        log.append(request)
        lock.unlock()
        let reply = answer(request)
        var out = Data("HTTP/1.1 \(reply.status) Answer\r\nContent-Length: \(reply.body.count)\r\nConnection: close\r\n".utf8)
        for (name, value) in reply.headers { out.append(Data("\(name): \(value)\r\n".utf8)) }
        out.append(Data("\r\n".utf8))
        out.append(reply.body)
        out.withUnsafeBytes { bytes in
            var done = 0
            while done < bytes.count {
                let count = send(client, bytes.baseAddress! + done, bytes.count - done, Int32(MSG_NOSIGNAL))
                guard count > 0 else { return }
                done += count
            }
        }
    }
}
