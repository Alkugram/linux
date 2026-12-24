import AlkuCore
import Foundation
import TDClient

/// AlkuGram's Spy Mode, Ghost Mode and chat rules at the one door every request passes (`TDClient.holdsBack`): what they
/// forbid is not sent, whichever part of the app asks for it. Reading for oneself (Mark as Read in a menu, which TDLib gets
/// with `force_read`) still works: the user asked for that.
public enum PrivacyGate {
    public static func holdsBack(_ request: TDObject, rules: ChatRules, myId: Int64?) -> Bool {
        let chat = request.int("chat_id") ?? 0
        switch request.type {
        case "viewMessages": return !request.bool("force_read") && !rules.sendsReads(chat)
        case "openMessageContent": return !rules.sendsReads(chat)
        // News: the read mark reads the channels up to it, and the rest tells what the user did with a post.
        case "readNewsfeed": return !rules.sendsReads(request.object("position")?.int("chat_id") ?? 0)
        case "sendNewsfeedEvent", "sendMessageViewMetrics": return !rules.sendsReads(chat)
        case "viewNewsfeedSponsoredMessage", "clickNewsfeedSponsoredMessage": return rules.isSpying
        // One's own stories: nobody is told, and TDLib loads their viewers.
        case "openStory", "closeStory": return rules.isSpying && request.int("story_poster_chat_id") != myId
        // The other side sees the effect of a clicked emoji as it sees typing.
        case "sendChatAction", "clickAnimatedEmojiMessage": return !rules.sendsTyping(chat)
        case "setOption": return request.string("name") == "online" && request.object("value")?.bool("value") == true && rules.isGhost
        default: return false
        }
    }
}

/// Tells Telegram whether the user is online, by the Mac's rule (SharedWakeupManager): while AlkuGram is in front, or as
/// long as it runs with Always Online; never in Ghost Mode. TDLib repeats it by itself and tells the server only changes.
public final class OnlineStatus {
    let account: Account, settings: LocalSettings
    public var inForeground = false { didSet { if inForeground != oldValue { update() } } }
    public private(set) var isOnline = false

    public init(account: Account, settings: LocalSettings) {
        self.account = account
        self.settings = settings
    }

    public static func shows(inForeground: Bool, settings: LocalSettings) -> Bool {
        (inForeground || AlkuGramSwitch.alwaysOnline.isOn(in: settings)) && !AlkuGramSwitch.ghostMode.isOn(in: settings)
    }

    /// After the account signed in, and after one of the switches changed. A TDLib that starts is offline.
    public func update() {
        guard account.client.tellsOthers, account.authState == .ready else { return }
        let online = Self.shows(inForeground: inForeground, settings: settings)
        guard online != isOnline else { return }
        isOnline = online
        account.client.send(TDObject("setOption", ["name": "online", "value": ["@type": "optionValueBoolean", "value": online] as [String: Any]]))
    }
}

/// Chats and folders that open with the passcode (AlkuGramChatRules on the Mac, where it is Touch ID or the password).
public final class ChatLocks {
    public static let foldersKey = "alkugram.lockedFolders"
    let rules: ChatRules, settings: LocalSettings
    /// Seconds that only grow.
    var clock: () -> Double = { ProcessInfo.processInfo.systemUptime }
    private var chats: [Int64: Double] = [:], folders: [Int64: Double] = [:]

    public init(_ settings: LocalSettings) {
        self.settings = settings
        rules = ChatRules(settings)
    }

    /// -1: until AlkuGram goes to the background; 0: every time (three seconds); otherwise seconds.
    private func holds(_ time: Double?) -> Bool {
        guard let time else { return false }
        switch AlkuGramNumber.chatLockInterval.value(in: settings) {
        case -1: return true
        case 0: return clock() - time < 3
        case let seconds: return clock() - time < Double(seconds)
        }
    }

    public func isOpen(chat: Int64) -> Bool { !rules.has(ChatRules.locked, chat) || holds(chats[chat]) }
    public func opened(chat: Int64) { chats[chat] = clock() }

    private var lockedFolders: Set<Int64> { Set((settings.value(Self.foldersKey) as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.int64Value }) }
    public func isLocked(folder: Int64) -> Bool { lockedFolders.contains(folder) }
    public func isOpen(folder: Int64) -> Bool { !isLocked(folder: folder) || holds(folders[folder]) }
    public func opened(folder: Int64) { folders[folder] = clock() }
    public func setLocked(folder: Int64, _ locked: Bool) {
        var ids = lockedFolders
        if locked { ids.insert(folder); opened(folder: folder) } else { ids.remove(folder) }
        settings.set(Self.foldersKey, ids.sorted())
    }

    /// AlkuGram went to the background.
    public func lockAll() {
        guard AlkuGramNumber.chatLockInterval.value(in: settings) <= 0 else { return }
        chats = [:]
        folders = [:]
    }
}

extension Account {
    /// Whether the chat's content must not be copied or saved here: a secret chat's never, a protected one's unless "Save in
    /// Protected Chats" is on. Forwarding is the server's to refuse.
    public func keepsContent(_ chatId: Int64, settings: LocalSettings = .shared) -> Bool {
        if HistoryStore.isSecret(chatId) || store.chats[chatId]?.type == "chatTypeSecret" { return true }
        return store.chats[chatId]?.raw.bool("has_protected_content") == true && !AlkuGramSwitch.ignoreCopyProtection.isOn(in: settings)
    }
}

extension MessagePermissions {
    /// "Save in Protected Chats": the text may be copied and the file saved, but not of secret chats or of media that destroys itself.
    mutating func unprotect(_ message: HistoryMessage, isSecret: Bool, settings: LocalSettings = .shared) {
        guard AlkuGramSwitch.ignoreCopyProtection.isOn(in: settings), !isSecret, message.selfDestruct == nil, !message.isPaid else { return }
        isProtected = false
        canSave = message.file != nil
    }
}
