import AlkuGramBase
import HiddenChats
import HostedRows
import LoomCore
import SwiftSignalKit
import TelegramCore

/// In a group, the senders' photos show how many messages of the private chat with them are unread.
final class ChatAvatarUnreadAlkuGram {
    private let show: (LoomRecord) -> Void
    private let disposable = MetaDisposable()
    private var authors: Set<EnginePeer.Id> = []

    init(_ show: @escaping (LoomRecord) -> Void) { self.show = show }

    deinit { disposable.dispose() }

    static func authors(_ authors: [EnginePeer.Id], chat: EnginePeer.Id, account: EnginePeer.Id, settings: AlkuGramSettings = AlkuGramSettingsStore.shared.current) -> Set<EnginePeer.Id> {
        guard settings.unreadCountOnAvatars, chat.namespace != Namespaces.Peer.CloudUser, chat.namespace != Namespaces.Peer.SecretChat else { return [] }
        return Set(authors.filter { $0.namespace == Namespaces.Peer.CloudUser && $0 != account })
    }

    static func record(_ counts: [EnginePeer.Id: Int], isVisible: (EnginePeer.Id) -> Bool) -> LoomRecord {
        LoomRecord(Dictionary(uniqueKeysWithValues: counts.filter { $0.value > 0 && isVisible($0.key) }.map { (String($0.key.toInt64()), Value.int($0.value)) }))
    }

    func follow(_ items: [HostedRowItem]) {
        let rows = items.lazy.compactMap { $0 as? any ChatFloatingAvatarRow }
        guard let first = rows.first else { return set([]) { _ in .complete() } }
        let context = first.context
        let shown = rows.filter(\.canHasFloatingPhoto).compactMap { $0.lastMessage?.author?.id }
        set(Self.authors(Array(shown), chat: first.chatInteraction.peerId, account: context.peerId)) { [weak context] authors in
            guard let context else { return .complete() }
            let counts = context.engine.data.subscribe(EngineDataMap(authors.map { TelegramEngine.EngineData.Item.Messages.PeerUnreadCount(id: $0) }))
            return combineLatest(queue: .mainQueue(), counts, HiddenChatsContext.context(for: context.account).visibility) |> map { counts, hidden in
                Self.record(counts, isVisible: hidden.isVisible)
            }
        }
    }

    private func set(_ next: Set<EnginePeer.Id>, _ counts: (Set<EnginePeer.Id>) -> Signal<LoomRecord, NoError>) {
        guard next != authors else { return }
        authors = next
        guard !next.isEmpty else {
            disposable.set(nil)
            return show([:])
        }
        disposable.set((counts(next) |> deliverOnMainQueue).start(next: { [weak self] in self?.show($0) }))
    }
}
