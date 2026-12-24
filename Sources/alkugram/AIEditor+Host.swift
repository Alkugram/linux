import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomUI
import LoomUICore

/// The AI editor of the composer (ChatInteraction.openAIEditor): its button stands over the attach button from four lines on.
///   --ai-editor   opens it at once, with whatever `--type` put into the field (demo mode only)
///   --ai-limit    the daily limit is met at the third request (demo mode only)
func installAIEditor(_ app: AppContext, input: LoomView) {
    let styles = TextStyles(account: app.account), strings = app.strings, pane = app.pane
    guard let translation = app.settings.translation else { return }
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { update in raw?(update); styles.update(update) }

    let rewriter = AIRewriter(account: app.account, pane: pane)
    rewriter.onBusy = { input.runtime.set("busy", .bool($0)); LoomTransaction.flush() }
    rewriter.onFailure = { app.modals.toast(strings("Chat.Controller.AIRewriteFailed", fallback: "AI couldn’t rewrite this message. Press Send again to send the original.")) }
    pane.rewriter = rewriter

    func editStyle(_ style: TextStyles.Style?) {
        let form = AIStyleEditor(style, styles: styles, strings: strings)
        form.isPremium = translation.isPremium
        form.onNotice = { text, premium in
            app.modals.toast(text, link: premium ? strings("Premium.Limit.Increase", fallback: "Increase Limit") : "", onTap: premium ? { openPremiumPage() } : nil)
        }
        let modal = app.modals.open("ai.style.edit", title: strings(style == nil ? "AIStyleModal.NewStyleTitle" : "AIStyleModal.EditStyleTitle"), state: form.state, libraries: ["aiStyle"], implement: form.install) { _ in
            emojiPopover?.close()
            withExtendedLifetime(form) {}
        }
        form.send = { [weak modal] in modal?.view.handle($0, $1); LoomTransaction.flush() }
        form.pickEmoji = { [weak modal] id, picked in
            guard let view = modal?.view, let element = view.element(id: id) else { return }
            emojiPopover?.open(over: app.shell.convert(view.convert(view.absoluteFrame(element), to: nil), from: nil)) { _, custom in
                // A style's icon is a custom emoji; the plain ones have no id.
                guard let custom else { return }
                picked(custom)
                emojiPopover?.close()
            }
        }
    }

    func open() {
        let draft = pane.field.content, place = pane.destination, editing = pane.editing
        guard !draft.trimmed.isEmpty, let chat = pane.writeChatId, app.account.store.chats[chat]?.type != "chatTypeSecret", !app.modals.isOpen else { return }
        let session = AIEditorSession(draft, account: app.account, translation: translation, styles: styles, chat: editing == nil && pane.room == nil ? chat : nil)
        session.onCopy = { app.actions.copy($0) }
        session.onNotice = { app.modals.toast($1, title: $0) }
        session.onPremium = { openPremiumPage() }
        session.onAbout = { openCocoon(app) }
        session.onShare = { app.actions.shareLink($0) }
        session.onEditStyle = editStyle
        session.onTooltip = { app.modals.toast($1) }
        session.onApply = { text, send in
            // The chat, or the message being edited, may have changed under the window.
            guard pane.destination == place, pane.editing == editing else { return }
            pane.field.set(text)
            pane.field.focus()
            if editing == nil { rewriter.edited(pane.field.content) }
            if send { pane.submit() }
        }
        let modal = app.modals.open("translate.modal", libraries: ["translate", "navigate"], implement: session.install) { _ in withExtendedLifetime(session) {} }
        modal?.extra = "icon.chatSendLarge"
        session.onAlwaysUseFailed = { [weak modal] in modal?.view.handle("alwaysUseFailed") }
        LoomTransaction.flush()
    }

    let emit = input.onEmit
    input.onEmit = { name, args in
        if name == "composer", args.first?.asString == "ai" { open() } else { emit?(name, args) }
    }
    guard let demo = app.demo else { return }
    demo.installAI(limited: app.flag("--ai-limit"))
    if app.flag("--ai-editor") {
        app.after(1.5) {
            if pane.field.isBlank { pane.field.set("I looked at teh new build and i think it works.\nThe list scrolls well, the menus open at once.\nOne thing is left: the icons.\nShall we meet tomorrow at ten?") }
            open()
        }
    }
}

/// What Telegram's AI runs on (AboutCocoonModal), in words.
func openCocoon(_ app: AppContext) {
    let strings = app.strings, keys = ["AboutCocoon.Feature.Private.Description", "AboutCocoon.Feature.Efficient.Description"]
    let words = strings("AboutCocoon.Description", fallback: "Cocoon handles AI tasks safely and efficiently.").replacingOccurrences(of: "**", with: "")
    app.modals.info(title: strings("AboutCocoon.Title", fallback: "COCOON"), text: ([words] + keys.map { strings($0) }).joined(separator: "\n\n"))
}
