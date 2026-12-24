import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// Rich messages are text with entities in the bubbles (AlkuCore's RichMessage). TDLib sends a long one cut
/// (`is_full` false); the whole of it is asked for (a read) when the message is on screen.
///   --rich-message   puts one into the open chat (demo mode only)
func installRichMessages(_ app: AppContext, visible: @escaping () -> [Int64]) {
    var asked: Set<String> = [], waiting = false
    func check() {
        waiting = false
        guard let chat = app.history.chatId else { return }
        let shown = Set(visible())
        for message in app.account.history.messages(chat) where message.isCutRich && shown.contains(message.id) {
            guard asked.insert("\(chat):\(message.id)").inserted else { continue }
            Task { @MainActor in
                if let rich = try? await app.account.client.request(TDObject("getFullRichMessage", ["chat_id": chat, "message_id": message.id])), rich.type == "richMessage" {
                    app.account.history.complete(chat, message.id, rich)
                }
            }
        }
    }
    func soon() { if !waiting { waiting = true; app.after(0.2) { check() } } }
    let published = app.history.onPublished
    app.history.onPublished = { published?(); soon() }
    let scrolled = historyView.onScroll
    historyView.onScroll = { element in scrolled?(element); soon() }

    let formulas = app.flag("--demo-formulas") // alku4-textai: a rich message of formulas (DemoRich.swift)
    guard let demo = app.demo, app.flag("--rich-message") || formulas else { return }
    app.after(0.5) {
        guard let chat = app.pane.chatId else { return }
        let last = app.account.history.messages(chat).last?.id ?? 1
        demo.server.on("getFullRichMessage", DemoServer.richMessage(full: true))
        demo.server.push(TDObject("updateNewMessage", ["message": [
            "@type": "message", "id": last + 1, "chat_id": chat, "date": Int(Date().timeIntervalSince1970), "is_outgoing": false,
            "sender_id": ["@type": "messageSenderUser", "user_id": 2001] as [String: Any],
            "content": ["@type": "messageRichMessage", "message": (formulas ? DemoServer.formulas : DemoServer.richMessage(full: false)).fields] as [String: Any]] as [String: Any]]))
    }
}
