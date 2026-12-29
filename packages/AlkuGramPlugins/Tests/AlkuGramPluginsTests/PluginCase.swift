@testable import AlkuGramPlugins
@testable import AlkuPluginKit
import Foundation
import XCTest

class PluginCase: XCTestCase {
    typealias Sent = (place: PluginManager.Place, text: String, reply: Int64?)
    var plugins: PluginManager!, folder: URL!
    var toasts: [String] = [], copied: [String] = [], notes: [String] = [], dialogs: [String] = [], logs: [String] = [], sent: [Sent] = [], reactions: [String] = []
    var dialogAnswer: Any?, field: (chat: PluginChat, text: String)?

    static let person = PluginChat(id: 5, dialogId: 5, title: "Chat 5", kind: "private", isClosed: false)
    static let group = PluginChat(id: 8_589_934_601, dialogId: -1_000_000_000_009, title: "Chat 9", kind: "channel", isClosed: false)
    static let closed = PluginChat(id: 777_000, dialogId: 777_000, title: "Telegram", kind: "private", isClosed: true)

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("plugins-\(UUID().uuidString)")
        make()
    }

    func make() {
        plugins = PluginManager(folder: folder.appendingPathComponent("plugins"))
        plugins.interface = .init(toast: { [unowned self] in toasts.append("\($0): \($1)") },
                                  dialog: { [unowned self] name, kind, title, text, _, done in dialogs.append("\(name) \(kind) \(title) \(text)"); done(dialogAnswer) },
                                  copy: { [unowned self] in copied.append($0) }, notify: { [unowned self] in notes.append("\($0): \($1) — \($2)") },
                                  composer: { [unowned self] in field.map { place in (place.chat, place.text, { self.field?.text = $0 }) } },
                                  send: { [unowned self] place, text, reply, done in
                                      guard [.chat(5), .dialog(5)].contains(place) else { return done(.closed) }
                                      sent.append((place, text, reply))
                                      done(nil)
                                  }, react: { [unowned self] place, message, emoji, done in
                                      guard place == .chat(5) else { return done(.closed) }
                                      reactions.append("\(message) \(emoji)")
                                      done(nil)
                                  })
        plugins.log = { [unowned self] in logs.append($0) }
        plugins.start()
    }

    override func tearDown() {
        plugins?.stopAll()
        try? FileManager.default.removeItem(at: folder)
    }

    func wait(_ what: String, _ seconds: Double = 25, file: StaticString = #filePath, line: UInt = #line, _ done: () -> Bool) {
        let end = Date() + seconds
        while !done(), Date() < end { RunLoop.main.run(until: Date() + 0.01) }
        XCTAssertTrue(done(), "\(what); state: \(plugins.items().map { "\($0.info.id) on \($0.isEnabled) running \($0.isRunning) error \($0.error ?? "-")" }) logs: \(logs.suffix(5))", file: file, line: line)
    }

    @discardableResult
    func install(_ body: String, id: String = "t", header: String? = nil, runs: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> PluginManager.Offer {
        let source = header.map { $0 + body } ?? "// @name \(id)\n// @id \(id)\n" + body
        let offer = try XCTUnwrap(plugins.offer(source, from: "test"), file: file, line: line)
        XCTAssertTrue(plugins.install(offer, enable: true), file: file, line: line)
        if runs { wait("\(id) runs", file: file, line: line) { item(offer.info.id)?.isRunning == true } }
        return offer
    }
    func item(_ id: String = "t") -> PluginManager.Item? { plugins.items().first { $0.info.id == id } }
    func error(_ id: String = "t") -> String { item(id)?.error ?? "" }

    func outgoing(_ text: String, chat: PluginChat = PluginCase.person, file: StaticString = #filePath, line: UInt = #line) -> PluginManager.Outcome? {
        var result: PluginManager.Outcome?
        plugins.processOutgoing(text, chat: chat, reply: nil) { result = $0 }
        wait("an answer to \(text)", 40, file: file, line: line) { result != nil }
        return result
    }

    func incoming(_ text: String, chat: PluginChat = PluginCase.group, id: Int64 = 3, isOutgoing: Bool = false) {
        plugins.handle(PluginMessage(id: id, chat: chat, text: text, isOutgoing: isOutgoing, date: 100, from: (5, 5, "Chat 5")))
    }

    func message(_ text: String, id: Int64 = 7) -> PluginMessage { PluginMessage(id: id, chat: Self.person, text: text, isOutgoing: false, date: 1, from: (5, 5, "Chat 5")) }
}

final class LocalServer {
    let port: UInt16
    private let listener: Int32
    private(set) var requests: [String] = []
    private let lock = NSLock()
    var seen: [String] { lock.withLock { requests } }

    init(_ answer: @escaping (String) -> String) throws {
        let listener = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        self.listener = listener
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7f000001).bigEndian
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) == 0 && listen(listener, 8) == 0 && getsockname(listener, $0, &size) == 0 } }
        guard bound else { throw POSIXError(.EADDRNOTAVAIL) }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                var buffer = [UInt8](repeating: 0, count: 65536)
                let count = max(0, read(client, &buffer, buffer.count)), text = String(decoding: buffer[0..<count], as: UTF8.self)
                self?.lock.withLock { self?.requests.append(text) }
                let reply = Array(answer(text).utf8)
                _ = write(client, reply, reply.count)
                close(client)
            }
        }
    }
    static func ok(_ body: String, headers: String = "") -> String { "HTTP/1.1 200 OK\r\nX-Test: yes\r\n\(headers)Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)" }
    deinit { shutdown(listener, Int32(SHUT_RDWR)); close(listener) }
}
