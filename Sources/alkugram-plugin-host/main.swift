import AlkuPluginKit
import CAlkuPlugins
import Foundation
import Glibc

// The process of one plugin (docs/plugins.md). The client starts it with its pipes as standard input and output:
//   alkugram-plugin-host js|python     runs a plugin
//   alkugram-plugin-host --probe       says what the cage lets through (tests)
// It locks itself in before it reads the plugin's code. Everything happens on this one thread.

let output = alkubox_enter()
guard output >= 0 else { _exit(Int32(ALKUBOX_NO_CAGE)) }

/// A message to the client. Waits while the pipe is full, which is how the client slows a flood down.
func send(_ message: [String: Any]) { send(line: PluginPipe.line(message)) }
func send(line: Data) {
    line.withUnsafeBytes { bytes in
        var done = 0
        while done < bytes.count {
            let count = write(output, bytes.baseAddress! + done, bytes.count - done)
            if count < 0, errno == EINTR { continue }
            if count <= 0 { _exit(0) } // the client is gone
            done += count
        }
    }
}

/// What runs the plugin's code: JavaScript or Python.
protocol Engine: AnyObject {
    /// Called before the cage closes: whatever needs a file must be read now. Returns why it cannot work.
    func prepare() -> String?
    /// Runs the plugin's source; why it failed, or nil.
    func load(source: String, id: String, storage: [String: Any], russian: Bool) -> String?
    func handle(_ message: [String: Any])
    func timer(_ id: Int)
}

struct Timers {
    private var due: [Int: Double] = [:]
    static var now: Double { var t = timespec(); clock_gettime(CLOCK_MONOTONIC, &t); return Double(t.tv_sec) * 1000 + Double(t.tv_nsec) / 1_000_000 }
    /// False when there are too many.
    mutating func add(_ id: Int, after milliseconds: Double) -> Bool {
        guard due.count < 2000 else { return false }
        due[id] = Self.now + milliseconds
        return true
    }
    mutating func remove(_ id: Int) { due[id] = nil }
    var wait: Int32 { due.values.min().map { Int32(min(60_000, max(0, ($0 - Self.now).rounded(.up)))) } ?? -1 }
    mutating func next() -> Int? {
        let now = Self.now
        guard let first = due.min(by: { ($0.value, $0.key) < ($1.value, $1.key) }), first.value <= now else { return nil }
        due[first.key] = nil
        return first.key
    }
}
var timers = Timers()

/// The client's messages, read one by one; a plugin waiting for an answer (Python's `requests`) looks for it here too.
struct Inbox {
    private var lines = PluginPipe.Lines()
    private var ready: [[String: Any]] = []
    /// False after `wait` milliseconds without a message (-1: no limit).
    mutating func fill(wait: Int32) -> Bool {
        if !ready.isEmpty { return true }
        var file = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        guard poll(&file, 1, wait) > 0 else { return false }
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = read(STDIN_FILENO, &buffer, buffer.count)
        if count < 0, errno == EINTR { return false }
        guard count > 0, let found = lines.add(Data(buffer[0..<count])) else { _exit(0) }
        ready += found.compactMap { PluginPipe.object($0) }
        return !ready.isEmpty
    }
    mutating func take() -> [String: Any]? { ready.isEmpty ? nil : ready.removeFirst() }
    mutating func take(where match: ([String: Any]) -> Bool) -> [String: Any]? { ready.firstIndex(where: match).map { ready.remove(at: $0) } }
    mutating func more(wait: Int32) { let kept = ready; ready = []; _ = fill(wait: wait); ready = kept + ready }
}
var inbox = Inbox()

let mode = CommandLine.arguments.dropFirst().first ?? ""
let engine: Engine = mode == "python" ? PythonEngine() : JavaScriptEngine()
if let problem = engine.prepare() {
    send(["ev": "failed", "engine": true, "error": problem])
    _exit(Int32(ALKUBOX_NO_ENGINE))
}
guard alkubox_watch(PluginLimits.memory) == 0, alkubox_lock() == 0 else { _exit(Int32(ALKUBOX_NO_CAGE)) }
if mode == "--probe" {
    send(["ev": "probe", "through": String(cString: alkubox_probe()), "environment": Array(ProcessInfo.processInfo.environment.keys)])
    _exit(0)
}

while true {
    _ = inbox.fill(wait: timers.wait)
    while let message = inbox.take() {
        if message["op"] as? String == "load" {
            let error = engine.load(source: message["source"] as? String ?? "", id: message["id"] as? String ?? "", storage: message["storage"] as? [String: Any] ?? [:],
                                    russian: message["language"] as? String == "ru")
            send(error.map { ["ev": "failed", "error": $0] } ?? ["ev": "ready"])
        } else {
            engine.handle(message)
        }
    }
    // One at a time: the client's messages come between them.
    if let id = timers.next() { engine.timer(id) }
}
