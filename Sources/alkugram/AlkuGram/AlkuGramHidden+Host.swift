import AlkuCore
import AlkuLoom
import Foundation
import LoomUI

/// Hidden messages in the window: the revealed text in the chat and the list, the switch in Chat Rules and in the send button's
/// menu, the sending with its questions, Verify Keys, the cover words.
@MainActor func installHiddenMessages(_ app: AppContext, _ cloud: AlkuGramCloud) {
    let hidden = cloud.hidden, pane = app.pane, history = app.history

    cloud.onCoverWords = { mood in
        Task { @MainActor in
            let words = await app.modals.input(title: mood.title, placeholder: alkuL("ок, понял, ладно", "ok, got it, alright"), value: cloud.coverWords(mood), limit: 1000,
                                               ok: alkuL("Сохранить", "Save"), allowsEmpty: true)
            // Left empty: the default words come back.
            if let words { cloud.setCoverWords(mood, words) }
            LoomTransaction.flush()
        }
    }

    // While nothing may be sent there is nothing to reveal, either: this build has no key.
    guard cloud.service.isOpen else { return }

    // A hidden text is not handed to Telegram's translation: what is translated is the message as Telegram has it, its cover.
    pane.hidesText = { chat in MainActor.assumeIsolated { hidden.isHidden(chat) } }
    // After the features installed later (the translation and the plugins put themselves in here too).
    app.after(0) { hook() }
    func hook() {
        let display = history.display
        history.display = { message in MainActor.assumeIsolated { hidden.reader?.shown(message) } ?? display?(message) ?? message }
        hidden.onChange = { [weak app] in
            HiddenMessages.shared = hidden.reader
            history.setNeedsUpdate()
            chatList.setNeedsUpdate()
            app?.settings.alkuGramChanged()
            LoomTransaction.flush()
        }

        // MARK: Sending
        let before = pane.onOutgoingText
        pane.onOutgoingText = { text, chat, reply, done in
            guard pane.hidesText(chat) else { return before?(text, chat, reply, done) ?? false }
            func seal(_ text: String) {
                Task { @MainActor in
                    switch await hidden.seal(text, chat: chat) {
                    case .text(let message): done(.sealed(message))
                    case .refused(let why): done(.back(why))
                    case let .changed(user, agree):
                        let isMine = user == app.account.store.myId
                        let agreed = await app.modals.confirm(title: isMine ? alkuL("Новое устройство вашего аккаунта", "A new device of your account") : alkuL("Ключ собеседника изменился", "Their key changed"),
                            text: isMine ? alkuL("В каталоге ключей появился новый ключ вашего аккаунта: вы вошли в AlkuGram на другом устройстве или переустановили его. Если это не так, не отправляйте.", "The key directory has a new key of your account: you signed in to AlkuGram on another device or reinstalled it. If you did not, don’t send.")
                                : alkuL("У собеседника новое устройство или он переустановил AlkuGram. Если вы этого не ждали, сверьте ключи («…» ▸ «Правила чата» ▸ «Сверить ключи») перед отправкой.", "They have a new device or reinstalled AlkuGram. If you didn't expect that, verify keys (… ▸ Chat Rules ▸ Verify Keys) before sending."),
                            ok: alkuL("Отправить", "Send"))
                        if agreed { agree(); seal(text) } else { done(.back(alkuL("Не отправлено.", "Not sent."))) }
                    }
                    LoomTransaction.flush()
                }
            }
            // Plugins see the text first, as on the Mac.
            let taken = before?(text, chat, reply) { outcome in
                if case let .send(changed) = outcome { seal(changed) } else { done(outcome) }
            } ?? false
            if !taken { seal(text) }
            return true
        }
    }

    // MARK: Chat Rules
    chatMenu.moreRules = { chat in MainActor.assumeIsolated { hidden.canHide(chat) ? ["rule.hidden", "rule.verify"] : [] } }
    let on = chatMenu.rulesOn, pick = chatMenu.onRule
    chatMenu.rulesOn = { chat in (on?(chat) ?? []).union(pane.hidesText(chat) ? ["rule.hidden"] : []) }
    chatMenu.onRule = { chat, item in
        switch item {
        case "rule.hidden": MainActor.assumeIsolated { app.toggleHidden(chat) }
        case "rule.verify": Task { @MainActor in await verifyKeys(app, hidden, chat) }
        default: pick?(chat, item)
        }
    }
    // --alku-verify <chat>: opens Verify Keys (demo; with --alku-server).
    if let chat = app.option("--alku-verify").flatMap(Int64.init) { app.after(4) { Task { @MainActor in await verifyKeys(app, hidden, chat) } } }
}

extension AppContext {
    /// The send menu's switch, where hidden messages can be sent.
    var hiddenSendItem: MenuItem? {
        MainActor.assumeIsolated {
            guard let hidden = alkuGramCloud?.hidden, let chat = pane.writeChatId, hidden.canHide(chat) else { return nil }
            return MenuItem("hidden", "", hidden.isHidden(chat) ? alkuL("Писать обычно", "Write Normally") : alkuL("Писать скрыто 🤫", "Write Hidden 🤫"), icon: "menu_lock")
        }
    }

    func toggleHidden(_ chat: Int64? = nil) {
        MainActor.assumeIsolated {
            guard let hidden = alkuGramCloud?.hidden, let chat = chat ?? pane.writeChatId else { return }
            hidden.setHidden(chat, !hidden.isHidden(chat))
            pane.updateLink()
            pane.publishComposer()
            LoomTransaction.flush()
        }
    }
}

/// AlkuGramHiddenVerify: four emoji both people compare.
@MainActor private func verifyKeys(_ app: AppContext, _ hidden: HiddenMessages, _ chat: Int64) async {
    defer { LoomTransaction.flush() }
    switch await hidden.verification(chat) {
    case let .failure(failure):
        app.modals.info(title: alkuL("Нет ключа", "No Key"), text: failure.description)
    case let .success(found):
        var text = alkuL("Попросите собеседника сверить ключи у себя. Если у обоих эти четыре эмодзи одинаковые, никто не подменил ключи и скрытые сообщения читаете только вы двое.",
                         "Ask them to verify keys on their side. If you both see the same four emoji, no key was substituted and only the two of you read your hidden messages.")
        text += "\n\n" + alkuL("Устройств собеседника: \(found.devices).", "Their devices: \(found.devices).")
        if found.hasChanged { text += alkuL(" Ключи изменились с прошлого раза.", " The keys changed since last time.") }
        let answer = await app.modals.alert(title: found.emoji.joined(separator: "  "), text: text, buttons: [.init("same", alkuL("Совпали", "They Match"), .accent), .init("other", alkuL("Не совпали", "They Differ"))])
        if answer.button == "same" { found.agree() }
        guard answer.button == "other" else { return }
        app.modals.info(title: alkuL("Сверка ключей", "Verify Keys"),
                        text: alkuL("Не отправляйте этому человеку скрытых сообщений: его ключ мог быть подменён. Попросите его переустановить AlkuGram или выключить и снова включить скрытые сообщения, затем сверьте ещё раз.",
                                    "Don't send this person hidden messages: their key may have been substituted. Ask them to reinstall AlkuGram or turn hidden messages off and on, then compare again."))
    }
}
