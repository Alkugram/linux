import AlkuCore
import Foundation
import TDClient

/// One desktop notification, as the Mac's NotificationListener words it: the chat's title, the sender in groups, the
/// message's preview (or the locked text when previews are off or the chat is secret), the chat's avatar.
public struct DesktopNotification: Equatable {
    public var chatId: Int64
    public var messageId: Int64
    public var title: String
    public var body: String
    public var image: String?
    /// What it sounds like (NotificationTone); the app plays it, the notification itself is silent.
    public var tone = "default"
    /// The forum's topic, or the one writing to a channel, that it opens.
    public var topic: SendOptions.Topic?

    public init(chatId: Int64, messageId: Int64, title: String, body: String, image: String? = nil, tone: String = "default", topic: SendOptions.Topic? = nil) {
        self.tone = tone
        self.topic = topic
        self.chatId = chatId
        self.messageId = messageId
        self.title = title
        self.body = body
        self.image = image
    }
}

/// Which new messages notify (branch mac4-desktop): `updateNewMessage` from others, unless notifications are off
/// ("notifications.enabled"), the chat is muted (its own `mute_for`, or its scope's when it uses the default:
/// `updateScopeNotificationSettings` for private chats, groups and channels), the message is silent or old, or the
/// chat is open in the active window; while AlkuGram is the active window nothing notifies unless "notifications.inFocus"
/// is on. "notifications.previews" off, or previews off for the chat or its kind, shows the Mac's locked text instead of
/// the message. New reactions to the user's messages notify as Settings ▸ Notifications ▸ Reactions says.
public final class NotificationPolicy {
    let store: Store
    /// LocalSettings' "notifications.*" switches.
    public var setting: (String) -> Bool
    /// One of the Mac's strings by key, with its English text.
    public var localize: (String, String) -> String
    /// Whether the chat is open in the focused window (no notification then, as on the Mac).
    public var isChatVisible: (Int64) -> Bool = { _ in false }
    /// Whether AlkuGram's window has the focus.
    public var isActive: () -> Bool = { false }
    /// Tones kept on this device (LocalSettings).
    public var localTone: (String) -> String? = { _ in nil }
    private var reactions: TDObject?
    /// The reactions already told, by chat, message and sender.
    private var toldReactions: Set<String> = []

    /// The same for a topic of a chat; nil: as `isChatVisible` says.
    public var isTopicVisible: ((Int64, SendOptions.Topic) -> Bool)?
    /// Topics with their names and their own mutes.
    public var topics: TopicStore?
    /// The chat's avatar as an image file, for the notification's picture.
    public var avatarPath: (Int64) -> String? = { _ in nil }
    /// AlkuGram is locked with its passcode: notifications say neither who wrote nor what.
    public var isLocked: () -> Bool = { false }
    /// Whose account it is for, when several notify (the Mac's "Chat → name").
    public var accountName: () -> String? = { nil }
    private func titled(_ title: String) -> String { accountName().map { "\(title) → \($0)" } ?? title }
    /// Messages older than this (seconds) do not notify (TDLib sends missed ones after a reconnect).
    public var maxAge: TimeInterval = 120
    public var now: () -> Date = Date.init

    /// Each chat's own setting: whether it follows its scope, and its mute time.
    private var chatSettings: [Int64: (useDefault: Bool, muteFor: Int64)] = [:]
    /// The scopes' mute times by scope type ("notificationSettingsScopePrivateChats", …).
    private var scopeMute: [String: Int64] = [:]

    public init(store: Store, setting: @escaping (String) -> Bool, localize: @escaping (String, String) -> String = { $1 }) {
        self.store = store
        self.setting = setting
        self.localize = localize
    }

    /// Follows the updates the policy needs (call before the store applies them, or after: it keeps its own copy).
    public func apply(_ update: TDObject) {
        switch update.type {
        case "updateNewChat":
            if let chat = update.object("chat"), let id = chat.int("id"), let settings = chat.object("notification_settings") { remember(id, settings) }
        case "updateChatNotificationSettings":
            if let id = update.int("chat_id"), let settings = update.object("notification_settings") { remember(id, settings) }
        case "updateScopeNotificationSettings":
            if let scope = update.object("scope")?.type, let settings = update.object("notification_settings") {
                scopeMute[scope] = settings.int("mute_for") ?? 0
            }
        case "updateReactionNotificationSettings":
            reactions = update.object("notification_settings")
        default:
            break
        }
    }

    /// Whether the message's text may show: the chat's own setting, else its kind's.
    func showsPreview(_ chat: ChatSummary) -> Bool {
        if let own = chat.raw.object("notification_settings"), own.fields["use_default_show_preview"] != nil, !own.bool("use_default_show_preview") { return own.bool("show_preview") }
        guard let scope = store.scopeNotifications[Store.notificationScope(chat.raw)], scope.fields["show_preview"] != nil else { return true }
        return scope.bool("show_preview")
    }

    private func mayShow(_ chatId: Int64, _ topic: SendOptions.Topic? = nil) -> Bool {
        var visible = isChatVisible(chatId)
        if let topic, let isTopicVisible { visible = isTopicVisible(chatId, topic) }
        return setting("notifications.enabled") && !visible && (!isActive() || setting("notifications.inFocus"))
    }

    /// The notification for a new reaction to the user's message (`updateMessageUnreadReactions`).
    func reactionNotification(for update: TDObject) -> DesktopNotification? {
        guard let chatId = update.int("chat_id"), let messageId = update.int("message_id"), let chat = store.chats[chatId] else { return nil }
        let fresh = update.objects("unread_reactions").filter { reaction in
            let sender = reaction.object("sender_id"), type = reaction.object("type")
            return toldReactions.insert("\(chatId):\(messageId):\(sender?.int("user_id") ?? sender?.int("chat_id") ?? 0):\(type?.string("emoji") ?? "\(type?["custom_emoji_id"] ?? "")")").inserted
        }
        guard let reaction = fresh.last, mayShow(chatId), !isMuted(chatId) else { return nil }
        let sender = reaction.object("sender_id")
        switch reactions?.object("message_reaction_source")?.type {
        case "reactionNotificationSourceNone": return nil
        case "reactionNotificationSourceContacts": guard let user = sender?.int("user_id"), store.users[user]?.raw.bool("is_contact") == true else { return nil }
        default: break
        }
        var body = localize("Notification.Reaction.Hidden", "New reaction to your message")
        if setting("notifications.previews"), reactions?.bool("show_preview") ?? true, chat.type != "chatTypeSecret" {
            let emoji = reaction.object("type")?.string("emoji") ?? "❤"
            body = [senderName(sender), emoji].compactMap { $0 }.joined(separator: ": ")
        }
        let server = NotificationTone.id(reactions?.int("sound_id") ?? -1)
        let own = server == "default" ? localTone(NotificationTone.key(category: "reactions")) ?? server : server
        return DesktopNotification(chatId: chatId, messageId: messageId, title: titled(chat.title), body: body, image: avatarPath(chatId),
                                   tone: own == "default" ? localTone("notifications.tone") ?? own : own)
    }

    private func remember(_ chatId: Int64, _ settings: TDObject) {
        chatSettings[chatId] = (settings.bool("use_default_mute_for"), settings.int("mute_for") ?? 0)
    }

    /// The scope a chat's default settings come from.
    func scope(_ chat: ChatSummary) -> String {
        let type = chat.raw.object("type")
        switch type?.type {
        case "chatTypeBasicGroup": return "notificationSettingsScopeGroupChats"
        case "chatTypeSupergroup": return type?.bool("is_channel") == true ? "notificationSettingsScopeChannelChats" : "notificationSettingsScopeGroupChats"
        default: return "notificationSettingsScopePrivateChats"
        }
    }

    public func isMuted(_ chatId: Int64) -> Bool {
        guard let chat = store.chats[chatId] else { return false }
        if let own = chatSettings[chatId] {
            if own.useDefault { return (scopeMute[scope(chat)] ?? 0) > 0 }
            return own.muteFor > 0
        }
        return chat.muted
    }

    /// The notification for an `updateNewMessage`, or nil when it should not show.
    public func notification(for update: TDObject) -> DesktopNotification? {
        if update.type == "updateMessageUnreadReactions" { return reactionNotification(for: update) }
        guard update.type == "updateNewMessage", let message = update.object("message"), setting("notifications.enabled"),
              !message.bool("is_outgoing"), let chatId = message.int("chat_id"), let chat = store.chats[chatId] else { return nil }
        if message.object("sending_state") != nil || message.object("scheduling_state") != nil { return nil }
        if let date = message.int("date"), now().timeIntervalSince1970 - Double(date) > maxAge { return nil }
        if let myId = store.myId, message.object("sender_id")?.int("user_id") == myId { return nil }
        // Topics that stand for themselves: a forum's, and people's messages to a channel (a thread's is its group's).
        var topic = SendOptions.Topic(message.object("topic_id"))
        switch topic {
        case .forum, .directMessages: break
        default: topic = nil
        }
        let known = topic.flatMap { topics?.topic(chatId, $0) }
        guard !(known?.ownMute ?? isMuted(chatId)) else { return nil }
        guard mayShow(chatId, topic) else { return nil }
        if isLocked() {
            return DesktopNotification(chatId: chatId, messageId: message.int("id") ?? 0, title: DesktopNotifier.appName,
                                       body: localize("Notification.LockedPreview", "You have a new message"), image: nil)
        }
        let type = chat.raw.object("type")
        let secret = type?.type == "chatTypeSecret"
        let isGroup = type?.type == "chatTypeBasicGroup" || (type?.type == "chatTypeSupergroup" && type?.bool("is_channel") != true)
        var body: String
        if setting("notifications.previews"), !secret, showsPreview(chat) {
            body = Self.masked(MessagePreview.text(message), message)
            if isGroup, !ServiceText.isService(message), let name = senderName(message.object("sender_id")), !name.isEmpty { body = name + ": " + body }
        } else {
            body = localize("Notification.LockedPreview", "You have a new message")
        }
        return DesktopNotification(chatId: chatId, messageId: message.int("id") ?? 0, title: titled((known?.name).flatMap { $0.isEmpty ? nil : "\(chat.title) → \($0)" } ?? chat.title), body: body,
                                   image: avatarPath(chatId), tone: NotificationTone.effective(chat.raw, store: store, local: localTone), topic: topic)
    }

    /// Words under a spoiler stay hidden, as in the chat list.
    static func masked(_ body: String, _ message: TDObject) -> String {
        let content = message.object("content")
        guard let own = content?.object("text") ?? content?.object("caption"), let text = own.string("text"), !text.isEmpty else { return body }
        return body.replacingOccurrences(of: text, with: MessagePreview.masked(text, own.objects("entities")))
    }

    func senderName(_ sender: TDObject?) -> String? {
        if let userId = sender?.int("user_id") { return store.users[userId]?.name }
        if let chatId = sender?.int("chat_id") { return store.chats[chatId]?.title }
        return nil
    }
}

/// Desktop notifications through org.freedesktop.Notifications (GDBus): Notify with the app's name and icon, the
/// avatar as `image-path`, a "default" action; ActionInvoked opens the chat. A chat's notifications are withdrawn
/// (CloseNotification) once it has been read.
public final class DesktopNotifier {
    public static let appName = "AlkuGram"
    public static let desktopEntry = "org.alkugram.AlkuGram"

    public let bus: DBusConnection
    public let policy: NotificationPolicy
    /// The notification's chat was clicked.
    public var onOpen: ((Int64) -> Void)?
    /// The same when it was about a topic (nil: `onOpen`).
    public var onOpenTopic: ((Int64, SendOptions.Topic) -> Void)?
    /// The desktop's leave to come to the front, sent just before a click is told of (ActivationToken): without it
    /// Wayland keeps the window behind and says that it is ready.
    public var onActivationToken: ((String) -> Void)?
    /// Each notification shown (the command line logs it).
    public var onShow: ((DesktopNotification, UInt32) -> Void)?
    public var log: (String) -> Void = { FileHandle.standardError.write(Data("alkugram: \($0)\n".utf8)) }
    /// The ids the notification server gave, by chat.
    private(set) var shown: [UInt32: Int64] = [:]
    private var shownTopics: [UInt32: (topic: SendOptions.Topic, message: Int64)] = [:]

    public init(bus: DBusConnection, policy: NotificationPolicy) {
        self.bus = bus
        self.policy = policy
        bus.subscribe(sender: nil, path: "/org/freedesktop/Notifications", interface: "org.freedesktop.Notifications", signal: nil) { [weak self] member, args in
            self?.signal(member, args)
        }
    }

    func signal(_ member: String, _ args: DBusValue) {
        guard let id = args[0]?.asUInt32, let chatId = shown[id] else { return }
        switch member {
        case "ActivationToken":
            if let token = args[1]?.asString { onActivationToken?(token) }
        case "ActionInvoked":
            log("notification \(id) clicked: opening chat \(chatId)")
            if let topic = shownTopics[id]?.topic, let onOpenTopic { onOpenTopic(chatId, topic) } else { onOpen?(chatId) }
        case "NotificationClosed":
            shown[id] = nil
            shownTopics[id] = nil
        default:
            break
        }
    }

    /// Follows an update: a new message may notify; a read chat withdraws its notifications.
    public func handle(_ update: TDObject) {
        policy.apply(update)
        if let notification = policy.notification(for: update) {
            if case .forum(let id)? = notification.topic, let topics = policy.topics {
                // The topic's name and mute may not be known yet.
                topics.whenKnown(notification.chatId, id) { [weak self] in
                    if let self, let notification = self.policy.notification(for: update) { self.show(notification) }
                }
            } else { show(notification) }
        }
        if update.type == "updateChatReadInbox", update.int("unread_count") == 0, let chatId = update.int("chat_id") { withdraw(chatId) }
        if update.type == "updateForumTopic", let chatId = update.int("chat_id"), let id = update.int("forum_topic_id") {
            withdraw(chatId, topic: .forum(Int(id)), upTo: update.int("last_read_inbox_message_id") ?? 0)
        } else if update.type == "updateDirectMessagesChatTopic", let topic = update.object("topic"), let chatId = topic.int("chat_id"), let id = topic.int("id") {
            withdraw(chatId, topic: .directMessages(id), upTo: topic.int("last_read_inbox_message_id") ?? 0)
        }
    }

    /// Notify's arguments (susssasa{sv}i).
    static func arguments(_ n: DesktopNotification) -> DBusValue {
        var hints: [(String, DBusValue)] = [("desktop-entry", .string(desktopEntry)), ("category", .string("im.received")),
                                            ("x-alkugram-chat", .string(String(n.chatId))), ("suppress-sound", .bool(true))]
        if let image = n.image { hints.append(("image-path", .string(image))) }
        return .tuple([.string(appName), .uint32(0), .string(desktopEntry), .string(n.title), .string(n.body),
                       .strings(["default", "Open"]), .dict(hints), .int32(-1)])
    }

    public func show(_ notification: DesktopNotification) {
        bus.call("org.freedesktop.Notifications", path: "/org/freedesktop/Notifications", interface: "org.freedesktop.Notifications",
                 method: "Notify", arguments: Self.arguments(notification)) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(reply):
                guard let id = reply[0]?.asUInt32 else { return }
                self.shown[id] = notification.chatId
                self.shownTopics[id] = notification.topic.map { ($0, notification.messageId) }
                self.onShow?(notification, id)
            case let .failure(error):
                self.log("notification for chat \(notification.chatId): \(error)")
            }
        }
    }

    /// A topic was read up to a message.
    func withdraw(_ chatId: Int64, topic: SendOptions.Topic, upTo message: Int64) {
        close(shown.filter { $0.value == chatId && shownTopics[$0.key].map { $0.topic == topic && $0.message <= message } == true }.map(\.key))
    }

    public func withdraw(_ chatId: Int64) { close(shown.filter { $0.value == chatId }.map(\.key)) }

    private func close(_ ids: [UInt32]) {
        for id in ids {
            shown[id] = nil
            shownTopics[id] = nil
            bus.call("org.freedesktop.Notifications", path: "/org/freedesktop/Notifications", interface: "org.freedesktop.Notifications",
                     method: "CloseNotification", arguments: .tuple([.uint32(id)]))
        }
    }
}

/// The unread badge on the dock or launcher icon: the Unity LauncherEntry API (KDE, Dash to Dock, Plank and others),
/// `com.canonical.Unity.LauncherEntry.Update` with the app's desktop file and `count` / `count-visible`.
/// The number is TDLib's (`updateUnreadChatCount` / `updateUnreadMessageCount` for the main list, unmuted), as the
/// Mac's badge: chats or messages ("notifications.countMessages"), without the channels or groups that
/// "notifications.channels" / "notifications.groups" leave out, nothing when "notifications.badge" is off.
public final class LauncherBadge {
    public static let appURI = "application://org.alkugram.AlkuGram.desktop"
    let bus: DBusConnection?
    let store: Store
    public var setting: (String) -> Bool
    /// The last count sent (nil: none yet).
    public private(set) var sent: Int?
    private var unreadMessages = 0
    private var pending = false
    public var onSend: ((Int) -> Void)?
    /// What the other accounts add to it.
    public var others: () -> Int = { 0 }

    public init(bus: DBusConnection?, store: Store, setting: @escaping (String) -> Bool) {
        self.bus = bus
        self.store = store
        self.setting = setting
    }

    /// The launcher's sign that the app wants attention (the Mac bounces its Dock icon); taken back when the window is active.
    public private(set) var isUrgent = false
    public func setUrgent(_ on: Bool) {
        let on = on && setting("notifications.attention")
        guard on != isUrgent else { return }
        isUrgent = on
        bus?.emit(path: "/org/alkugram/AlkuGram", interface: "com.canonical.Unity.LauncherEntry", signal: "Update",
                  arguments: .tuple([.string(Self.appURI), .dict([("urgent", .bool(on))])]))
    }

    public func handle(_ update: TDObject) {
        switch update.type {
        case "updateUnreadMessageCount":
            guard ChatListKind(update.object("chat_list")) == .main else { return }
            unreadMessages = Int(update.int("unread_unmuted_count") ?? 0)
        case "updateUnreadChatCount", "updateChatReadInbox", "updateChatNotificationSettings", "updateChatUnreadMentionCount":
            break
        default:
            return
        }
        schedule()
    }

    /// Sends the count once the current burst of updates is applied.
    public func schedule() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            self?.pending = false
            self?.send()
        }
    }

    /// The badge's number now.
    public func count() -> Int {
        guard setting("notifications.badge") else { return 0 }
        let messages = setting("notifications.countMessages")
        var total = messages ? unreadMessages : (store.unreadChats[.main]?.unmuted ?? 0)
        // The kinds left out: their unmuted unread chats the store knows of.
        let groups = setting("notifications.groups"), channels = setting("notifications.channels")
        if !groups || !channels {
            for id in store.everydayList(.main) {
                guard let chat = store.chats[id], !chat.muted, chat.unreadCount > 0 else { continue }
                let type = chat.raw.object("type")
                let channel = type?.type == "chatTypeSupergroup" && type?.bool("is_channel") == true
                let group = type?.type == "chatTypeBasicGroup" || (type?.type == "chatTypeSupergroup" && !channel)
                if (channel && !channels) || (group && !groups) { total -= messages ? chat.unreadCount : 1 }
            }
        }
        return max(0, total)
    }

    public func send() {
        let count = count() + others()
        guard count != sent else { return }
        sent = count
        bus?.emit(path: "/org/alkugram/AlkuGram", interface: "com.canonical.Unity.LauncherEntry", signal: "Update",
                  arguments: .tuple([.string(Self.appURI), .dict([("count", .int64(Int64(count))), ("count-visible", .bool(count > 0))])]))
        onSend?(count)
    }
}
