import AlkuCore
import AlkuLoom
import Foundation

var messageSummaries: MessageSummaries?

/// Summarize in the menu of a message Telegram can sum up.
///   --demo-summary   a long message to try it on (demo mode only)
func installSummaries(_ app: AppContext) {
    let summaries = MessageSummaries(account: app.account, history: app.history, translation: app.settings.translation, strings: app.strings)
    summaries.onToast = { app.modals.toast($0) }
    summaries.onChanged = { id in
        app.after(0.1) { if app.history.chatId != nil, !app.history.rows(forMessage: id).isEmpty { revealMessage(id) } }
    }
    app.actions.extras?.summarizes = summaries.offers
    app.actions.extras?.onSummarize = { summaries.summarize($0) }
    messageSummaries = summaries
    app.demo?.installSummaries()
    guard let demo = app.demo, app.flag("--demo-summary") else { return }
    app.after(0.5) {
        guard let chat = app.pane.chatId else { return }
        demo.pushLong(to: chat, after: app.account.history.messages(chat).last?.id ?? 1)
    }
}
