import AlkuGramBase
import Foundation
import InputDataUI
import LoomCore
import LoomUI
import TelegramContext
import TelegramCore

enum StartAlkuGramQuestions {
    static func install(_ context: @escaping () -> StartContext?, store: AlkuGramSettingsStore = .shared) {
        AlkuGramQuestions.larpPhone = {
            ask(context(), alkuL("Номер в профиле", "Number in Profile"), alkuL("Виден только вам, на этом устройстве.", "Only you see it, on this device."), placeholder: "+7 999 123 45 67", text: store.current.larpPhone, ok: alkuL("Сохранить", "Save")) { text in
                let digits = text.filter(\.isNumber)
                store.update { ($0.larpPhone, $0.larpPhoneMode) = (digits, digits.isEmpty ? 0 : 2) }
            }
        }
        AlkuGramQuestions.larpBadge = {
            guard let context = context(), let page = LoomScreenController.visible.last(where: { $0.loomView?.popoverAnchor(id: "larpBadgeChoice") != nil }), let view = page.loomView, let anchor = view.popoverAnchor(id: "larpBadgeChoice") else { return }
            let picked: (TelegramMediaFile) -> Void = { file in
                let organization = store.current.larpBotBadgeOrganization
                store.update { $0.larpBotBadgeFileId = file.fileId.id }
                ask(context, alkuL("Организация", "Organization"), alkuL("Чьей проверкой подписан значок. Видно только вам.", "Who the badge says verified you. Only you see it."), placeholder: "AlkuGram", text: organization.isEmpty ? "AlkuGram" : organization, ok: alkuL("Готово", "Done")) { text in
                    store.update { $0.larpBotBadgeOrganization = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
            }
            LoomScreens.popover("premium.status", for: anchor, context: context, state: ["mode": .string("reaction")], native: ["reactionCallback": picked], tracking: view.popoverLocation("larpBadgeChoice"))
        }
    }

    static func ask(_ context: StartContext?, _ title: String, _ text: String, placeholder: String, text value: String, ok: String, limit: Int = 64, cancelled: @escaping () -> Void = {}, done: @escaping (String) -> Void) {
        guard let context else { return cancelled() }
        let request = Value.record(["title": .string(title), "text": .string(text), "ok": .string(ok), "field": .record(["placeholder": .string(placeholder), "text": .string(value), "limit": .int(limit)])])
        let host = LoomAskHost(owner: context, images: nil, layers: nil, account: context, trust: .app, send: { _, _ in })
        LoomAsk.present(for: context.window, spec: request, appName: "AlkuGram", images: nil, host: host) { answer in
            if LoomAskAnswer(answer).ok, case let .record(fields) = answer, let text = fields["text"]?.asString { done(text) } else { cancelled() }
        }
    }
}
