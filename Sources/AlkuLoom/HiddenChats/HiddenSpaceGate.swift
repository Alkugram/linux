import CCrypto
import Foundation

/// Answers whether a chat search is the phrase of a space, off the main thread and one at a time: a search that is typed on
/// is dropped before it is derived. Phrases that open nothing are remembered by a keyed hash, in memory only.
public final class HiddenSpaceGate: @unchecked Sendable {
    public enum Outcome { case notMatched, matched(HiddenSpaceSlot), superseded }

    private struct Request {
        let generation: Int
        let password: SecretBytes
        let completion: (Outcome) -> Void
    }

    private let store: HiddenSpaceStore
    private let queue = DispatchQueue(label: "HiddenSpaceGate", qos: .userInitiated)
    private let deliver: (@escaping () -> Void) -> Void
    private let secret = HiddenSpaceCrypto.randomSecret(32)
    private let lock = NSLock()
    private var generation = 0
    private var pending: Request?
    private var isRunning = false
    private var rejected: [Data] = []
    private var rejectedRevision: Data?

    public init(store: HiddenSpaceStore, deliver: @escaping (@escaping () -> Void) -> Void = { work in DispatchQueue.main.async(execute: work) }) {
        self.store = store
        self.deliver = deliver
    }

    public func evaluate(_ query: String, completion: @escaping (Outcome) -> Void) {
        let password = HiddenSpacePhrase.bytes(query)
        lock.lock()
        generation += 1
        let superseded = pending
        pending = password.map { Request(generation: generation, password: $0, completion: completion) }
        let starts = pending != nil && !isRunning
        if starts { isRunning = true }
        lock.unlock()
        if let superseded { deliver { superseded.completion(.superseded) } }
        if password == nil { deliver { completion(.notMatched) } }
        if starts { queue.async { self.drain() } }
    }

    public func cancel() {
        lock.lock()
        generation += 1
        let dropped = pending
        pending = nil
        lock.unlock()
        if let dropped { deliver { dropped.completion(.superseded) } }
    }

    private func isCurrent(_ request: Request) -> Bool { lock.withLock { generation == request.generation } }

    private func drain() {
        while let request = next() {
            let outcome = resolve(request)
            deliver { request.completion(self.isCurrent(request) ? outcome : .superseded) }
        }
    }

    private func next() -> Request? {
        lock.withLock {
            defer { pending = nil }
            if pending == nil { isRunning = false }
            return pending
        }
    }

    private func resolve(_ request: Request) -> Outcome {
        let print = HiddenSpaceCrypto.hmac(secret, [request.password]).copyData()
        let revision = store.revision
        // Touched on this queue alone.
        if revision != rejectedRevision { rejected = []; rejectedRevision = revision }
        if revision != nil, rejected.contains(print) { return .notMatched }
        guard isCurrent(request) else { return .superseded }
        let result = store.evaluate(request.password)
        if let slot = result.slot { return .matched(slot) }
        // The folder could not be read, so the search may still be a phrase: it must not go to the server.
        guard result.revision != nil else { return .superseded }
        if result.revision == rejectedRevision { rejected = rejected.suffix(63) + [print] }
        return .notMatched
    }
}
