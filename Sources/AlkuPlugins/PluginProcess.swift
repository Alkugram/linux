import AlkuPluginKit
import CAlkuFetch
import Foundation
import Glibc

/// A plugin's process, from the client's side. `onMessage` and `onEnd` are called on the main thread, `onEnd` once and last.
final class PluginProcess {
    enum End: Equatable {
        /// One call took too long, or the process stopped answering.
        case hung
        case memory
        /// The cage could not be closed, so the plugin did not run.
        case cage
        /// JavaScriptCore is missing; the "failed" message before this says what.
        case engine
        case crashed
        /// The client ended it.
        case stopped
        /// alkugram-plugin-host is not there or does not start.
        case missing(String)
    }

    // Not Foundation's Process: it watches a file it left in the child, which the cage closes, and then waits for that child alone.
    private var pid: pid_t = 0, input: Int32 = -1
    private let writing = DispatchQueue(label: "alkugram.plugin.write")
    private let lock = NSLock()
    private var waiting = 0, isStopped = false, isHung = false
    var onMessage: (([String: Any]) -> Void)?
    var onEnd: ((End) -> Void)?

    /// The host program: ALKUGRAM_PLUGIN_HOST, or beside this one.
    static var hostURL: URL {
        if let path = ProcessInfo.processInfo.environment["ALKUGRAM_PLUGIN_HOST"], !path.isEmpty { return URL(fileURLWithPath: path) }
        return URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent(PluginPipe.hostName)
    }

    func start(isPython: Bool, host: URL) {
        signal(SIGPIPE, SIG_IGN) // a write to a process that is gone is an error, not the end of the client
        var toChild: [Int32] = [-1, -1], fromChild: [Int32] = [-1, -1]
        guard alkufetch_pipe(&toChild) == 0, alkufetch_pipe(&fromChild) == 0 else { fail(host, errno); return }
        input = toChild[1]
        var files = posix_spawn_file_actions_t(), attributes = posix_spawnattr_t(), none = sigset_t()
        posix_spawn_file_actions_init(&files)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&files); posix_spawnattr_destroy(&attributes); close(toChild[0]); close(fromChild[1]) }
        posix_spawn_file_actions_adddup2(&files, toChild[0], 0)
        posix_spawn_file_actions_adddup2(&files, fromChild[1], 1)
        posix_spawn_file_actions_addopen(&files, 2, "/dev/null", O_WRONLY, 0)
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGMASK))
        // Nothing of the client's environment but what the loader needs, the language and the time zone.
        let environment = ProcessInfo.processInfo.environment.filter { ["LANG", "TZ", "LD_LIBRARY_PATH"].contains($0.key) }.map { "\($0.key)=\($0.value)" }
        var arguments = [host.path, isPython ? "python" : "js"].map { strdup($0) } + [nil], variables = environment.map { strdup($0) } + [nil]
        defer { for text in arguments + variables { free(text) } }
        var child: pid_t = 0
        let problem = posix_spawn(&child, host.path, &files, &attributes, &arguments, &variables)
        guard problem == 0 else { close(fromChild[0]); fail(host, problem); return }
        pid = child
        // Keeps itself until the process is gone.
        let thread = Thread { [self, file = fromChild[0]] in
            read(file, child)
            // Nothing more to hear: it ended, or closed its side, which no plugin can.
            var status: Int32 = 0
            while waitpid(child, &status, 0) < 0, errno == EINTR {}
            lock.withLock { pid = 0 }
            close(file)
            DispatchQueue.main.async { self.finish(status) }
        }
        thread.stackSize = 1 << 20
        thread.start()
    }

    private func fail(_ host: URL, _ problem: Int32) {
        let text = "\(host.path): \(String(cString: strerror(problem)))"
        DispatchQueue.main.async { self.end(.missing(text)) }
    }

    /// On the reader's thread. A plugin that says more than the client should hear waits: at most 300 messages at once and 100 a
    /// second after that, and never more than 32 the main thread has not seen.
    private func read(_ file: Int32, _ child: pid_t) {
        var lines = PluginPipe.Lines(), allowance = 300.0, last = Date()
        let seen = DispatchSemaphore(value: 32)
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = Glibc.read(file, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            guard let found = lines.add(Data(buffer[0..<count])) else { hang(); return }
            for line in found {
                guard let message = PluginPipe.object(line) else { continue }
                let now = Date()
                allowance = min(300, allowance + now.timeIntervalSince(last) * 100) - 1
                last = now
                if allowance < 0 {
                    // What a flood left behind when its process ended is not worth the minute it would take.
                    var info = siginfo_t()
                    if waitid(P_PID, id_t(child), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_signo != 0 { return }
                    Thread.sleep(forTimeInterval: 0.01)
                }
                seen.wait()
                DispatchQueue.main.async { [weak self] in
                    self?.onMessage?(message)
                    seen.signal()
                }
            }
        }
    }

    func send(_ message: [String: Any]) {
        let line = PluginPipe.line(message)
        lock.lock()
        waiting += line.count
        let isTooMuch = waiting > 2 * PluginPipe.lineLimit
        lock.unlock()
        // It does not read what it is sent.
        if isTooMuch { hang(); return }
        writing.async { [self] in
            line.withUnsafeBytes { bytes in
                var done = 0
                while done < bytes.count, input >= 0 {
                    let count = write(input, bytes.baseAddress! + done, bytes.count - done)
                    if count < 0, errno == EINTR { continue }
                    if count <= 0 { break } // it is gone
                    done += count
                }
            }
            lock.withLock { waiting -= line.count }
        }
    }

    func stop() {
        lock.withLock { isStopped = true }
        kill()
    }

    /// Ends a process that does not answer.
    func hang() {
        lock.withLock { isHung = true }
        kill()
    }

    /// Under the lock, so that the number is not another process's by now.
    private func kill() { lock.withLock { if pid > 0 { _ = Glibc.kill(pid, SIGKILL) } } }

    private func finish(_ status: Int32) {
        writing.async { [self] in close(input); input = -1 }
        let flags = lock.withLock { (isStopped, isHung) }
        if flags.0 { end(.stopped); return }
        if flags.1 { end(.hung); return }
        guard status & 0x7f == 0 else { end(.crashed); return }
        switch (status >> 8) & 0xff {
        case 75: end(.hung)
        case 76: end(.memory)
        case 77: end(.cage)
        case 78: end(.engine)
        case 127: end(.missing("the program's libraries are missing"))
        default: end(.crashed)
        }
    }

    private func end(_ end: End) {
        let done = onEnd
        onMessage = nil
        onEnd = nil
        done?(end)
    }
}
