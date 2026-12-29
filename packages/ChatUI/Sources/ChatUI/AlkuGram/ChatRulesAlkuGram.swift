import AlkuGramBase
import LockdownDialogs
import LoomCore
import SwiftSignalKit
import TelegramContext
import TelegramCore

/// A chat's own rules, kept on this device: the lock, no read receipts, no "typing…".
enum ChatRulesAlkuGram {
    static func has(_ rule: AlkuGramChatRule, _ peerId: EnginePeer.Id, rules: AlkuGramChatRules = .shared) -> Signal<Bool, NoError> {
        Signal { subscriber in
            ActionDisposable(action: rules.observe { subscriber.putNext(rules.has(rule, peerId.toInt64())) })
        } |> distinctUntilChanged
    }

    private static var all: [(rule: AlkuGramChatRule, id: String, title: String)] {
        [(.locked, "rule.locked", alkuL("Вход по отпечатку / код-паролю", "Open with Fingerprint / Passcode")),
         (.noRead, "rule.noRead", alkuL("Не отправлять прочтение", "Don’t Send Read Receipts")),
         (.noTyping, "rule.noTyping", alkuL("Не показывать «печатает…»", "Hide “typing…”"))]
    }

    static func add(_ context: any AccountContextProtocol, peerId: EnginePeer.Id, rules: AlkuGramChatRules = .shared, to record: inout [String: Value], _ actions: inout [String: () -> Void]) {
        let id = peerId.toInt64()
        record["rules"] = .record(["title": .string(alkuL("Правила чата", "Chat Rules")), "items": .list(all.map {
            .record(["id": .string($0.id), "title": .string($0.title), "on": .bool(rules.has($0.rule, id))])
        })])
        for (rule, action, _) in all {
            let isOn = rules.has(rule, id)
            actions[action] = {
                if rule == .locked { AlkuGramLock.setChatLocked(!isOn, peerId, in: context, rules: rules) } else { rules.set(rule, !isOn, peerId: id) }
            }
        }
    }
}
