import Foundation
import Glibc

/// One question from an AI tool, held open until it is answered or the tool goes away.
public final class McpCall: @unchecked Sendable {
    public let request: [String: Any]
    private let lock = NSLock(), ready = DispatchSemaphore(value: 0)
    private var answer: Data?
    private var gone = false
    private var onGone: (() -> Void)?

    init(_ request: [String: Any]) { self.request = request }

    /// Runs on the main queue once nobody waits for the answer any more (the tool ended, or the server stops).
    public func whenGone(_ body: @escaping () -> Void) {
        lock.lock()
        let now = gone
        if !now { onGone = body }
        lock.unlock()
        if now { DispatchQueue.main.async(execute: body) }
    }

    /// The first answer counts.
    public func reply(_ object: [String: Any]) {
        let data = (try? McpSocket.line(object)) ?? Data("{\"ok\":false,\"error\":\"The result is not JSON.\"}\n".utf8)
        lock.withLock {
            guard answer == nil else { return }
            answer = data.count <= McpSocket.replyLimit ? data : Data("{\"ok\":false,\"error\":\"The result is too large: ask for less.\"}\n".utf8)
            onGone = nil
        }
        ready.signal()
    }

    /// On the connection's thread: the answer, or nil when the other side left first.
    func wait(_ fd: Int32) -> Data? {
        while ready.wait(timeout: .now() + 0.2) == .timedOut {
            if McpSocket.isGone(fd) { leave(); return nil }
        }
        return lock.withLock { answer }
    }

    func leave() {
        lock.lock()
        let body = answer == nil ? onGone : nil
        gone = true
        onGone = nil
        lock.unlock()
        if let body { DispatchQueue.main.async(execute: body) }
    }
}

/// The app's side of the socket. Answers only this user's programs; `handler` runs on the main queue.
public final class McpListener: @unchecked Sendable {
    public let path: String
    private let peer: (Int32) -> UInt32?, handler: (McpCall) -> Void
    /// Connections at a time; more are told to come later.
    public var limit = 64
    /// How long a program may take to say what it wants.
    public var patience = 10.0
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private var inode: ino_t = 0
    private var open: [ObjectIdentifier: McpCall] = [:]
    private var count = 0
    private var stopped = true

    /// `peer` is who is at the other end (tests make it another user).
    public init(path: String, peer: @escaping (Int32) -> UInt32? = McpSocket.peerUid, handler: @escaping (McpCall) -> Void) {
        self.path = path
        self.peer = peer
        self.handler = handler
    }

    public var isRunning: Bool { source != nil }

    public func start() throws {
        guard source == nil else { return }
        try McpSocket.prepareFolder(path)
        if let old = McpSocket.status(path) {
            guard old.st_mode & S_IFMT == S_IFSOCK, old.st_uid == getuid() else { throw McpError("\(path) is in the way.", "На месте сокета лежит другой файл: \(path).") }
            // One left by a copy that ended goes; one that answers belongs to another copy.
            if let other = try? McpSocket.connect(path) { close(other); throw McpError("Another copy of AlkuGram serves MCP already.", "MCP уже работает в другой копии AlkuGram.") }
        }
        // Made under another name and moved there closed: at no moment can anyone else connect.
        let fd = try McpSocket.open(), draft = path + ".\(getpid())"
        unlink(draft)
        guard try McpSocket.withAddress(draft, { bind(fd, $0, $1) }) == 0, chmod(draft, 0o600) == 0, listen(fd, 64) == 0, rename(draft, path) == 0 else {
            let reason = String(cString: strerror(errno))
            close(fd)
            unlink(draft)
            throw McpError("The socket can't be made: \(reason).", "Не удалось создать сокет: \(reason).")
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        inode = McpSocket.status(path)?.st_ino ?? 0
        lock.withLock { stopped = false }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "alkugram.mcp.accept"))
        source.setEventHandler { [weak self] in self?.accept(fd) }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    /// Ends the server: whoever waits is told so, and nothing they asked for happens any more.
    public func stop(_ why: String = "MCP was switched off in AlkuGram.") {
        guard let source else { return }
        self.source = nil
        source.cancel()
        // Only the socket made here: another copy may have put its own there since.
        if let now = McpSocket.status(path), now.st_ino == inode { unlink(path) }
        let waiting = lock.withLock { () -> [McpCall] in
            stopped = true
            return Array(open.values)
        }
        for call in waiting { call.leave(); call.reply(["ok": false, "error": why]) }
    }

    private func accept(_ listener: Int32) {
        let fd = Glibc.accept(listener, nil, nil)
        guard fd >= 0 else {
            // Out of files: the source would fire at once again.
            if errno == EMFILE || errno == ENFILE { usleep(100_000) }
            return
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        // Another user's program learns nothing, not even that this is AlkuGram.
        guard peer(fd) == getuid() else { close(fd); return }
        let room = lock.withLock { () -> Bool in
            guard !stopped, count < limit else { return false }
            count += 1
            return true
        }
        guard room else {
            try? McpSocket.write(fd, Data("{\"ok\":false,\"error\":\"AlkuGram is busy with other calls. Try again later.\"}\n".utf8), timeout: 0.2)
            close(fd)
            return
        }
        // A thread each: one may wait for the user for minutes, and would hold up the shared ones.
        Thread.detachNewThread { [self] in
            defer { close(fd); lock.withLock { count -= 1 } }
            serve(fd)
        }
    }

    private func serve(_ fd: Int32) {
        func refuse(_ why: String) { if let line = try? McpSocket.line(["ok": false, "error": why]) { try? McpSocket.write(fd, line, timeout: 2) } }
        let line: Data
        do { line = try McpSocket.readLine(fd, limit: McpSocket.requestLimit, timeout: patience) } catch { refuse("Bad request: \(error.localizedDescription)"); return }
        guard let request = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { refuse("Bad request: not a JSON object."); return }
        let call = McpCall(request)
        let isOpen = lock.withLock { () -> Bool in
            if !stopped { open[ObjectIdentifier(call)] = call }
            return !stopped
        }
        guard isOpen else { refuse("MCP was switched off in AlkuGram."); return }
        defer { lock.withLock { open[ObjectIdentifier(call)] = nil } }
        DispatchQueue.main.async { [handler] in handler(call) }
        if let answer = call.wait(fd) { try? McpSocket.write(fd, answer, timeout: 30) }
    }
}
