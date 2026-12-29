import AlkuGramBase
import Foundation
import InputDataUI
import LoomCore
import SwiftSignalKit
import TelegramContext
import TelegramCore

/// "Block / Unblock All Members": every listed member of a group or channel goes to the account's own block list, not to the chat's bans.
enum ChatMassBlockAlkuGram {
    typealias Member = AlkuGramMassBlockTargets.Member

    static let pageSize: Int32 = 200, limit = 10_000, pause = 0.35

    static func isAvailable(_ peer: EngineRawPeer, cachedData: EngineCachedPeerData?) -> Bool {
        if peer is TelegramGroup { return true }
        guard let channel = peer as? TelegramChannel else { return false }
        if channel.flags.contains(.isCreator) || channel.adminRights != nil { return true }
        guard case .group = channel.info else { return false }
        return (cachedData as? CachedChannelData)?.flags.contains(.canDisplayParticipants) == true
    }

    static var facts: Value {
        .record(["block": .string(alkuL("Заблокировать всех участников", "Block All Members")), "unblock": .string(alkuL("Разблокировать всех участников", "Unblock All Members"))])
    }

    static func question(_ count: Int, block: Bool) -> (title: String, text: String, ok: String) {
        block ? (alkuL("Заблокировать \(count) участников?", "Block \(count) members?"),
                 alkuL("Они попадут в ваш личный чёрный список: не смогут писать вам и звонить. Это не бан в группе.", "They’ll be added to your personal block list: they won’t be able to message or call you. This is not a ban in the group."),
                 alkuL("Заблокировать", "Block"))
            : (alkuL("Разблокировать \(count) участников?", "Unblock \(count) members?"),
               alkuL("Участники этого чата будут убраны из вашего чёрного списка.", "This chat’s members will be removed from your block list."),
               alkuL("Разблокировать", "Unblock"))
    }

    static func run(context: any AccountContextProtocol, peer: EngineRawPeer, cachedData: EngineCachedPeerData?, block: Bool) {
        let engine = context.engine, own = context.peerId.toInt64(), settings = AlkuGramSettingsStore.shared.current
        let members = peer is TelegramGroup ? groupMembers(engine, cachedData as? CachedGroupData)
            : allPages { engine.peers.channelMembers(peerId: peer.id, category: .recent(.all), offset: $0, limit: pageSize) |> map { ($0 ?? []).map(member) } }
        let targets = members |> mapToSignal { members -> Signal<[EnginePeer.Id], NoError> in
            let candidates = AlkuGramMassBlockTargets(members, own: own, settings: settings)
            let contacts = engine.data.get(EngineDataMap(candidates.ids.map { TelegramEngine.EngineData.Item.Peer.IsContact(id: EnginePeer.Id($0)) }))
            return combineLatest(contacts, blockedIds(context)) |> map { contacts, blocked in
                candidates.targets(block: block, contacts: Set(contacts.filter(\.value).map { $0.key.toInt64() }), blocked: blocked).map { EnginePeer.Id($0) }
            }
        }
        let window = context.window
        _ = pendingToast(targets |> take(1) |> deliverOnMainQueue, for: window).start(next: { targets in
            guard !targets.isEmpty else {
                _ = LoomAppUI.toast(block ? alkuL("Некого блокировать: все участники уже заблокированы или попадают в исключения.", "Nobody to block: all members are already blocked or excluded.")
                    : alkuL("Некого разблокировать среди участников этого чата.", "Nobody to unblock among this chat’s members."), for: window)
                return
            }
            let question = question(targets.count, block: block)
            LoomAppUI.ask(question.text, title: question.title, ok: question.ok, destructive: block, for: window) { answer in
                guard answer.ok, !answer.dismissed else { return }
                _ = LoomAppUI.toast(block ? alkuL("Блокирую \(targets.count)… Можно закрыть чат.", "Blocking \(targets.count)… You can close the chat.") : alkuL("Разблокирую \(targets.count)…", "Unblocking \(targets.count)…"), for: window)
                // Runs on its own: leaving the chat doesn't stop it.
                _ = (oneByOne(targets) { engine.privacy.requestUpdatePeerIsBlocked(peerId: $0, isBlocked: block) |> ignoreValues |> `catch` { _ in .complete() } }
                    |> deliverOnMainQueue).start(completed: {
                        _ = LoomAppUI.toast(block ? alkuL("Заблокировано: \(targets.count)", "Blocked: \(targets.count)") : alkuL("Разблокировано: \(targets.count)", "Unblocked: \(targets.count)"), for: window)
                    })
            }
        })
    }

    /// One request at a time with a pause, so that Telegram doesn't answer with a flood wait.
    static func oneByOne(_ ids: [EnginePeer.Id], pause: Double = pause, _ request: @escaping (EnginePeer.Id) -> Signal<Never, NoError>) -> Signal<Never, NoError> {
        Signal { subscriber in
            let current = MetaDisposable()
            func start(_ index: Int) {
                guard index < ids.count else { return subscriber.putCompletion() }
                let step = MetaDisposable()
                current.set(step)
                step.set((index == 0 ? request(ids[index]) : request(ids[index]) |> delay(pause, queue: .mainQueue())).start(completed: { start(index + 1) }))
            }
            start(0)
            return current
        }
    }

    static func allPages(from offset: Int32 = 0, collected: [Member] = [], _ page: @escaping (Int32) -> Signal<[Member], NoError>) -> Signal<[Member], NoError> {
        page(offset) |> mapToSignal { members in
            let collected = collected + members
            return members.count < Int(pageSize) || collected.count >= limit ? .single(collected) : allPages(from: offset + pageSize, collected: collected, page)
        }
    }

    private static func member(_ participant: RenderedChannelParticipant) -> Member {
        let isAdmin = switch participant.participant {
        case .creator: true
        case let .member(_, _, adminInfo, _, _, _): adminInfo != nil
        }
        return member(participant.peer._asPeer(), isAdmin: isAdmin)
    }

    private static func member(_ peer: EngineRawPeer, isAdmin: Bool) -> Member { Member(id: peer.id.toInt64(), isAdmin: isAdmin, isBot: (peer as? TelegramUser)?.botInfo != nil) }

    private static func groupMembers(_ engine: TelegramEngine, _ cachedData: CachedGroupData?) -> Signal<[Member], NoError> {
        let participants = cachedData?.participants?.participants ?? []
        return engine.data.get(EngineDataMap(participants.map { TelegramEngine.EngineData.Item.Peer.Peer(id: $0.peerId) })) |> map { peers in
            participants.compactMap { participant in
                let isAdmin = switch participant { case .creator, .admin: true; case .member: false }
                return (peers[participant.peerId] ?? nil).map { member($0._asPeer(), isAdmin: isAdmin) }
            }
        }
    }

    private static func blockedIds(_ context: any AccountContextProtocol) -> Signal<Set<Int64>, NoError> {
        Signal { subscriber in
            let blocked = BlockedPeersContext(account: context.account, subject: .blocked)
            let disposable = (blocked.state |> deliverOnMainQueue).start(next: { state in
                guard !state.isLoadingMore else { return }
                if state.canLoadMore { return blocked.loadMore() }
                subscriber.putNext(Set(state.peers.map { $0.peerId.toInt64() }))
                subscriber.putCompletion()
            })
            return ActionDisposable { withExtendedLifetime(blocked) { disposable.dispose() } }
        } |> runOn(.mainQueue())
    }
}
