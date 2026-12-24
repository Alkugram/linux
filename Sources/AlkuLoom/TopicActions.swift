import AlkuCore
import Foundation
import TDClient

/// What a topic's menu offers and does (the Mac's ForumUI context menu, ChatListRowItem's for topics), and the
/// requests that create and change topics.
public final class TopicActions {
    let account: Account
    let strings: Strings
    public var confirm: (String, String) async -> Bool = { _, _ in false }
    public var onNotice: (String) -> Void = { _ in }
    /// The topic is gone: whoever shows it leaves.
    public var onRemoved: (Int64, SendOptions.Topic) -> Void = { _, _ in }
    public var onEdit: (TopicSummary) -> Void = { _ in }
    /// A topic's name as rows show it.
    public var title: (TopicSummary) -> String = { $0.name }

    public init(account: Account, strings: Strings) {
        self.account = account
        self.strings = strings
    }

    // MARK: The menu

    public func menu(_ topic: TopicSummary) -> [MenuItem] {
        var items: [MenuItem] = []
        let pin = topic.isPinned ? MenuItem("unpin", "ChatList.Context.Unpin", "Unpin", icon: "menu_unpin") : MenuItem("pin", "ChatList.Context.Pin", "Pin", icon: "menu_pin")
        let read = MenuItem("read", "ChatList.Context.MaskAsRead", "Mark As Read", icon: "menu_read")
        let delete = MenuItem("delete", "ChatList.Context.Delete", "Delete", destructive: true, icon: "menu_delete")
        switch topic.topic {
        case .thread: break
        case .forum:
            let rights = TopicRights(account.store, topic.chatId)
            if topic.unread > 0 || topic.mentions > 0 || topic.reactions > 0 { items.append(read) }
            if rights.canPin { items.append(pin) }
            items.append(account.topics.isMuted(topic) ? MenuItem("unmute", "ChatList.Context.Unmute", "Unmute", icon: "menu_unmuted")
                                                       : MenuItem("mute", "ChatList.Context.Mute", "Mute", icon: "menu_mute"))
            if rights.canEdit(topic) { items.append(MenuItem("edit", "ForumTopic.Title.Edit", "Edit Topic", icon: "menu_edit")) }
            if topic.isGeneral, rights.canManage {
                items.append(topic.isHidden ? MenuItem("unhide", "ChatList.Context.UnhideGeneral", "Unhide", icon: "menu_show")
                                            : MenuItem("hide", "ChatList.Context.HideGeneral", "Hide", icon: "menu_hide"))
            }
            if rights.canClose(topic) {
                items.append(topic.isClosed ? MenuItem("reopen", "ChatList.RowItem.ReopenTopic", "Reopen Topic", icon: "menu_play")
                                            : MenuItem("close", "ChatList.RowItem.CloseTopic", "Close Topic", icon: "menu_pause"))
            }
            if rights.canDelete(topic) { items += [.separator, delete] }
        case .directMessages:
            items.append(topic.unread > 0 || topic.isMarkedUnread ? read : MenuItem("unread", "ChatList.Context.MaskAsUnread", "Mark As Unread", icon: "menu_unread"))
            items += [.separator, delete]
        case .savedMessages:
            items += [pin, .separator, delete]
        }
        return items
    }

    @MainActor public func perform(_ item: String, _ topic: TopicSummary) async {
        let chat = topic.chatId
        switch (item, topic.topic) {
        case ("edit", _): onEdit(topic)
        case ("read", _): markRead(topic)
        case ("unread", .directMessages(let id)):
            await send(TDObject("setDirectMessagesChatTopicIsMarkedAsUnread", ["chat_id": chat, "topic_id": id, "is_marked_as_unread": true]))
        case ("pin", .forum(let id)), ("unpin", .forum(let id)):
            if item == "pin", let limit = pinLimit(chat) { return onNotice(strings.plural("ChatList.Context.PinError.Topics", limit)) }
            await send(TDObject("toggleForumTopicIsPinned", ["chat_id": chat, "forum_topic_id": id, "is_pinned": item == "pin"]))
        case ("pin", .savedMessages(let id)), ("unpin", .savedMessages(let id)):
            await send(TDObject("toggleSavedMessagesTopicIsPinned", ["saved_messages_topic_id": id, "is_pinned": item == "pin"]))
        case ("mute", .forum(let id)), ("unmute", .forum(let id)):
            // The topic's other settings stay as they are.
            var settings = topic.notifications?.fields ?? [:]
            settings["@type"] = "chatNotificationSettings"
            if topic.notifications == nil {
                for key in ["sound", "show_preview", "mute_stories", "story_sound", "show_story_poster", "disable_pinned_message_notifications", "disable_mention_notifications"] { settings["use_default_" + key] = true }
            }
            settings["use_default_mute_for"] = false
            settings["mute_for"] = item == "mute" ? Int(Int32.max) : 0
            await send(TDObject("setForumTopicNotificationSettings", ["chat_id": chat, "forum_topic_id": id, "notification_settings": settings]))
        case ("hide", _), ("unhide", _):
            await send(TDObject("toggleGeneralForumTopicIsHidden", ["chat_id": chat, "is_hidden": item == "hide"]))
        case ("close", .forum(let id)), ("reopen", .forum(let id)):
            await send(TDObject("toggleForumTopicIsClosed", ["chat_id": chat, "forum_topic_id": id, "is_closed": item == "close"]))
        case ("delete", _):
            let isForum = topic.peer == .none
            let text = isForum ? strings("Chat.Context.DeleteTopic", fallback: "Are you sure you want to delete this topic?")
                               : strings("peerInfo.Confirm.ClearHistory.SavedMesssages", fallback: "This will delete all messages and media in this chat from your Telegram cloud.")
            guard await confirm(title(topic), text) else { return }
            let request: TDObject
            switch topic.topic {
            case .forum(let id): request = TDObject("deleteForumTopic", ["chat_id": chat, "forum_topic_id": id])
            case .directMessages(let id): request = TDObject("deleteDirectMessagesChatTopicHistory", ["chat_id": chat, "topic_id": id])
            case .savedMessages(let id): request = TDObject("deleteSavedMessagesTopicHistory", ["saved_messages_topic_id": id])
            case .thread: return
            }
            guard await send(request) else { return }
            onRemoved(chat, topic.topic)
            account.topics.remove(chat, topic.topic)
        default: break
        }
    }

    /// `pinned_forum_topic_count_max` when that many are pinned.
    private func pinLimit(_ chat: Int64) -> Int? {
        let limit = (account.store.options["pinned_forum_topic_count_max"] as? NSNumber)?.intValue ?? 5
        return account.topics.topics(chat).filter(\.isPinned).count >= limit ? limit : nil
    }

    /// Read to its last message, like Mark as Read of a chat; others can see that, so not in shots.
    private func markRead(_ topic: TopicSummary) {
        let client = account.client, chat = topic.chatId
        guard client.tellsOthers else { return }
        if topic.unread > 0, let last = topic.lastMessage?.int("id") {
            client.send(TDObject("viewMessages", ["chat_id": chat, "message_ids": [last], "source": ["@type": ReadingController.source(topic.topic)], "force_read": true]))
        }
        switch topic.topic {
        case .forum(let id):
            if topic.mentions > 0 { client.send(TDObject("readAllForumTopicMentions", ["chat_id": chat, "forum_topic_id": id])) }
            if topic.reactions > 0 { client.send(TDObject("readAllForumTopicReactions", ["chat_id": chat, "forum_topic_id": id])) }
        case .directMessages(let id):
            if topic.isMarkedUnread { client.send(TDObject("setDirectMessagesChatTopicIsMarkedAsUnread", ["chat_id": chat, "topic_id": id, "is_marked_as_unread": false])) }
            if topic.reactions > 0 { client.send(TDObject("readAllDirectMessagesChatTopicReactions", ["chat_id": chat, "topic_id": id])) }
        default: break
        }
    }

    // MARK: Requests

    private func text(_ error: Error) -> String { (error as? TDError)?.message ?? strings("UnknownError", fallback: "An error occurred, please try again later.") }

    @MainActor @discardableResult
    public func send(_ request: TDObject) async -> Bool {
        do { _ = try await account.client.request(request); return true } catch {
            onNotice(text(error))
            return false
        }
    }

    /// The colours TDLib takes for a topic without an emoji (`forumTopicIcon`).
    public static let colors = [0x6FB9F0, 0xFFD67E, 0xCB86DB, 0x8EEE98, 0xFF93B2, 0xFB6F5F]

    /// A new topic's id, or the error's words.
    @MainActor public func create(_ chat: Int64, name: String, color: Int, emoji: Int64) async -> (id: Int?, error: String) {
        do {
            let info = try await account.client.request(TDObject("createForumTopic", ["chat_id": chat, "name": name, "is_name_implicit": false,
                "icon": ["@type": "forumTopicIcon", "color": color, "custom_emoji_id": String(emoji)] as [String: Any]]))
            return (info.int("forum_topic_id").map { Int($0) }, "")
        } catch { return (nil, text(error)) }
    }

    /// Changes a topic's name and icon, and whether General is shown; "" or the error's words. What did not change is nil.
    @MainActor public func edit(_ chat: Int64, _ id: Int, name: String?, emoji: Int64?, hidden: Bool?) async -> String {
        do {
            if name != nil || emoji != nil {
                _ = try await account.client.request(TDObject("editForumTopic", ["chat_id": chat, "forum_topic_id": id, "name": name ?? "",
                                                                                 "edit_icon_custom_emoji": emoji != nil, "icon_custom_emoji_id": String(emoji ?? 0)]))
            }
            if let hidden { _ = try await account.client.request(TDObject("toggleGeneralForumTopicIsHidden", ["chat_id": chat, "is_hidden": hidden])) }
            return ""
        } catch { return text(error) }
    }
}
