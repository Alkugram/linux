import AlkuCore
import Foundation
import TDClient

/// The composer and the header in a room (QuickReplies): a quick reply's messages, the greeting, the away message, or the
/// text of a link to chat, as the Mac's ChatCustomContents and customLink modes show them.
extension ChatPaneLibrary {
    /// What the open chat is, when it is a room.
    public var room: QuickReplies.Target? { chatId.flatMap { account.replies.target($0) } }

    /// The title and the status over a room.
    public var roomTitle: (title: String, status: String)? {
        switch room {
        case .shortcut(let name)?:
            switch QuickReplies.Kind(name: name) {
            case .greeting: return (strings("ChatTitle.Business.GreetingMessages", fallback: "Greeting Messages"), "")
            case .away: return (strings("ChatTitle.Business.AwayMessages", fallback: "Away Messages"), "")
            case .reply: return (name, "")
            }
        case let .link(link, title)?: return title.isEmpty ? (link, "") : (title, link)
        case .tag(let tag, _)?: return (tag, "")
        case .welcome(let owner)?: return (strings("WelcomeMessage.Title", fallback: "Welcome Message"), account.store.chats[owner]?.title ?? "")
        case nil: return nil
        }
    }

    var roomPlaceholder: String? {
        switch room {
        case .shortcut(let name)?:
            switch QuickReplies.Kind(name: name) {
            case .greeting: return strings("ChatInput.Business.Greeting", fallback: "Greeting Message...")
            case .away: return strings("ChatInput.Business.Away", fallback: "Away Message...")
            case .reply: return strings("ChatInput.Business.QuickReply", fallback: "Quick Reply Message...")
            }
        case .link?: return strings("ChatInput.Business.Link", fallback: "Add a preset message...")
        case .welcome?: return strings("WelcomeMessage.InputPlaceholder", fallback: "Add a message…")
        case .tag?, nil: return nil
        }
    }

    var isWelcome: Bool { if case .welcome? = room { true } else { false } }
    var roomLimit: Int { isWelcome ? account.replies.welcomeLimit : account.option("quick_reply_shortcut_message_count_max", 20) }
    var roomFullText: String { isWelcome ? strings.filled("WelcomeMessage.LimitReached", "\(roomLimit)") : strings.plural("Chat.QuickReplyMessageLimitReachedText", roomLimit) }
    /// Whether a quick reply has all the messages it can have (an edit still goes).
    var isRoomFull: Bool {
        guard let chatId, editing == nil else { return false }
        switch room {
        case .shortcut?, .welcome?: break
        default: return false
        }
        return account.history.messages(chatId).count >= roomLimit
    }

    func roomTakes(_ kind: SendPermissions.Kind) -> Bool {
        if case .tag? = room { return false }
        if case .link? = room { return kind == .text }
        return kind != .poll
    }

    /// Why these messages cannot be written here.
    func roomRefusal(_ batches: [Batch]) -> String? {
        let contents = batches.joined().map { TDObject($0) }
        if case .link? = room {
            return contents.allSatisfy { $0.type == "inputMessageText" } ? nil : strings("AlkuGram.Business.LinkOnlyText", fallback: "Only text can be written here.")
        }
        if let chatId, account.history.messages(chatId).count + contents.count > roomLimit { return roomFullText }
        if isWelcome { return contents.allSatisfy(QuickReplies.takesWelcome) ? nil : strings("AlkuGram.Welcome.NotTaken", fallback: "This can't be a welcome message.") }
        return contents.allSatisfy(QuickReplies.takes) ? nil : strings("AlkuGram.Business.NotTaken", fallback: "This can't be a part of a quick reply.")
    }

    func ownAvatar(_ size: Int) -> String {
        let me = account.store.myId ?? 0
        return avatars.name(forUser: account.store.users[me], id: me, size: size)
    }

    /// The card in a room without messages.
    public var roomCard: EmptyChatCard? {
        switch room {
        case .shortcut(let name)?:
            func text(_ key: String, _ fallback: String) -> String { strings("Chat.Empty.Business." + key, fallback: fallback) }
            switch QuickReplies.Kind(name: name) {
            case .greeting:
                return EmptyChatCard(icon: "icon.businessChat.greeting", title: text("GreetingMessage", "New Greeting Message"),
                                     lines: [text("GreetingMessage.Info", "Create greetings that will be automatically sent to new customers.")])
            case .away:
                return EmptyChatCard(icon: "icon.businessChat.away", title: text("AwayMessage", "New Away Message"),
                                     lines: [text("AwayMessage.Info", "Add messages that are automatically sent when you are off.")])
            case .reply:
                return EmptyChatCard(icon: "icon.businessChat.quickReply", title: text("QuickReply", "New Quick Reply"), lines: [
                    text("QuickReply.Info1", "• Enter a message below that\nwill be sent in chats when you type **\"/%@\"**").replacingOccurrences(of: "%@", with: name),
                    text("QuickReply.Info2", "• You can access Quick Replies\nin any chat by typing \"/\" or using the Attachment menu."),
                ])
            }
        case .link(let link, _)?:
            return EmptyChatCard(icon: "icon.businessChat.link", title: strings("ChatEmpty.BusinessLink.Title", fallback: "Link to Chat"),
                                 lines: [strings("ChatEmpty.BusinessLink.Text", fallback: "Add a message that will be entered in the message input field for anyone who starts a chat with you using the link:")],
                                 link: link.replacingOccurrences(of: "https://", with: ""))
        case .welcome?:
            return EmptyChatCard(icon: "icon.businessChat.greeting", title: strings("WelcomeMessage.Empty.Title", fallback: "Welcome new members"),
                                 lines: [strings("WelcomeMessage.Empty.Text", fallback: "Add messages that will be sent automatically when someone joins.")])
        case .tag?: return EmptyChatCard(title: strings("Chat.Empty.searchHashtag", fallback: "No Messages Found"))
        case nil: return nil
        }
    }

    /// What the Mac asks before a room without messages is left: title, text; nil: nothing to lose.
    public var roomQuestion: (title: String, text: String)? {
        guard let chatId, case .shortcut(let name)? = room, account.history.messages(chatId).isEmpty else { return nil }
        let kind = QuickReplies.Kind(name: name), key = kind == .greeting ? "GreetingMessage" : kind == .away ? "AwayMessage" : "Generic"
        return (strings("QuickReply.ChatRemove\(key).Title", fallback: "Remove Shortcut"),
                strings("QuickReply.ChatRemove\(key).Text", fallback: "You didn't create a quick reply message. Exiting will remove the shortcut."))
    }
}
