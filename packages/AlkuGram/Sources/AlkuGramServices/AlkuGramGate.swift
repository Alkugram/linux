import Foundation

public enum AlkuGramGate {
    private struct State { var isDecided = false, isOpen = false, isUnreported = false }
    private static let lock = NSLock()
    private static var state = State()

    public static var isOpen: Bool { lock.withLock { state.isOpen } }
    public static var isUnreported: Bool { lock.withLock { state.isUnreported } }

    static func unreported(_ environment: [String: String]) -> Bool { !["", "0"].contains(environment["ALKUGRAM_NO_REPORTS"] ?? "") }

    public static func decide(sample: Bool, shot: Bool, testServers: Bool, environment: [String: String] = ProcessInfo.processInfo.environment) {
        lock.withLock {
            guard !state.isDecided else { return }
            state = State(isDecided: true, isOpen: !sample && !shot && !testServers, isUnreported: unreported(environment))
        }
    }

    static func reset() { lock.withLock { state = State() } }
}
