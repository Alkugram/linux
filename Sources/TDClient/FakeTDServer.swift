import Foundation

/// A stand-in for TDLib: it records every request and answers from a script, so sends and settings can be checked
/// without an account. `TDClient(fake:)` talks to it; demo mode uses one (`DemoServer`), unit tests make their own.
///
///     let server = FakeTDServer()
///     let account = Account(config: …, client: TDClient(fake: server))
///     server.fail("setAccountTtl", "FLOOD_WAIT_5")
///     … server.requests("sendMessage").first?.object("reply_to")?.int("message_id")
///
/// A request without a script gets `ok`, except one that asks for something (get…, search…, load…), which gets a 404
/// error: an invented answer would hide that the caller needs one.
public final class FakeTDServer {
    /// Every request since the start (or `reset`), as TDLib would read it from JSON, without `@extra`.
    public private(set) var requests: [TDObject] = []
    /// Told each request as it arrives (demo mode prints them).
    public var onRequest: ((TDObject) -> Void)?
    private var answers: [String: (TDObject) -> TDObject] = [:]
    weak var client: TDClient?
    /// Requests come from the main thread and from async code off it.
    private let lock = NSRecursiveLock()

    public init() {}

    public func requests(_ type: String) -> [TDObject] { lock.withLock { requests.filter { $0.type == type } } }
    public func reset() { requests.removeAll() }

    /// Answers a request type; the last script for a type counts.
    public func on(_ type: String, _ answer: @escaping (TDObject) -> TDObject) { answers[type] = answer }
    /// What a request type is answered with now.
    public func answer(_ type: String) -> ((TDObject) -> TDObject)? { answers[type] }
    public func on(_ type: String, _ answer: TDObject) { answers[type] = { _ in answer } }
    /// What a request would get, without recording it: for a script that answers through another one.
    public func answer(_ request: TDObject) -> TDObject? { lock.withLock { answers[request.type]?(request) } }
    /// Answers only the requests that match; the script before this one answers the rest.
    public func on(_ type: String, when matches: @escaping (TDObject) -> Bool, _ answer: @escaping (TDObject) -> TDObject) {
        let before = answers[type]
        answers[type] = { request in
            if let before, !matches(request) { return before(request) }
            return answer(request)
        }
    }
    /// Makes a request type fail.
    public func fail(_ type: String, _ message: String, code: Int = 400) {
        on(type, TDObject("error", ["code": code, "message": message]))
    }

    private var held: [String: [((TDObject) -> Void)?]] = [:]
    /// Requests of this type get no answer (a lost connection) until `release`.
    public func hold(_ type: String) { held[type] = held[type] ?? [] }
    /// Answers what was held, late; later requests are answered as before.
    public func release(_ type: String, _ answer: TDObject) {
        let waiting = held.removeValue(forKey: type) ?? []
        for completion in waiting { if let completion { client?.deliver { completion(answer) } } }
    }

    private var slowed: [String: (matches: (TDObject) -> Bool, seconds: Double)] = [:]
    /// The requests of this type that match are answered that much later (a slow connection).
    public func slow(_ type: String, by seconds: Double, when matches: @escaping (TDObject) -> Bool = { _ in true }) { slowed[type] = (matches, seconds) }

    /// Sends an update to the client, as TDLib would.
    public func push(_ update: TDObject) {
        guard let client else { return }
        client.deliver { [weak client] in client?.onUpdate?(update) }
    }

    func receive(_ request: TDObject) -> TDObject { receive(request, then: nil) ?? TDObject("ok") }

    /// nil: the answer is held.
    func receive(_ request: TDObject, then completion: ((TDObject) -> Void)?) -> TDObject? {
        // Through JSON, as the real client: what cannot be written there must not pass here either.
        let request = TDObject.parse(request.json()) ?? request
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
        onRequest?(request)
        if held[request.type] != nil { held[request.type]?.append(completion); return nil }
        if let slow = slowed[request.type], slow.matches(request), let completion {
            DispatchQueue.main.asyncAfter(deadline: .now() + slow.seconds) { [weak self] in
                guard let self else { return }
                let answer = self.answer(request) ?? TDObject("error", ["code": 404, "message": "FakeTDServer has no answer for \(request.type)"])
                self.client?.deliver { completion(answer) }
            }
            return nil
        }
        if let answer = answers[request.type] { return answer(request) }
        if ["get", "search", "load"].contains(where: { request.type.hasPrefix($0) }) {
            return TDObject("error", ["code": 404, "message": "FakeTDServer has no answer for \(request.type)"])
        }
        return TDObject("ok")
    }
}
