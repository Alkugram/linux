import AlkuLoom
import Foundation
#if canImport(Glibc)
import Glibc
#endif

public struct McpError: LocalizedError, Equatable {
    /// For AI tools: always English.
    public let message: String
    private let russian: String?
    /// `russian`: the same for the settings page, where the user reads it.
    public init(_ message: String, _ russian: String? = nil) { self.message = message; self.russian = russian }
    public var shown: String { alkuL(russian ?? message, message) }
    public var errorDescription: String? { message }
}

/// The wire between `alkugram --mcp` and the running app: a Unix socket only this user can reach. One connection carries
/// one JSON line each way, as on the Mac: `{"op": "tools" | "call", "client", "name", "arguments"}` and
/// `{"ok": true, "result"}` or `{"ok": false, "error"}`. Nothing listens on the network.
public enum McpSocket {
    /// Bytes of one line. Arguments are short texts; an answer may carry a hundred long messages.
    public static let requestLimit = 1 << 20, replyLimit = 16 << 20

    /// `$XDG_RUNTIME_DIR/alkugram/mcp.sock`. Without that folder there is no place only this user can read: no server then.
    public static func path(_ environment: [String: String] = ProcessInfo.processInfo.environment) throws -> String {
        guard let base = environment["XDG_RUNTIME_DIR"], base.hasPrefix("/") else {
            throw McpError("XDG_RUNTIME_DIR is not set, so there is no private place for the socket.",
                           "Не задана переменная XDG_RUNTIME_DIR: для сокета нет места, закрытого от других пользователей.")
        }
        return (base.hasSuffix("/") ? String(base.dropLast()) : base) + "/alkugram/mcp.sock"
    }

    static func status(_ path: String) -> stat? {
        var info = stat()
        return lstat(path, &info) == 0 ? info : nil
    }

    /// Makes the socket's folder: this user's own, 0700, and no link to somewhere else.
    static func prepareFolder(_ path: String) throws {
        let folder = (path as NSString).deletingLastPathComponent
        if mkdir(folder, 0o700) != 0, errno != EEXIST {
            let reason = String(cString: strerror(errno))
            throw McpError("The folder \(folder) can't be made: \(reason).", "Не удалось создать папку \(folder): \(reason).")
        }
        try checkFolder(folder)
        guard chmod(folder, 0o700) == 0, let info = status(folder), info.st_mode & 0o777 == 0o700 else { throw McpError("\(folder) can't be closed to others.", "Папку \(folder) не удалось закрыть от других пользователей.") }
    }

    static func checkFolder(_ folder: String) throws {
        guard let info = status(folder), info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { throw McpError("\(folder) is not a folder of this user.", "Папка \(folder) принадлежит не этому пользователю.") }
    }

    /// The user at the other end, as the kernel says (SO_PEERCRED: pid, uid, gid).
    public static func peerUid(_ fd: Int32) -> UInt32? {
        var credentials: (Int32, UInt32, UInt32) = (0, .max, .max)
        var size = socklen_t(MemoryLayout.size(ofValue: credentials))
        guard getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &credentials, &size) == 0, size == 12 else { return nil }
        return credentials.1
    }

    static func open() throws -> Int32 {
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        guard fd >= 0 else {
            let reason = String(cString: strerror(errno))
            throw McpError("No socket: \(reason).", "Сокет не создан: \(reason).")
        }
        return fd
    }

    /// Runs `connect` or `bind` with the path's address.
    static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { throw McpError("The socket's path is too long.", "Путь к сокету слишком длинный.") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }

    static func connect(_ path: String) throws -> Int32 {
        let fd = try open()
        do {
            guard try withAddress(path, { Glibc.connect(fd, $0, $1) }) == 0 else { throw McpError("AlkuGram isn't running, or MCP is off (Settings ▸ AlkuGram ▸ MCP for AI).") }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    // MARK: Lines

    /// Waits for `events` until `deadline` (seconds of `now`).
    private static func wait(_ fd: Int32, _ events: Int32, until deadline: Double) -> Bool {
        while true {
            let left = deadline - now
            guard left > 0 else { return false }
            var item = pollfd(fd: fd, events: Int16(events), revents: 0)
            let count = poll(&item, 1, Int32(min(left * 1000, 60_000).rounded(.up)))
            if count > 0 { return true }
            if count < 0, errno != EINTR { return false }
        }
    }

    static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// The other side has gone: nobody will read an answer.
    static func isGone(_ fd: Int32) -> Bool {
        var item = pollfd(fd: fd, events: 0, revents: 0)
        return poll(&item, 1, 0) > 0 && Int32(item.revents) & (POLLHUP | POLLERR | POLLNVAL) != 0
    }

    /// One line, at most `limit` bytes, all of it within `timeout` seconds. `end` is the text for a connection that closed first.
    static func readLine(_ fd: Int32, limit: Int, timeout: Double, end: String = "The connection closed.") throws -> Data {
        let deadline = now + timeout
        var result = Data(), buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            guard wait(fd, POLLIN, until: deadline) else { throw McpError("AlkuGram didn't answer in time (it may be waiting for a confirmation in the app).") }
            let count = recv(fd, &buffer, buffer.count, 0)
            if count < 0, errno == EINTR || errno == EAGAIN { continue }
            guard count > 0 else { throw McpError(end) }
            let mark = buffer[0..<count].firstIndex(of: 10)
            guard result.count + (mark ?? count) <= limit else { throw McpError("The line is longer than \(limit) bytes.") }
            result.append(contentsOf: buffer[0..<(mark ?? count)])
            if mark != nil { return result }
        }
    }

    /// Without SIGPIPE: the other side may be gone.
    static func write(_ fd: Int32, _ data: Data, timeout: Double) throws {
        let deadline = now + timeout
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < raw.count {
                guard wait(fd, POLLOUT, until: deadline) else { throw McpError("The other side does not read.") }
                let count = send(fd, raw.baseAddress! + offset, raw.count - offset, Int32(MSG_NOSIGNAL) | Int32(MSG_DONTWAIT))
                if count < 0, errno == EINTR || errno == EAGAIN { continue }
                guard count > 0 else { throw McpError("The connection closed.") }
                offset += count
            }
        }
    }

    static func line(_ object: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else { throw McpError("Not JSON.") }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) + [10]
    }

    // MARK: `alkugram --mcp`

    /// Sends one request to the app and waits for its answer. The app must be this user's.
    public static func exchange(_ request: [String: Any], path: String, timeout: Double, hold: McpHold? = nil) throws -> [String: Any] {
        let data = try line(request)
        guard data.count <= requestLimit else { throw McpError("The arguments are longer than \(requestLimit) bytes.") }
        let fd = try connect(path)
        hold?.take(fd)
        defer { hold?.take(nil); close(fd) }
        guard peerUid(fd) == getuid() else { throw McpError("The program at AlkuGram's socket belongs to another user.") }
        var end = "AlkuGram closed before it answered."
        // A refusal may have come before all of the request was taken: it still waits to be read.
        do { try write(fd, data, timeout: 10) } catch { guard isGone(fd) else { throw error }; end = "AlkuGram closed the connection." }
        let answer = try readLine(fd, limit: replyLimit, timeout: timeout, end: end)
        guard let object = try? JSONSerialization.jsonObject(with: answer) as? [String: Any] else { throw McpError("AlkuGram's answer is not JSON.") }
        return object
    }
}

/// A request under way, to give up: the app sees the connection close and takes its question away.
public final class McpHold: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32?, isCancelled = false

    func take(_ fd: Int32?) {
        lock.withLock {
            self.fd = fd
            if isCancelled, let fd { shutdown(fd, Int32(SHUT_RDWR)) }
        }
    }

    public func cancel() {
        lock.withLock {
            isCancelled = true
            if let fd { shutdown(fd, Int32(SHUT_RDWR)) }
        }
    }
}
