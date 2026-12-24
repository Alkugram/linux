import AlkuCore
import Foundation
import TDClient

/// AlkuGram's Delete Unread (AlkuGramUnreadAutoDelete): the user's own messages in private chats go for everyone when the
/// other person has not read them within the chosen time. Telegram has no such timer, so it works while AlkuGram runs;
/// what is overdue goes at the next start, once TDLib knows what was read meanwhile. Off unless the user chose a time.
public final class UnreadAutoDelete {
    static let key = "alkugram.unreadAutoDelete.entries"

    struct Entry: Equatable {
        var account: Int64, chat: Int64, message: Int64, deadline: Double
        var json: [String: Any] { ["accountPeerId": account, "peerId": chat, "id": message, "deadline": Int(deadline)] }
        init(account: Int64, chat: Int64, message: Int64, deadline: Double) { self.account = account; self.chat = chat; self.message = message; self.deadline = deadline }
        init?(_ json: [String: Any]) {
            func number(_ key: String) -> Int64? { (json[key] as? NSNumber)?.int64Value }
            guard let account = number("accountPeerId"), let chat = number("peerId"), let message = number("id"), let deadline = number("deadline") else { return nil }
            self.init(account: account, chat: chat, message: message, deadline: Double(deadline))
        }
    }

    let account: Account, settings: LocalSettings
    var now: () -> Double = { Date().timeIntervalSince1970 }
    /// Runs something after seconds; the host's timer.
    public var later: (Double, @escaping () -> Void) -> Void = { seconds, body in DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: body) }
    private var turn = 0
    private var asked: Set<Int64> = []
    /// TDLib is connected and has caught up: what it says about reading is true now.
    private var isCurrent = false

    public init(account: Account, settings: LocalSettings) { self.account = account; self.settings = settings }

    var entries: [Entry] {
        get { (settings.value(Self.key) as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap(Entry.init) } }
        set { settings.set(Self.key, newValue.isEmpty ? nil : newValue.map(\.json)) }
    }

    /// Every update of TDLib's.
    public func handle(_ update: TDObject) {
        switch update.type {
        case "updateConnectionState":
            isCurrent = update.object("state")?.type == "connectionStateReady"
            if isCurrent { schedule() }
        case "updateMessageSendSucceeded": if let message = update.object("message") { sent(message) }
        default: break
        }
    }

    private func sent(_ message: TDObject) {
        let seconds = AlkuGramNumber.deleteUnreadAfter.value(in: settings)
        guard seconds > 0, let me = account.store.myId, let chat = message.int("chat_id"), let id = message.int("id"), isPerson(chat) else { return }
        entries = (entries + [Entry(account: me, chat: chat, message: id, deadline: now() + Double(seconds))]).suffix(500)
        schedule()
    }

    /// A private chat with someone else who is not a bot.
    private func isPerson(_ id: Int64) -> Bool {
        guard let chat = account.store.chats[id], chat.type == "chatTypePrivate", let user = chat.userId, user != account.store.myId else { return false }
        return account.store.users[user]?.raw.object("type")?.type != "userTypeBot"
    }

    private var own: [Entry] { entries.filter { $0.account == account.store.myId } }

    private func schedule() {
        turn += 1
        guard isCurrent, let nearest = own.map(\.deadline).min() else { return }
        let mine = turn
        later(max(3, nearest - now() + 0.5)) { [weak self] in if let self, self.turn == mine { self.check() } }
    }

    func check() {
        guard isCurrent else { return }
        let due = own.filter { $0.deadline <= now() }
        guard !due.isEmpty else { schedule(); return }
        // A chat TDLib has not told of since the start: only then is it known what was read there.
        let unknown = Set(due.map(\.chat)).filter { account.store.chats[$0] == nil && !asked.contains($0) }
        if !unknown.isEmpty {
            asked.formUnion(unknown)
            var left = unknown.count
            for chat in unknown {
                account.client.send(TDObject("getChat", ["chat_id": chat])) { [weak self] _ in
                    left -= 1
                    if left == 0 { DispatchQueue.main.async { self?.check() } }
                }
            }
            return
        }
        entries = entries.filter { !due.contains($0) }
        for (chat, entries) in Dictionary(grouping: due, by: \.chat) where isPerson(chat) {
            let read = account.store.chats[chat]?.lastReadOutboxId ?? 0
            let ids = entries.map(\.message).filter { $0 > read }
            // Not in a shot, whatever its settings say.
            if !ids.isEmpty, account.client.tellsOthers || account.client.fake != nil { account.deleteMessages(chat, ids.sorted(), revoke: true) }
        }
        schedule()
    }
}
