import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// AlkuGram's questions to public services (tonapi.io, fragment.com). Closed until the shipped program opens it, so tests,
/// screenshots and the made-up account ask nobody: a closed question is answered with nil at once.
public enum AlkuGramWeb {
    public typealias Ask = (URLRequest, @escaping (Data?) -> Void) -> () -> Void

    private static let lock = NSLock()
    private static var asking: Ask?
    private static var isReal = false
    static let largestAnswer = 8 * 1024 * 1024

    /// Whether the real services may be asked. Made-up answers leave it false, so whoever asks a service another way stays silent.
    public static var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isReal
    }

    public static func open() { set(network, isReal: true) }
    /// Questions get made-up answers and nothing leaves the computer.
    public static func rehearse(_ ask: @escaping Ask) { set(ask, isReal: false) }
    public static func close() { set(nil, isReal: false) }

    private static var current: Ask? {
        lock.lock()
        defer { lock.unlock() }
        return asking
    }

    private static func set(_ ask: Ask?, isReal real: Bool) {
        lock.lock()
        defer { lock.unlock() }
        asking = ask
        isReal = real
    }

    /// Answers on any thread; the returned closure cancels.
    @discardableResult
    public static func data(_ address: String, headers: [String: String] = [:], _ answer: @escaping (Data?) -> Void) -> () -> Void {
        guard let ask = current, let url = URL(string: address) else {
            answer(nil)
            return {}
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return ask(request) { answer($0.flatMap { $0.count <= largestAnswer ? $0 : nil }) }
    }

    @discardableResult
    static func json(_ address: String, _ answer: @escaping ([String: Any]?) -> Void) -> () -> Void {
        data(address, headers: ["Accept": "application/json"]) { answer($0.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) }
    }

    private static func network(_ request: URLRequest, _ answer: @escaping (Data?) -> Void) -> () -> Void {
        let task = URLSession.shared.dataTask(with: request) { data, response, _ in
            answer((response as? HTTPURLResponse)?.statusCode == 200 ? data : nil)
        }
        task.resume()
        return { task.cancel() }
    }
}
