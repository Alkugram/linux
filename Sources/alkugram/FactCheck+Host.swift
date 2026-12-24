import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// Fact checks for a look at them:   --fact-check <long|short>   under the open chat's last message (demo mode only)
///   --fact-click <what|reveal>   clicks its "what's this?" or its arrow
func installFactCheck(_ app: AppContext) {
    guard let demo = app.demo, let kind = app.option("--fact-check") else { return }
    app.after(0.4) {
        guard let chat = app.pane.chatId, let message = app.account.history.messages(chat).last(where: { !$0.isService && $0.contentType == "messageText" && $0.text.count > 12 }) else { return }
        demo.server.push(DemoServer.factCheck(chat, message.id, long: kind == "long"))
    }
    if let click = app.option("--fact-click") { app.after(3) { clickMessage("any:factcheck:" + click) } }
}
