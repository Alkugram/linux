import TDClient
import AlkuCore
import AlkuLoom
import Foundation

/// Create Group in a private chat's menu, and the demo's marks beside names (`--demo-marks`).
func installMarks(_ app: AppContext, chatMenu: ChatMenuController) {
    // `--demo-deleted`: every other message of the open chat deleted by its sender, for AlkuGram's look of kept ones.
    if app.flag("--demo-deleted"), let demo = app.demo {
        app.after(1.5) {
            guard let chat = app.pane.chatId else { return }
            let ids = app.account.history.messages(chat).filter { !$0.isService }.map(\.id).enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
            demo.server.push(TDObject("updateDeleteMessages", ["chat_id": chat, "message_ids": ids, "is_permanent": true, "from_cache": false]))
        }
    }
    chatMenu.onCreateGroup = { chat in
        guard let user = app.account.store.chats[chat]?.userId else { return }
        composeHost?.startGroup(with: [user])
    }
    if app.demo != nil, app.flag("--demo-marks") {
        app.after(0.2) {
            for update in DemoMarks.updates(app.account.store) { app.account.store.apply(update); app.account.onChange?(update.type) }
        }
    }
}
