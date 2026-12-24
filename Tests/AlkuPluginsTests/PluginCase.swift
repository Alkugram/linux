import AlkuCore
@testable import AlkuPluginKit
@testable import AlkuPlugins
import Foundation
import TDClient
import XCTest

/// A manager over a pretend TDLib, with real processes for the plugins.
class PluginCase: XCTestCase {
    var server: FakeTDServer!, account: Account!, plugins: PluginManager!, folder: URL!
    var toasts: [String] = [], copied: [String] = [], notes: [String] = [], dialogs: [String] = [], logs: [String] = []
    var dialogAnswer: Any?, field: (chat: Int64, text: String)?

    override func setUp() {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("plugins-\(UUID().uuidString)")
        account = Account(config: AccountConfig(directory: folder.appendingPathComponent("account"), testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        for (id, type) in [(Int64(5), ["@type": "chatTypePrivate", "user_id": 5]), (-1009, ["@type": "chatTypeSupergroup", "supergroup_id": 9]),
                           (777_000, ["@type": "chatTypePrivate", "user_id": 777_000]), (-2_000_000_000_001, ["@type": "chatTypeSecret", "secret_chat_id": 1, "user_id": 5])] as [(Int64, [String: Any])] {
            account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": id, "title": "Chat \(id)", "type": type]]))
        }
        make()
    }

    func make() {
        plugins = PluginManager(account: account, folder: folder.appendingPathComponent("plugins"))
        plugins.interface = .init(toast: { [unowned self] in toasts.append("\($0): \($1)") },
                                  dialog: { [unowned self] name, kind, title, text, _, done in dialogs.append("\(name) \(kind) \(title) \(text)"); done(dialogAnswer) },
                                  copy: { [unowned self] in copied.append($0) }, notify: { [unowned self] in notes.append("\($0): \($1) — \($2)") },
                                  composer: { [unowned self] in field.map { place in (place.chat, place.text, { self.field?.text = $0 }) } })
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

    /// Installs and waits until it runs.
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

    func outgoing(_ text: String, chat: Int64 = 5, file: StaticString = #filePath, line: UInt = #line) -> PluginManager.Outcome? {
        var result: PluginManager.Outcome?
        plugins.processOutgoing(text, chat: chat, reply: nil) { result = $0 }
        wait("an answer to \(text)", 40, file: file, line: line) { result != nil }
        return result
    }

    func incoming(_ text: String, chat: Int64 = -1009, from: Int64 = 5, id: Int64 = 3 << 20, isOutgoing: Bool = false) {
        plugins.handle(TDObject("updateNewMessage", ["message": ["@type": "message", "id": id, "chat_id": chat, "is_outgoing": isOutgoing, "date": 100, "sender_id": ["@type": "messageSenderUser", "user_id": from],
                                                                 "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text]]]]))
    }

    func assertFits(file: StaticString = #filePath, line: UInt = #line) throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl", file: file, line: line)
        for request in server.requests { XCTAssertEqual(schema.problems(request), [], file: file, line: line) }
    }
}

/// A web server on this computer for one test: answers every request with what `answer` says.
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
