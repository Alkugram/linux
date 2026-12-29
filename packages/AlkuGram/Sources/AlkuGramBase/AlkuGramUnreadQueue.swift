import Foundation
import PlatformServices

/// The own messages that are deleted for everyone unless they are read by their deadline.
public final class AlkuGramUnreadQueue {
    public struct Entry: Codable, Equatable {
        public let accountPeerId: Int64, peerId: Int64
        public let id: Int32, deadline: Int32

        public init(accountPeerId: Int64, peerId: Int64, id: Int32, deadline: Int32) {
            (self.accountPeerId, self.peerId, self.id, self.deadline) = (accountPeerId, peerId, id, deadline)
        }
    }

    private static let key = "alkugram.unreadAutoDelete.entries", limit = 500

    private let defaults: UserDefaults
    public private(set) var entries: [Entry]

    public init(defaults: UserDefaults = .settings) {
        self.defaults = defaults
        entries = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    public func nearestDeadline(of accounts: Set<Int64>) -> Int32? { entries.filter { accounts.contains($0.accountPeerId) }.map(\.deadline).min() }

    public func add(_ entry: Entry) {
        entries = Array((entries + [entry]).suffix(Self.limit))
        save()
    }

    /// Takes out what is due for the accounts that are signed in now; the rest waits for its account.
    public func takeDue(at now: Int32, accounts: Set<Int64>) -> [Entry] {
        let due = entries.filter { $0.deadline <= now && accounts.contains($0.accountPeerId) }
        guard !due.isEmpty else { return [] }
        entries.removeAll { due.contains($0) }
        save()
        return due
    }

    private func save() { if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.key) } }
}
