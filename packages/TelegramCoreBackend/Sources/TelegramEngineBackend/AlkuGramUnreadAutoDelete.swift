import AlkuGramBase
import Foundation
import SwiftSignalKit
import TelegramCore

/// Deletes own messages in private chats for everyone when they are not read within the chosen time. Telegram has no server timer
/// for this: it happens while AlkuGram runs, and what became due meanwhile goes at the next launch.
public final class AlkuGramUnreadAutoDelete {
    /// What one signed-in account does; tests put their own here.
    struct Actions {
        let isUnread: (EngineMessage.Id) -> Signal<Bool, NoError>
        let delete: (EngineMessage.Id) -> Void
    }

    public static let shared = AlkuGramUnreadAutoDelete()

    private let queue: AlkuGramUnreadQueue, seconds: () -> Int, now: () -> Double
    private var accounts: [EnginePeer.Id: Actions] = [:]
    private var timer: SwiftSignalKit.Timer?

    init(queue: AlkuGramUnreadQueue = AlkuGramUnreadQueue(), seconds: @escaping () -> Int = { AlkuGramSettingsStore.shared.current.deleteUnreadAfter },
         now: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
        (self.queue, self.seconds, self.now) = (queue, seconds, now)
    }

    /// The accounts signed in now, on the main queue.
    public func follow(_ accounts: [Account]) {
        alkuGramMessageDelivered = { [weak self] accountPeerId, messageId in
            Queue.mainQueue().async { self?.delivered(messageId, from: accountPeerId) }
        }
        follow(Dictionary(accounts.map { ($0.peerId, Self.actions($0)) }) { $1 })
    }

    func follow(_ accounts: [EnginePeer.Id: Actions]) {
        self.accounts = accounts
        check()
    }

    func delivered(_ id: EngineMessage.Id, from accountPeerId: EnginePeer.Id) {
        let seconds = seconds()
        guard seconds > 0, id.peerId.namespace == Namespaces.Peer.CloudUser, id.peerId != accountPeerId else { return }
        queue.add(.init(accountPeerId: accountPeerId.toInt64(), peerId: id.peerId.toInt64(), id: id.id, deadline: Int32(now()) + Int32(clamping: seconds)))
        reschedule()
    }

    func check() {
        for entry in queue.takeDue(at: Int32(now()), accounts: Set(accounts.keys.map { $0.toInt64() })) {
            guard let actions = accounts[EnginePeer.Id(entry.accountPeerId)] else { continue }
            let id = EngineMessage.Id(peerId: EnginePeer.Id(entry.peerId), namespace: Namespaces.Message.Cloud, id: entry.id)
            _ = (actions.isUnread(id) |> take(1) |> deliverOnMainQueue).start(next: { if $0 { actions.delete(id) } })
        }
        reschedule()
    }

    private func reschedule() {
        timer?.invalidate()
        timer = nil
        guard let nearest = queue.nearestDeadline(of: Set(accounts.keys.map { $0.toInt64() })) else { return }
        let timer = SwiftSignalKit.Timer(timeout: max(1, Double(nearest) - now() + 0.5), repeat: false, completion: { [weak self] in self?.check() }, queue: .mainQueue())
        self.timer = timer
        timer.start()
    }

    private static func actions(_ account: Account) -> Actions {
        let engine = TelegramEngine(account: account)
        return Actions(isUnread: { id in
            engine.data.get(TelegramEngine.EngineData.Item.Messages.Message(id: id), TelegramEngine.EngineData.Item.Peer.Peer(id: id.peerId),
                            TelegramEngine.EngineData.Item.Messages.PeerReadCounters(id: id.peerId)) |> map { message, peer, counters in
                isUnread(message, peer: peer, isRead: counters.isOutgoingMessageIndexRead)
            }
        }, delete: { id in _ = engine.messages.deleteMessagesInteractively(messageIds: [id], type: .forEveryone).start() })
    }

    /// Bots read nothing, and a message that is gone, incoming or read stays as it is.
    static func isUnread(_ message: EngineMessage?, peer: EnginePeer?, isRead: (EngineMessage.Index) -> Bool) -> Bool {
        guard let message, !message.flags.contains(.Incoming) else { return false }
        if case let .user(user) = peer, user.botInfo != nil { return false }
        return !isRead(message.index)
    }
}
