import Foundation
import TDClient

/// Who is typing, recording or sending something in each chat, from `updateChatAction`.
public final class ChatActivities {
    public struct Activity: Equatable {
        public var senderId: Int64
        /// TDLib's `ChatAction` type, "chatActionTyping" and so on.
        public var action: String
        /// `chatActionWatchingAnimations`' emoji.
        public var emoji: String
        /// Which of the chat's topics it goes on in.
        public var topic: SendOptions.Topic?
        fileprivate var until: Date

        public static func == (a: Activity, b: Activity) -> Bool {
            a.senderId == b.senderId && a.action == b.action && a.emoji == b.emoji && a.topic == b.topic
        }
    }

    private var chats: [Int64: [Activity]] = [:]
    /// Called with a chat whose activities changed.
    public var onChange: ((Int64) -> Void)?
    public var now: () -> Date = { Date() }
    /// TDLib cancels a status it hears nothing new about; this forgets one whose cancel never came.
    static let lifetime: TimeInterval = 8

    public init() {}

    /// The people doing something in a chat, in the order they started.
    public func activities(_ chatId: Int64) -> [Activity] {
        guard let list = chats[chatId] else { return [] }
        let date = now()
        return list.filter { $0.until > date }
    }

    /// The same for one topic: only what goes on there.
    public func activities(_ chatId: Int64, in topic: SendOptions.Topic) -> [Activity] { activities(chatId).filter { $0.topic == topic } }

    public func handle(_ update: TDObject) {
        guard update.type == "updateChatAction", let chat = update.int("chat_id"), let sender = update.object("sender_id"),
              let senderId = sender.int("user_id") ?? sender.int("chat_id") else { return }
        let before = activities(chat)
        var list = before
        let action = update.object("action"), topic = SendOptions.Topic(update.object("topic_id"))
        if let action, action.type != "chatActionCancel" {
            let activity = Activity(senderId: senderId, action: action.type, emoji: action.string("emoji") ?? "", topic: topic, until: now().addingTimeInterval(Self.lifetime))
            if let index = list.firstIndex(where: { $0.senderId == senderId }) { list[index] = activity } else { list.append(activity) }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.lifetime + 0.1) { [weak self] in self?.expire(chat) }
        } else {
            list.removeAll { $0.senderId == senderId }
        }
        chats[chat] = list.isEmpty ? nil : list
        if list != before { onChange?(chat) }
    }

    private func expire(_ chat: Int64) {
        guard let list = chats[chat] else { return }
        let left = activities(chat)
        guard left.count != list.count else { return }
        chats[chat] = left.isEmpty ? nil : left
        onChange?(chat)
    }
}

/// Tells the open chat that the user is typing or recording (sendChatAction), as Telegram for macOS does
/// (ChatInputView, ManagedLocalInputActivities): from the first changed letter, again every five seconds while it
/// goes on, and a cancel four seconds after the last change, when the text is emptied or sent, or the chat is left.
public final class ActivitySender {
    let account: Account
    /// Whether this chat may be told (Ghost Mode, the chat's own rule).
    public var allows: (Int64) -> Bool = { _ in true }
    public var now: () -> Date = { Date() }
    static let idle: TimeInterval = 4
    static let again: TimeInterval = 5

    public private(set) var active: (chat: Int64, topic: SendOptions.Topic?, action: String)?
    private var sentAt = Date.distantPast
    private var changedAt = Date.distantPast
    private var timer: Timer?

    public init(account: Account) { self.account = account }

    /// People can be told in private chats with others and in groups, not in channels or Saved Messages.
    func canTell(_ chatId: Int64) -> Bool {
        guard chatId != account.store.myId, let chat = account.store.chats[chatId], allows(chatId) else { return false }
        return chat.raw.object("type")?.bool("is_channel") != true
    }

    /// The user changed the composer's text (not a draft being loaded, nor a message being edited).
    public func typed(_ text: String, in chatId: Int64, topic: SendOptions.Topic? = nil) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { stop(); return }
        guard active?.action != "chatActionRecordingVoiceNote", active?.action != "chatActionRecordingVideoNote" else { return }
        changedAt = now()
        start("chatActionTyping", chatId, topic)
    }

    /// A voice or round message is being recorded (until `stop`).
    public func recording(video: Bool, in chatId: Int64, topic: SendOptions.Topic? = nil) {
        start(video ? "chatActionRecordingVideoNote" : "chatActionRecordingVoiceNote", chatId, topic)
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        guard let active else { return }
        self.active = nil
        send(active.chat, active.topic, "chatActionCancel")
    }

    private func start(_ action: String, _ chatId: Int64, _ topic: SendOptions.Topic?) {
        if let active, active.chat != chatId || active.topic != topic || active.action != action { stop() }
        guard canTell(chatId) else { return }
        if active == nil || now().timeIntervalSince(sentAt) >= Self.again {
            active = (chatId, topic, action)
            sentAt = now()
            send(chatId, topic, action)
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func tick() {
        guard let active else { return }
        if active.action == "chatActionTyping" {
            if now().timeIntervalSince(changedAt) >= Self.idle { stop() }
        } else if now().timeIntervalSince(sentAt) >= Self.idle {
            // A recording is told again for as long as it goes on.
            sentAt = now()
            send(active.chat, active.topic, active.action)
        }
    }

    private func send(_ chat: Int64, _ topic: SendOptions.Topic?, _ action: String) {
        var request = TDObject("sendChatAction", ["chat_id": chat, "action": ["@type": action]])
        if let topic { request["topic_id"] = topic.td }
        account.client.send(request)
    }
}
