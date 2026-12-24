import AlkuCore
import Foundation
import TDClient

/// "Always use in this chat" of the AI editor: a typed text is rewritten before it goes (ChatController.sendMessage's
/// alwaysUseAISettings). It stays in the field until the answer is here; when it cannot be rewritten the user is told, and
/// pressing Send again sends it as it is.
public final class AIRewriter {
    let account: Account
    private unowned let pane: ChatPaneLibrary
    /// The field's button shows that a text is on its way.
    public var onBusy: ((Bool) -> Void)?
    public var onFailure: (() -> Void)?
    var timeout: TimeInterval = 15
    private var running: UUID?
    private var applied: FormattedText?, failed: FormattedText?

    public init(account: Account, pane: ChatPaneLibrary) {
        self.account = account
        self.pane = pane
    }

    /// The text of the editor goes as it is.
    public func edited(_ text: FormattedText) { applied = text }

    private func finish() {
        running = nil
        onBusy?(false)
    }

    /// Another chat, or another text: what is on its way is forgotten.
    public func cancel() { if running != nil { finish() } }

    /// True: the text waits, or must not be sent again.
    func takes(_ change: ((inout SendOptions) -> Void)?) -> Bool {
        let content = pane.field.content
        if applied == content { applied = nil; cancel(); return false }
        applied = nil
        guard let chat = pane.writeChatId, pane.room == nil, !HistoryStore.isSecret(chat), account.store.chats[chat]?.type != "chatTypeSecret",
              let saved = AIEditorSession.parameters(chat, account) else { return false }
        if running != nil { return true }
        if failed == content { failed = nil; return false }
        failed = nil
        let id = UUID(), place = pane.destination
        running = id
        onBusy?(true)
        func done(_ text: FormattedText?) {
            guard running == id else { return }
            finish()
            guard pane.destination == place, pane.editing == nil, pane.field.content == content, AIEditorSession.parameters(chat, account)?.json() == saved.json() else { return }
            guard let text, !text.trimmed.isEmpty else { failed = content; onFailure?(); return }
            pane.field.set(text)
            applied = pane.field.content
            pane.submit(change)
        }
        account.client.send(AIEditorSession.request(content, fix: saved.bool("fix_text"), to: saved.string("translate_to_language_code") ?? "", style: saved.string("style_name") ?? "",
                                                    emoji: saved.bool("add_emojis"))) { done(AIEditorSession.answer($0)) }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { done(nil) }
        return true
    }
}
