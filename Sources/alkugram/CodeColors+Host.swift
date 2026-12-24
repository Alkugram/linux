import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// The colours of code blocks (CodeColors.swift): the chat is drawn again when a block was read.
///   --demo-code   puts messages with code in several languages into the open chat (demo mode only)
func installCodeColors(_ app: AppContext) {
    CodeColors.shared.onReady { [weak app] in app?.history.setNeedsUpdate() }
    guard let demo = app.demo, app.flag("--demo-code") else { return }
    app.after(0.5) {
        guard let chat = app.pane.chatId else { return }
        demo.pushCode(to: chat, after: app.account.history.messages(chat).last?.id ?? 1)
    }
}
