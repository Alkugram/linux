import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import TDClient

// What a click on a reply does when the reply has a quote or answers a message of another chat (mac8-select;
// ChatController+FocusActions.swift). Tried in the demo with
//   --open 2005 --pointer "hit:quoted:51007"

private var quoteNonce = 0

/// Lights up a part of a message for 3 seconds (ChatLoomDrawnRowMotion.quoteHold).
func showQuote(_ states: [String: [String: Value]]) {
    quoteNonce += 1
    let nonce = quoteNonce
    rowStates.set("quote", states)
    guard !states.isEmpty else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if quoteNonce == nonce { rowStates.set("quote", [:]) } }
}

/// The replied message: in this chat with its quote lit up, or in the chat it is from.
func openReplied(_ id: Int64) {
    guard let chat = history.chatId, let message = account.history.messages(chat).first(where: { $0.id == id }) else { return }
    if let original = message.replyTo { revealMessage(original, quote: message.replyQuote); return }
    guard let original = message.repliedElsewhere else { return }
    Task { @MainActor in
        if original.chatId != 0, account.store.chats[original.chatId] == nil {
            _ = try? await account.client.request(TDObject("getChat", ["chat_id": original.chatId])) // a read; it comes as an update
        }
        guard original.id != 0, let rights = ChatRights(original.chatId, account.store), rights.isMember || rights.isPublic else {
            app.modals.toast(privateNotice(original.chatId))
            return
        }
        guard history.chatId == chat else { return } // another chat was opened meanwhile
        openChat(original.chatId, over: true)
        app.after(app.demo == nil ? 0.8 : 0.3) {
            if history.chatId == original.chatId { revealMessage(original.id, quote: message.replyQuote) }
        }
    }
}

private func privateNotice(_ chat: Int64) -> String {
    switch ChatRights(chat, account.store)?.kind {
    case .channel?: return app.strings("Chat.ToastQuoteChatUnavailbalePrivateChannel", fallback: "This quote is from a private channel")
    case .supergroup?, .gigagroup?, .basicGroup?: return app.strings("Chat.ToastQuoteChatUnavailbalePrivateGroup", fallback: "This quote is from a private group")
    default: return app.strings("Chat.ToastQuoteChatUnavailbalePrivateChat", fallback: "This quote is from a private chat")
    }
}
