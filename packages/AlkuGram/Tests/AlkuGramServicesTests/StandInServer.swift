import AlkuGramBase
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import PlatformServices
import XCTest
@testable import AlkuGramServices

struct Asked {
    let method: String, address: String, headers: [String: String], body: [String: Any]
    var path: String { URL(string: address)?.path ?? "" }
}

final class StandInServer: URLProtocol {
    typealias Reply = (status: Int, headers: [String: String], body: Data)
    private static let lock = NSLock()
    private static var asked: [Asked] = [], reply: (Asked) -> Reply = { _ in (200, [:], Data("{}".utf8)) }

    static var requests: [Asked] { lock.withLock { asked } }

    static func start(_ reply: @escaping (Asked) -> Reply = { _ in (200, [:], Data("{}".utf8)) }) { lock.withLock { (asked, self.reply) = ([], reply) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let sent = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
        let asked = Asked(method: request.httpMethod ?? "", address: url.absoluteString, headers: request.allHTTPHeaderFields ?? [:], body: (try? JSONSerialization.jsonObject(with: sent)) as? [String: Any] ?? [:])
        let reply = Self.lock.withLock { () -> (Asked) -> Reply in
            Self.asked.append(asked)
            return Self.reply
        }
        let (status, headers, body) = reply(asked)
        guard status > 0, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data += buffer[..<count] }
        return data
    }
}

final class StandInNetwork: PlatformNetwork {
    func observePath(on queue: DispatchQueue, _ handler: @escaping (PlatformNetworkPath) -> Void) -> PlatformObservation { PlatformBlockObservation {} }

    func session(_ configuration: URLSessionConfiguration, handlers: PlatformSessionHandlers) -> URLSession? {
        configuration.protocolClasses = [StandInServer.self]
        return PortableNetwork().session(configuration, handlers: handlers)
    }
}

class ServiceTestCase: XCTestCase {
    var defaults: UserDefaults!, store: AlkuGramSettingsStore!, folder: URL!, time = Date(timeIntervalSince1970: 1_767_000_000)
    private var suite = ""

    override func setUp() {
        super.setUp()
        suite = "AlkuGramServicesTests-" + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
        store = AlkuGramSettingsStore(defaults: defaults)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        AlkuGramGate.reset()
        StandInServer.start()
    }

    override func tearDown() {
        AlkuGramGate.reset()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    func wait(for condition: @escaping () -> Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let end = Date().addingTimeInterval(20)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(condition(), message, file: file, line: line)
    }

    func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }

    static func json(_ object: Any) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data() }
}
