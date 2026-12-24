import AlkuCore
import AlkuLoom
import Foundation

/// Demo mode's `--demo-forwards`: messages forwarded by the user to a person and to Saved Messages, for the button that opens
/// what they came from (ShareButton.swift).
func installForwards(_ app: AppContext) {
    guard app.demo != nil, app.flag("--demo-forwards") else { return }
    app.after(1) {
        let account = app.account, posts = account.history.messages(3001)
        let shown: [HistoryMessage?] = [posts.last { $0.photo != nil && !$0.caption.isEmpty }, posts.last { $0.contentType == "messageText" }]
        let ids: [Int64] = shown.compactMap { $0?.id }
        account.forwardMessages(ids, from: 3001, to: [2001, account.store.myId ?? 1000])
    }
}
