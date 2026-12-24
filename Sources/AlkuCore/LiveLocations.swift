import Foundation
import TDClient

/// The live locations this app shares: TDLib lists the messages (`updateActiveLiveLocationMessages`, kept over restarts), and while
/// `isFollowing` each move of the computer is written into them (`editMessageLiveLocation`). It begins to follow only when the
/// user shares a location or presses Resume. Used on the main thread.
public final class LiveLocations {
    /// `live_period` of a location shared until it is stopped.
    public static let forever = 0x7FFF_FFFF

    public struct Item: Equatable {
        public let chatId: Int64, id: Int64
        /// When it ends; nil: when it is stopped.
        public let until: Int?
        let period: Int
    }

    private let account: Account
    private let location: UserLocation
    private var active: [Item] = []
    private var watch: UserLocation.Watch?
    /// The place last written into each message, and when.
    private var written: [Int64: (position: UserPosition, at: Date)] = [:]
    private var waiting = false
    public var isFollowing: Bool { watch != nil }
    /// Seconds between two edits of a message, and how far the computer must move.
    public var pace = 15.0
    public var step = 5.0
    public var now: () -> Date = Date.init
    /// The list, or whether it follows, changed.
    public var onChange: (() -> Void)?
    public var onProblem: ((LocationProblem) -> Void)?

    public init(account: Account, location: UserLocation) {
        self.account = account
        self.location = location
        let before = account.onRawUpdate
        account.onRawUpdate = { [weak self] update in before?(update); self?.apply(update) }
    }

    /// The locations shared now.
    public var items: [Item] {
        let time = Int(now().timeIntervalSince1970)
        return active.filter { $0.until.map { $0 > time } ?? true }
    }

    public func item(in chat: Int64) -> Item? { items.last { $0.chatId == chat } }

    /// What is left of a live location in seconds: 0 when it has ended, nil without an end.
    public static func left(_ content: TDObject, date: Int, now: Int) -> Int? {
        guard content.int("expires_in") ?? 0 > 0 else { return 0 }
        let period = Int(content.object("location")?.int("live_period") ?? 0)
        return period == forever ? nil : max(0, date + period - now)
    }

    /// `inputMessageLiveLocation` for a place.
    public static func content(_ position: UserPosition, seconds: Int) -> [String: Any] {
        ["@type": "inputMessageLiveLocation", "location": live(position, seconds: seconds)]
    }

    private static func live(_ position: UserPosition, seconds: Int) -> [String: Any] {
        ["@type": "liveLocation", "location": position.td, "live_period": seconds, "heading": position.heading ?? 0, "proximity_alert_radius": 0]
    }

    private func apply(_ update: TDObject) {
        switch update.type {
        case "updateActiveLiveLocationMessages":
            active = update.objects("messages").compactMap { message in
                guard let chat = message.int("chat_id"), let id = message.int("id"), let content = message.object("content"), content.type == "messageLiveLocation" else { return nil }
                let date = Int(message.int("date") ?? 0), left = Self.left(content, date: date, now: date)
                return left == 0 ? nil : Item(chatId: chat, id: id, until: left.map { date + $0 }, period: left ?? Self.forever)
            }
            written = written.filter { entry in active.contains { $0.id == entry.key } }
            check()
            if isFollowing, let last = location.last { write(last) }
            onChange?()
        case "updateMessageLiveLocationViewed":
            // Somebody looks at it: the place now, without waiting for the pace.
            guard isFollowing, let id = update.int("message_id"), let item = items.first(where: { $0.id == id }), let last = location.last,
                  written[id].map({ $0.position != last }) ?? true else { return }
            edit(item, last)
        default: break
        }
    }

    /// Begins to write the computer's moves (after the user shared a location, or pressed Resume).
    public func follow() {
        guard watch == nil, account.client.tellsOthers || account.client.fake != nil else { return }
        watch = location.watch { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(position): self.write(position)
            case let .failure(problem):
                self.watch = nil
                self.onProblem?(problem)
                self.onChange?()
            }
        }
        onChange?()
    }

    private func pause() {
        guard let watch else { return }
        watch.cancel()
        self.watch = nil
        onChange?()
    }

    /// Ends it when the last location ran out; called by the host's clock too.
    public func check() { if !starting, items.isEmpty { pause() } }

    /// A location was just sent: TDLib lists it only when the server has it.
    private var starting = false
    public func shared() {
        starting = true
        follow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.starting = false; self?.check() }
    }

    private func write(_ position: UserPosition) {
        for item in items {
            if let last = written[item.id] {
                guard last.position.distance(to: position) >= step else { continue }
                let left = pace - now().timeIntervalSince(last.at)
                if left > 0 {
                    guard !waiting else { continue }
                    waiting = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + left) { [weak self] in
                        guard let self else { return }
                        self.waiting = false
                        if self.isFollowing, let last = self.location.last { self.write(last) }
                    }
                    continue
                }
            }
            edit(item, position)
        }
    }

    private func edit(_ item: Item, _ position: UserPosition) {
        written[item.id] = (position, now())
        // The period stays the one it was sent with.
        account.client.send(TDObject("editMessageLiveLocation", ["chat_id": item.chatId, "message_id": item.id, "location": Self.live(position, seconds: item.period)]))
    }

    /// Ends a shared location for everybody.
    public func stop(_ item: Item, failed: @escaping (String) -> Void) {
        account.client.send(TDObject("editMessageLiveLocation", ["chat_id": item.chatId, "message_id": item.id])) { [weak self] answer in
            if answer.type == "error" { failed(answer.string("message") ?? ""); return }
            guard let self else { return }
            self.active.removeAll { $0 == item }
            self.starting = false
            self.check()
            self.onChange?()
        }
    }
}
