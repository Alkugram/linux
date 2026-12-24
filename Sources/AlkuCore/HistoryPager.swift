import Foundation
import TDClient

/// Which part of each chat's loaded messages the history shows. The store keeps every message it was given, so after a
/// jump into the past there is a hole between that place and the newest messages; the history shows one side of it,
/// loads newer messages at its end, and joins the two when they meet.
public final class HistoryPager {
    /// Messages known without a hole: from `lower` to `upper`, or to the newest one when `upper` is nil.
    public struct Range: Equatable {
        public var lower: Int64
        public var upper: Int64?
        public init(lower: Int64, upper: Int64?) { self.lower = lower; self.upper = upper }
        public func contains(_ id: Int64) -> Bool { id >= lower && id <= (upper ?? .max) }
    }

    unowned let account: Account
    /// The shown part of a chat; a chat that was never jumped in shows everything it has.
    private var shown: [Int64: Range] = [:]
    /// The oldest message known to join the newest ones without a hole.
    private var live: [Int64: Int64] = [:]
    private var busy: Set<Int64> = []
    static let page = 40

    public init(account: Account) { self.account = account }

    public func range(_ chat: Int64) -> Range? { shown[chat] }
    public func shows(_ chat: Int64, _ id: Int64) -> Bool { shown[chat]?.contains(id) ?? true }
    /// Whether newer messages than the shown ones wait below.
    public func hasNewer(_ chat: Int64) -> Bool { shown[chat]?.upper != nil }

    /// A chat is opened: its newest messages, not the place it was left at.
    public func opened(_ chat: Int64) {
        if shown[chat] != nil { shown[chat] = Range(lower: live[chat] ?? .max, upper: nil) }
    }

    /// Messages of one of the chat's topics are about to be stored: with holes between them, they must not show as the
    /// chat's own history once it is opened. What it has now stays what it shows.
    public func protect(_ chat: Int64) {
        guard shown[chat] == nil else { return }
        let first = live[chat] ?? account.history.messages(chat).first?.id
        if let first { live[chat] = first }
        shown[chat] = Range(lower: first ?? .max, upper: nil)
    }

    /// The newest messages were loaded, down to `lowest`.
    public func loadedNewest(_ chat: Int64, lowest: Int64) {
        live[chat] = min(live[chat] ?? lowest, lowest)
        guard let range = shown[chat] else { return }
        // The part around the first unread message may already reach them.
        if let upper = range.upper { if upper >= lowest { shown[chat] = joined(chat, range) } }
        else { shown[chat]?.lower = min(range.lower, lowest) }
    }

    /// The shown range with everything it touches.
    private func joined(_ chat: Int64, _ range: Range) -> Range {
        var range = range
        let last = account.store.chats[chat]?.lastMessage?.int("id")
        if let upper = range.upper {
            if let live = live[chat], upper >= live { range = Range(lower: min(range.lower, live), upper: nil) }
            else if let last, last > 0, upper >= last { range.upper = nil }
        }
        if range.upper == nil { live[chat] = min(live[chat] ?? range.lower, range.lower) }
        return range
    }

    @MainActor private func fetch(_ chat: Int64, from: Int64, offset: Int, limit: Int) async -> [TDObject]? {
        guard let result = try? await account.client.request(TDObject("getChatHistory", [
            "chat_id": chat, "from_message_id": from, "offset": offset, "limit": limit, "only_local": false,
        ])), result.type == "messages" else { return nil }
        return result.objects("messages")
    }

    /// Shows the messages around one (a mention, a found message, the first unread one). False when they did not come.
    @MainActor @discardableResult
    public func jump(_ chat: Int64, to id: Int64, before: Int = 20, after: Int = 20) async -> Bool {
        let after = min(after, 99)
        // TDLib may answer first with the few messages it has at hand: ask again while more comes.
        var messages: [TDObject] = []
        for _ in 0..<3 {
            guard let answer = await fetch(chat, from: id, offset: -after, limit: min(100, before + after)) else { break }
            let more = answer.count > messages.count
            if more { messages = answer }
            if !more || messages.count >= before + after { break }
        }
        let ids = messages.compactMap { $0.int("id") }
        guard let low = ids.min(), let high = ids.max() else { return false }
        // Up to now the chat showed all it had: that is what joins the newest messages.
        if shown[chat] == nil, let first = account.history.messages(chat).first?.id { live[chat] = min(live[chat] ?? first, first) }
        var range = Range(lower: low, upper: high)
        if let old = shown[chat] ?? live[chat].map({ Range(lower: $0, upper: nil) }), low <= (old.upper ?? .max), high >= old.lower {
            range = Range(lower: min(low, old.lower), upper: old.upper.map { max($0, high) })
        }
        shown[chat] = joined(chat, range)
        account.history.insert(messages)
        return true
    }

    /// The page above the shown messages; how many came (0 at the start of the chat).
    @MainActor @discardableResult
    public func loadOlder(_ chat: Int64) async -> Int {
        guard let range = shown[chat] else {
            guard let oldest = account.history.messages(chat).first?.id else { return 0 }
            return await account.loadOlderHistory(chat, before: oldest)
        }
        guard range.lower != .max, let answer = await fetch(chat, from: range.lower, offset: 0, limit: Self.page) else { return 0 }
        let older = answer.filter { ($0.int("id") ?? .max) < range.lower }
        guard let low = older.compactMap({ $0.int("id") }).min(), var now = shown[chat], now.lower == range.lower else { return 0 }
        now.lower = low
        shown[chat] = joined(chat, now)
        account.history.insert(older)
        return older.count
    }

    /// The page below the shown messages. `willInsert` runs just before the rows change, to keep the place on screen.
    @MainActor
    public func loadNewer(_ chat: Int64, willInsert: () -> Void = {}) async {
        guard let upper = shown[chat]?.upper, busy.insert(chat).inserted else { return }
        defer { busy.remove(chat) }
        guard let answer = await fetch(chat, from: upper, offset: 1 - Self.page, limit: Self.page) else { return }
        guard var range = shown[chat], range.upper == upper else { return }
        let newer = answer.filter { ($0.int("id") ?? 0) > upper }
        willInsert()
        // Nothing newer: this was the chat's end.
        range.upper = newer.compactMap { $0.int("id") }.max()
        shown[chat] = joined(chat, range)
        if newer.isEmpty { account.history.onChange?(chat) } else { account.history.insert(newer) }
    }

    /// Back to the newest messages.
    @MainActor
    public func showNewest(_ chat: Int64) async {
        guard hasNewer(chat) else { return }
        if live[chat] == nil, let lowest = await account.loadHistory(chat) { live[chat] = lowest }
        guard let lower = live[chat] else { return }
        shown[chat] = Range(lower: lower, upper: nil)
        account.history.onChange?(chat)
    }

    // MARK: - Unread mentions and reactions

    /// The oldest message with an unread mention (or reaction) newer than `after`: the first one when nothing is.
    @MainActor
    public func firstUnread(_ chat: Int64, reactions: Bool, after: Int64 = 0) async -> Int64? {
        guard let result = try? await account.client.request(TDObject("searchChatMessages", [
            "chat_id": chat, "query": "", "from_message_id": 0, "offset": 0, "limit": 100,
            "filter": ["@type": reactions ? "searchMessagesFilterUnreadReaction" : "searchMessagesFilterUnreadMention"],
        ])) else { return nil }
        let ids = result.objects("messages").compactMap { $0.int("id") }.sorted()
        return ids.first { $0 > after } ?? ids.first
    }

    /// Reads every mention (or reaction) of a chat without visiting them.
    public func readAll(_ chat: Int64, reactions: Bool) {
        account.client.send(TDObject(reactions ? "readAllChatReactions" : "readAllChatMentions", ["chat_id": chat]))
    }
}

extension Account {
    /// Sends failed messages again (resendMessages takes ids in increasing order).
    public func resend(_ chatId: Int64, _ ids: [Int64], stars: Int64 = 0) {
        client.send(TDObject("resendMessages", ["chat_id": chatId, "message_ids": ids.sorted(), "paid_message_star_count": stars])) { [weak self] result in
            if result.type == "error", result.int("code") != 0 { self?.onError?(TDError(code: result.int("code") ?? 0, message: result.string("message") ?? "")) }
        }
    }
}
