import Foundation

/// What a context menu offers, in the order Telegram for macOS puts it (ChatMessageMenuItems.swift): Reply; the poll;
/// Translate, Copy Text, Copy Message Link, the media's items, Save As…; Edit, Pin, Forward, Select; who read it;
/// Report, Delete; its emoji packs; "edited …"; then AlkuGram's Edit History and the plugin item "Сколько символов"
/// (MessageExtras.swift has what is asked for apart). Items carry a string key (`Message.Context.Reply1`, …) and a fallback; the host
/// localizes them. `icon` names the Mac's `MenuAnimation` glyph, `shortcut` the letter of its ⌘ key equivalent and
/// `submenu` the chevron the Mac draws for an item with a submenu (Forward's recent chats).
public struct MenuItem: Equatable {
    public enum Kind: Equatable { case action, separator, info }
    public var id: String
    public var key: String
    public var fallback: String
    public var kind: Kind
    public var destructive: Bool
    public var icon: String
    public var shortcut: String
    public var submenu: Bool
    /// A word or an emoji at the right, where a shortcut stands (a reader's reaction).
    public var detail = ""

    public init(_ id: String, _ key: String, _ fallback: String, kind: Kind = .action, destructive: Bool = false,
                icon: String = "", shortcut: String = "", submenu: Bool = false) {
        self.id = id
        self.key = key
        self.fallback = fallback
        self.kind = kind
        self.destructive = destructive
        self.icon = icon
        self.shortcut = shortcut
        self.submenu = submenu
    }

    public static let separator = MenuItem("-", "", "", kind: .separator)
}

/// What TDLib allows for a message (`getMessageProperties`), with `is_pinned` from the message itself. Without the
/// server (demo mode) `guess` derives the same from the message and the chat.
public struct MessagePermissions: Equatable {
    public var canReply = false
    public var canEdit = false
    public var canPin = false
    public var isPinned = false
    public var canForward = false
    public var canDelete = false
    public var canLink = false
    public var canReport = false
    /// The message has a file that may leave the app (Save As…).
    public var canSave = false
    /// It can be answered from another chat, also where nobody but administrators writes.
    public var canReplyElsewhere = false
    /// Content the chat or its sender does not let out: no copying.
    public var isProtected = false

    public init(canReply: Bool = false, canEdit: Bool = false, canPin: Bool = false, isPinned: Bool = false, canForward: Bool = false,
                canDelete: Bool = false, canLink: Bool = false, canReport: Bool = false, canSave: Bool = false) {
        self.canReply = canReply
        self.canEdit = canEdit
        self.canPin = canPin
        self.isPinned = isPinned
        self.canForward = canForward
        self.canDelete = canDelete
        self.canLink = canLink
        self.canReport = canReport
        self.canSave = canSave
    }

    /// From TDLib's `messageProperties`. Report: the Mac's canReportMessage offers it for others' messages outside
    /// private chats.
    public init(properties: [String: Any], message: HistoryMessage, isPrivate: Bool, isPinned: Bool) {
        func flag(_ name: String) -> Bool { properties[name] as? Bool ?? false }
        canReply = flag("can_be_replied")
        canReplyElsewhere = flag("can_be_replied_in_another_chat")
        canEdit = flag("can_be_edited")
        canPin = flag("can_be_pinned")
        self.isPinned = isPinned
        canForward = flag("can_be_forwarded")
        canDelete = flag("can_be_deleted_only_for_self") || flag("can_be_deleted_for_all_users")
        canLink = flag("can_get_link")
        canReport = !message.isOutgoing && !isPrivate
        canSave = flag("can_be_saved") && message.file != nil
        isProtected = flag("has_protected_content_by_current_user") || flag("has_protected_content_by_other_user")
    }

    /// Without the server: what the user may do going by the message and the chat. `canSend`: whether the user can post
    /// in the chat; `canPin`: admins and private chats; `canLink`: supergroups and channels; `canDeleteOthers`: admins
    /// (and private chats, where a message can be deleted for oneself). A message AlkuGram kept after it was deleted can
    /// be deleted here too: only its local copy goes.
    public static func guess(_ message: HistoryMessage, canSend: Bool, isPrivate: Bool, canPin: Bool, canLink: Bool = false,
                             canDeleteOthers: Bool? = nil) -> MessagePermissions {
        let deleted = message.deletedAt != nil
        let live = !message.isService && !deleted
        // Secret chats have no forwarding, editing, pinning or links to messages.
        let secret = HistoryStore.isSecret(message.chatId)
        return MessagePermissions(
            canReply: live && canSend,
            canEdit: live && !secret && message.isOutgoing && (message.contentType == "messageText" || message.photo != nil || message.poll != nil),
            canPin: canPin && !deleted && !secret,
            canForward: live && !secret,
            canDelete: deleted || message.isOutgoing || (canDeleteOthers ?? isPrivate),
            canLink: canLink && !deleted,
            canReport: !message.isOutgoing && !isPrivate && !deleted,
            canSave: message.file != nil)
    }
}

public enum MessageMenu {
    /// AlkuGram's sample plugin item (the Mac's "Ключевые слова" plugin adds it with AlkuGram.addMessageAction; its
    /// title is the plugin's own text in every language).
    public static let characterCountTitle = "Сколько символов"

    /// The items for a message, as the Mac builds them for the same permissions.
    public static func items(for message: HistoryMessage, permissions p: MessagePermissions, editedAt: String? = nil,
                             characterCount: Bool = true, quotes: Bool = false, extras: MessageExtras = MessageExtras()) -> [MenuItem] {
        var blocks: [[MenuItem]] = []
        if !message.isService, p.canReply || p.canReplyElsewhere {
            // Where one cannot write, the reply goes to a chat chosen next.
            var reply = [MenuItem(p.canReply ? "reply" : "replyElsewhere", "Message.Context.Reply1", "Reply", icon: "menu_reply", shortcut: p.canReply ? "R" : "")]
            // Only with a part of its text selected, as on the Mac.
            if quotes, !p.isProtected, !copyText(message).isEmpty, message.deletedAt == nil {
                reply.append(MenuItem(p.canReply ? "quote" : "quoteElsewhere", "Chat.Message.Context.Quote", "Quote", icon: "menu_quote"))
            }
            blocks.append(reply)
        }
        var copy: [MenuItem] = []
        if !message.isService, !p.isProtected, !copyText(message).isEmpty {
            // The Mac gives Copy Text ⌘C for a text message, none for a caption.
            copy.append(MenuItem("copy", "Chat.Context.CopyText", "Copy Text", icon: "menu_copy",
                                 shortcut: message.contentType == "messageText" ? "C" : ""))
        }
        if p.canLink, !message.isService {
            copy.append(MenuItem("link", "MessageContext.CopyMessageLink1", "Copy Message Link", icon: "menu_copy_link"))
        }
        var second: [MenuItem] = [], vote: [MenuItem] = []
        if let poll = message.poll, !poll.isClosed, message.deletedAt == nil {
            if poll.canRetract { vote.append(MenuItem("poll.retract", "Chat.Poll.Unvote", "Retract Vote", icon: "menu_retract_vote")) }
            if p.canEdit {
                vote.append(MenuItem("poll.stop", poll.isQuiz ? "Chat.Quiz.Stop" : "Chat.Poll.Stop", poll.isQuiz ? "Stop Quiz" : "Stop Poll", icon: "menu_stop_poll"))
            }
        }
        blocks.append(vote)
        let save = p.canSave ? MenuItem("save", "Chat.Context.SaveMedia", "Save As...", icon: "menu_save_as", shortcut: "S") : nil
        blocks.append(thirdBlock(message, copy: copy, save: save, extras))
        // What is sealed cannot be edited in place: the edit would put the text there for everyone.
        if p.canEdit, !message.isService, message.poll == nil, !HiddenCarrier.isIn(message.text) { second.append(MenuItem("edit", "Message.Context.Edit", "Edit", icon: "menu_edit", shortcut: "E")) }
        if message.deletedAt == nil {
            // The Mac has the option's row in the poll itself, the task's here.
            if message.content?.bool("can_add_option") == true { second.append(MenuItem("addOption", "ChatPoll.AddOption", "Add an Option", icon: "menu_add")) }
            if message.content?.object("list")?.bool("can_add_tasks") == true { second.append(MenuItem("addTasks", "Chat.ContextMenu.AddTask", "Add a Task", icon: "menu_add")) }
        }
        if p.canPin {
            second.append(p.isPinned ? MenuItem("unpin", "Message.Context.Unpin", "Unpin", icon: "menu_unpin")
                                     : MenuItem("pin", "Message.Context.Pin", "Pin", icon: "menu_pin"))
        }
        if p.canForward, !message.isService {
            second.append(MenuItem("forward", "Message.Context.Forward", "Forward", icon: "menu_forward", submenu: true))
        }
        if !message.isService, message.deletedAt == nil {
            second.append(MenuItem("select", "Message.Context.Select", "Select", icon: "menu_select_messages"))
        }
        blocks.append(second)
        if let readers = extras.readers {
            blocks.append([MenuItem("readers", "", "", icon: readers.reactionCount > 0 ? "menu_reactions" : "menu_seen", submenu: !readers.isPrivate)])
        }
        var fifth: [MenuItem] = []
        if p.canReport { fifth.append(MenuItem("report", "Message.Context.Report", "Report", icon: "menu_report")) }
        if p.canDelete { fifth.append(MenuItem("delete", "Message.Context.Delete", "Delete", destructive: true, icon: "menu_delete")) }
        blocks.append(fifth)
        if !extras.emojiSets.isEmpty, !message.isService {
            blocks.append([MenuItem("emojiSets", "", "", icon: "menu_smile")])
        }
        if let editedAt, !message.isService, message.editDate > 0 {
            blocks.append([MenuItem("edited", "", editedAt, kind: .info, icon: "menu_edited")])
        }
        // AlkuGram: every stored version of an edited message.
        if !message.isService, !message.edits.isEmpty {
            blocks.append([MenuItem("history", "", "Edit History", icon: "menu_edit")])
        }
        // AlkuGram: the plugin's character count.
        if characterCount, !message.isService {
            blocks.append([MenuItem("count", "", characterCountTitle, icon: "menu_apps")])
        }
        var result: [MenuItem] = []
        for block in blocks where !block.isEmpty {
            if !result.isEmpty { result.append(.separator) }
            result.append(contentsOf: block)
        }
        return result
    }

    /// The old entry point: permissions guessed from the chat.
    public static func items(for message: HistoryMessage, canSend: Bool, isPrivate: Bool, canPin: Bool, canLink: Bool = false,
                             editedAt: String? = nil, characterCount: Bool = false) -> [MenuItem] {
        items(for: message, permissions: .guess(message, canSend: canSend, isPrivate: isPrivate, canPin: canPin, canLink: canLink),
              editedAt: editedAt, characterCount: characterCount)
    }

    /// What the plugin's item reports: "N символов, M слов" (text.length counts UTF-16 units, as JavaScript does).
    public static func characterCountText(_ message: HistoryMessage) -> String {
        let text = message.text
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.isEmpty ? 0 : trimmed.split(whereSeparator: { $0.isWhitespace }).count
        return "\(text.utf16.count) символов, \(words) слов"
    }

    /// The Mac's shortcut hint for `letter` (⌘R); Linux shows Ctrl+R.
    public static func shortcutText(_ letter: String, linux: Bool = true) -> String {
        letter.isEmpty ? "" : (linux ? "Ctrl+" : "⌘") + letter.uppercased()
    }

    /// What Copy Text copies: the message's text or caption (not the "Photo"/"Video" a caption-less media message is
    /// described with).
    public static func copyText(_ message: HistoryMessage) -> String {
        guard let content = message.content else { return message.text }
        return content.object("text")?.string("text") ?? content.object("caption")?.string("text") ?? ""
    }

    /// The text Edit History shows (and copies), as the Mac's alert words it: the current text first, then the
    /// earlier versions, newest first.
    public static func editHistoryText(_ message: HistoryMessage, now: String = "Now", version: String = "Version") -> String {
        let versions = [message.text] + message.edits.reversed()
        return versions.enumerated().map { index, text in
            let label = index == 0 ? now : "\(version) \(versions.count - index)"
            return "— \(label) —\n\(text)"
        }.joined(separator: "\n\n")
    }

    /// Telegram for macOS's chat menu (the header's ⋯ button, ChatController+Menus.swift): Info, Mute/Unmute, then
    /// Clear History and Delete/Leave.
    public static func chatItems(muted: Bool, isPrivate: Bool, isChannel: Bool, isGroup: Bool) -> [MenuItem] {
        var items: [MenuItem] = [
            MenuItem("info", "Chat.Context.Info", "Info", icon: "menu_show_info"),
            muted ? MenuItem("unmute", "Chat.Context.DisableNotifications", "Unmute", icon: "menu_unmuted")
                  : MenuItem("mute", "Chat.Context.EnableNotifications", "Mute", icon: "menu_mute"),
            .separator,
            MenuItem("clear", "Chat.Context.ClearHistory", "Clear Chat History", icon: "menu_clear_history"),
        ]
        if isPrivate { items.append(MenuItem("delete", "ChatList.Context.DeleteChat", "Delete Chat", destructive: true, icon: "menu_delete")) }
        else if isChannel { items.append(MenuItem("leave", "ChatList.Context.LeaveChannel", "Leave Channel", destructive: true, icon: "menu_leave")) }
        else if isGroup { items.append(MenuItem("leave", "ChatList.Context.LeaveGroup", "Leave Group", destructive: true, icon: "menu_leave")) }
        return items
    }
}
