import AlkuCore
import Foundation
import TDClient

/// Posts suggested to a channel in its direct messages: what a message's menu offers (the Mac's buttons under such a
/// message: Approve, Decline, Suggest Changes), and the requests.
public final class SuggestedPosts {
    let account: Account
    let pane: ChatPaneLibrary
    let strings: Strings

    public init(account: Account, pane: ChatPaneLibrary, strings: Strings) {
        self.account = account
        self.pane = pane
        self.strings = strings
    }

    public func menu(_ items: [MenuItem], for message: HistoryMessage) -> [MenuItem] {
        guard let post = message.suggestedPost, message.deletedAt == nil else { return items }
        var more = [MenuItem("suggest.terms", "", pane.termsText(post.terms), kind: .info)]
        if post.canApprove { more.append(MenuItem("suggest.approve", "Chat.Message.Suggest.Markup.Approve", "Approve", icon: "menu_check")) }
        if post.canDecline { more.append(MenuItem("suggest.decline", "Chat.Message.Suggest.Markup.Decline", "Decline", destructive: true, icon: "menu_clear_history")) }
        // "If the post can be approved or declined, then changes to the post can also be suggested"; one's own offer too.
        if post.state == .pending { more.append(MenuItem("suggest.offer", "Chat.Message.Suggest.Markup.SuggestChanges", "Suggest Changes", icon: "menu_edit")) }
        return more + [.separator] + items
    }

    /// Whether a chat takes suggested posts: a channel's direct messages, for the one writing to it.
    public func takesPosts(_ chatId: Int64) -> Bool {
        guard let group = account.store.chats[chatId]?.raw.object("type")?.int("supergroup_id").flatMap({ account.store.supergroups[$0] }) else { return false }
        return group.bool("is_direct_messages_group") && !group.bool("is_administered_direct_messages_group")
    }

    /// A channel one can write to.
    public func hasDirectMessages(_ chatId: Int64) -> Bool {
        account.store.chats[chatId]?.raw.object("type")?.int("supergroup_id").flatMap { account.store.supergroups[$0] }?.bool("has_direct_messages_group") ?? false
    }

    /// The chat with a channel's direct messages.
    @MainActor public func directMessages(of chatId: Int64) async -> Int64? {
        guard let id = await account.fullInfo(chatId)?.int("direct_messages_chat_id"), id != 0 else { return nil }
        if account.store.chats[id] == nil { _ = try? await account.client.request(TDObject("getChat", ["chat_id": id])) }
        return account.store.chats[id] == nil ? nil : id
    }

    /// Whether agreeing to these terms takes Stars or TON from the user: the writer pays, the channel gets.
    public func pays(_ terms: SuggestedPostTerms, chat: Int64) -> Bool { !terms.isFree && !isAdministered(chat) }

    public func isAdministered(_ chatId: Int64) -> Bool { account.topics.kind(chatId) == .directMessages }

    /// `date`: when to publish, if the suggestion left it open (0: now).
    @MainActor public func approve(_ message: HistoryMessage, date: Int) async throws {
        _ = try await account.client.request(TDObject("approveSuggestedPost", ["chat_id": message.chatId, "message_id": message.id, "send_date": date]))
    }

    @MainActor public func decline(_ message: HistoryMessage, comment: String) async throws {
        _ = try await account.client.request(TDObject("declineSuggestedPost", ["chat_id": message.chatId, "message_id": message.id, "comment": comment]))
    }

    /// Other terms for a pending post.
    @MainActor public func offer(_ message: HistoryMessage, _ terms: SuggestedPostTerms) async throws {
        let options: [String: Any] = ["@type": "messageSendOptions", "suggested_post_info": terms.td]
        _ = try await account.client.request(TDObject("addOffer", ["chat_id": message.chatId, "message_id": message.id, "options": options]))
    }
}
