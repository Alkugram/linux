import AlkuGramBase
import AlkuGramServices
import ChatCore
import Foundation
import InputDataUI
import LocalAnimations
import LoomUI
import SwiftSignalKit
import TelegramContext
import TelegramCore

final class StartAlkuGramHidden {
    static let interval: TimeInterval = 30 * 60
    private let hidden: AlkuGramHidden, subscription = MetaDisposable()
    private var timer: Foundation.Timer?

    init(_ states: Signal<OpenAccounts.State, NoError>, hidden: AlkuGramHidden = AlkuGramHidden()) {
        self.hidden = hidden
        AlkuGramChatHooks.reveal = { [weak hidden] text in hidden.flatMap { hidden in hidden.reveal(text).map { ($0, hidden.blurs) } } }
        AlkuGramChatHooks.hidden = .init(wants: { [hidden] draft in Self.isHidden(draft, hidden) }, run: { [hidden] draft, done in Self.send(draft, hidden, done) }, refuseFormatted: { draft in
            Self.tell(alkuL("Скрытое сообщение", "Hidden Message"), alkuL("Текст с оформлением скрыть нельзя. Уберите оформление или выключите скрытый режим в меню «…».", "Formatted text can't be hidden. Remove the formatting or turn hidden mode off in the … menu."), draft.context)
        })
        AlkuGramChatHooks.chatMenu = { [hidden] context, peerId in Self.menu(context, peerId, hidden) }
        subscription.set((states |> deliverOnMainQueue).start(next: { [hidden] state in
            hidden.setAccounts(state.accounts.map { $0.1 }.filter { !$0.testingEnvironment }.map(StartAlkuGramServices.person))
        }))
        timer = Foundation.Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [hidden] _ in hidden.update() }
    }

    deinit {
        timer?.invalidate()
        subscription.dispose()
    }

    private static func number(_ id: EnginePeer.Id) -> Int64 { id.id._internalGetInt64Value() }

    static func canHide(_ peerId: EnginePeer.Id, own: EnginePeer.Id) -> Bool { peerId.namespace == Namespaces.Peer.CloudUser && peerId != own }

    static func isHidden(_ draft: AlkuGramChatHooks.Draft, _ hidden: AlkuGramHidden) -> Bool {
        canHide(draft.peerId, own: draft.context.peerId) && hidden.isHidden(account: number(draft.context.peerId), peer: number(draft.peerId))
    }

    private static func tell(_ title: String, _ text: String, _ context: any AccountContextProtocol) {
        LoomAppUI.info(text, title: title, plain: true, for: context.window)
    }

    static func send(_ draft: AlkuGramChatHooks.Draft, _ hidden: AlkuGramHidden, _ done: @escaping (AlkuGramChatHooks.Outcome) -> Void) {
        hidden.seal(draft.text, account: number(draft.context.peerId), peer: number(draft.peerId)) { sealed in
            switch sealed {
            case let .text(text): done(.send(text))
            case let .refused(words):
                done(.keep)
                tell(alkuL("Скрытое сообщение", "Hidden Message"), words, draft.context)
            case let .changed(isOwn, agree):
                let title = isOwn ? alkuL("Ваши ключи изменились", "Your keys changed") : alkuL("Ключ собеседника изменился", "Their key changed")
                let text = isOwn ? alkuL("У вашего аккаунта появилось новое устройство со скрытыми сообщениями. Если вы его не подключали, не отправляйте сообщение.", "Your account has a new device with hidden messages. If you didn't add it, don't send the message.")
                    : alkuL("У собеседника новое устройство или он переустановил AlkuGram. Если вы этого не ждали, сверьте ключи («…» ▸ «Сверить ключи») перед отправкой.", "They have a new device or reinstalled AlkuGram. If you didn't expect that, verify keys (… ▸ Verify Keys) before sending.")
                LoomAppUI.ask(text, title: title, ok: alkuL("Отправить", "Send"), cancel: alkuL("Отмена", "Cancel"), plain: true, for: draft.context.window) { answer in
                    guard answer.ok else { return done(.keep) }
                    agree()
                    send(draft, hidden, done)
                }
            }
        }
    }

    static func menu(_ context: any AccountContextProtocol, _ peerId: EnginePeer.Id, _ hidden: AlkuGramHidden) -> [ContextMenuItem] {
        guard canHide(peerId, own: context.peerId) else { return [] }
        let account = number(context.peerId), peer = number(peerId), isOn = hidden.isHidden(account: account, peer: peer)
        return [
            ContextMenuItem(alkuL("Скрытые сообщения 🤫", "Hidden Messages 🤫"), handler: { hidden.setHidden(!isOn, account: account, peer: peer) }, state: isOn ? .on : nil),
            ContextMenuItem(alkuL("Сверить ключи", "Verify Keys"), handler: { verify(context, account, peer, hidden) }, itemImage: MenuAnimation.menu_lock.rawValue),
        ]
    }

    private static func verify(_ context: any AccountContextProtocol, _ account: Int64, _ peer: Int64, _ hidden: AlkuGramHidden) {
        hidden.verify(account: account, peer: peer) { result in
            switch result {
            case let .failure(failure): tell(alkuL("Нет ключа", "No Key"), failure.description, context)
            case let .success(found):
                var text = alkuL("Попросите собеседника сверить ключи у себя. Если у обоих эти четыре эмодзи одинаковые, никто не подменил ключи и скрытые сообщения читаете только вы двое.",
                                 "Ask them to verify keys on their side. If you both see the same four emoji, no key was substituted and only the two of you read your hidden messages.")
                text += "\n\n" + alkuL("Устройств собеседника: \(found.devices).", "Their devices: \(found.devices).") + (found.hasChanged ? alkuL(" Ключи изменились с прошлого раза.", " The keys changed since last time.") : "")
                LoomAppUI.ask(text, title: found.emoji.joined(separator: "  "), ok: alkuL("Совпали", "They Match"), cancel: alkuL("Не совпали", "They Differ"), plain: true, for: context.window) { answer in
                    if answer.ok { return found.agree() }
                    guard !answer.dismissed else { return }
                    tell(alkuL("Сверка ключей", "Verify Keys"), alkuL("Не отправляйте этому человеку скрытых сообщений: его ключ мог быть подменён. Попросите его переустановить AlkuGram или выключить и снова включить скрытые сообщения, затем сверьте ещё раз.", "Don't send this person hidden messages: their key may have been substituted. Ask them to reinstall AlkuGram or turn hidden messages off and on, then compare again."), context)
                }
            }
        }
    }
}
