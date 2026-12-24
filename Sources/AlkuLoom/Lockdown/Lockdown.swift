import AlkuCore
import Foundation
import TDClient

/// Lockdown Mode (the Mac's LockdownMode): thirteen rules that hold while it is on. Kept on this device
/// (`lockdown.enabled`, `lockdown.rule.<category>`); nothing about it is sent anywhere.
/// Who does something risky asks `authorize`; what only shows or loads something asks `rule(_:scope:)`.
public enum Lockdown {
    public enum Rule: String, CaseIterable, Comparable {
        case allow, ask, never
        private var strictness: Int { self == .allow ? 0 : self == .ask ? 1 : 2 }
        public static func < (a: Rule, b: Rule) -> Bool { a.strictness < b.strictness }
    }

    /// What the rule is asked for. `extended`: what the default rule leaves alone and only a stricter one covers.
    public enum Scope { case baseline, extended }

    public enum Category: String, CaseIterable {
        case nonContactChats, bots, media, automaticMedia, riskyFiles, links, miniApps, webEmbeds, webPayments, advancedWebFeatures, rareImageFormats,
             destructiveActions, assistant

        public var supported: [Rule] {
            switch self {
            case .automaticMedia, .webEmbeds, .webPayments, .advancedWebFeatures, .rareImageFormats: return [.allow, .never]
            default: return [.allow, .ask, .never]
            }
        }

        public var standard: Rule {
            switch self {
            case .bots, .webEmbeds: return .allow
            case .automaticMedia, .webPayments, .advancedWebFeatures, .rareImageFormats: return .never
            default: return .ask
            }
        }

        var key: String { "lockdown.rule." + rawValue }
    }

    /// What the user is asked before something risky, and what they are told when a rule forbids it.
    public struct Question {
        public var title: String, text: String, action: String, blocked: String
        public init(title: String, text: String, action: String, blocked: String) { self.title = title; self.text = text; self.action = action; self.blocked = blocked }
    }

    // MARK: Rules

    static let enabledKey = "lockdown.enabled"
    public static var isEnabled: Bool { LocalSettings.shared.bool(enabledKey) }
    /// Told after the mode or a rule changed.
    public static var onChange: [() -> Void] = []

    public static func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        LocalSettings.shared.set(enabledKey, on)
        changed()
    }

    /// Call it once at the start; then every change does. Pictures are decoded on other threads, which read only this flag.
    public static func changed() {
        ImageCodec.commonOnly = rule(.rareImageFormats) != .allow
        for body in onChange { body() }
    }

    public static func stored(_ category: Category) -> Rule {
        guard let rule = LocalSettings.shared.string(category.key).flatMap(Rule.init), category.supported.contains(rule) else { return category.standard }
        return rule
    }

    public static func set(_ category: Category, _ rule: Rule) {
        guard category.supported.contains(rule), rule != stored(category) else { return }
        LocalSettings.shared.set(category.key, rule.rawValue)
        changed()
    }

    /// The rule in force.
    public static func rule(_ category: Category, _ scope: Scope = .baseline) -> Rule {
        guard isEnabled else { return .allow }
        let rule = stored(category)
        return scope == .baseline || rule > category.standard ? rule : .allow
    }

    // MARK: Asking

    /// Shows the question, and says what is blocked: the window (Lockdown+Host.swift). Without one, what would be asked is refused.
    public static var confirm: ((Question, @escaping (Bool) -> Void) -> Void)?
    public static var tell: ((String) -> Void)?

    /// `done(true)` at once when the rule allows it, after the user agreed when it asks.
    public static func authorize(_ category: Category, _ scope: Scope = .baseline, _ question: @autoclosure () -> Question, done: @escaping (Bool) -> Void) {
        switch rule(category, scope) {
        case .allow: done(true)
        case .ask:
            guard let confirm else { done(false); return }
            // The rule may have become stricter while the question was open.
            confirm(question()) { done($0 && rule(category, scope) != .never) }
        case .never:
            tell?(question().blocked)
            done(false)
        }
    }

    @MainActor
    public static func authorized(_ category: Category, _ scope: Scope = .baseline, _ question: @autoclosure () -> Question) async -> Bool {
        let question = question()
        return await withCheckedContinuation { continuation in authorize(category, scope, question) { continuation.resume(returning: $0) } }
    }

    // MARK: People

    /// The user themselves and their contacts.
    public static func isKnown(_ user: Int64, _ store: Store) -> Bool { user == store.myId || store.users[user]?.raw.bool("is_contact") == true }

    /// Whether a message's pictures wait for the user: sent by somebody who is no contact, and not shown yet by a click.
    public static func hidesMedia(_ message: HistoryMessage, _ store: Store) -> Bool {
        switch rule(.media) {
        case .allow: return false
        case .ask: return !isTrusted(message, store) && !revealed.contains(key(message))
        case .never: return !isTrusted(message, store)
        }
    }

    /// Whether stickers, round videos, previews and thumbnails wait for a click: hidden by the rule for media, or not to be fetched by themselves.
    static func waits(_ message: HistoryMessage, _ store: Store) -> Bool {
        guard mayWait else { return false }
        return hidesMedia(message, store) || !loadsAlone(message, photo: true, store) && !revealed.contains(key(message))
    }

    /// Whether anything waits at all; asked before a `HistoryMessage` is made for the question.
    static var mayWait: Bool { rule(.media) != .allow || rule(.automaticMedia) != .allow }

    static func isTrusted(_ message: HistoryMessage, _ store: Store) -> Bool { message.isOutgoing || isKnown(message.senderId, store) }

    /// Messages whose media the user chose to see; forgotten when the app closes.
    static var revealed: Set<String> = []
    static func key(_ message: HistoryMessage) -> String { "\(message.chatId):\(message.id)" }

    /// Whether something of this message may be fetched or played by itself: without the rule anything, with it photos of
    /// contacts and the user's own.
    static func loadsAlone(_ message: HistoryMessage, photo: Bool, _ store: Store) -> Bool {
        rule(.automaticMedia) == .allow || photo && isTrusted(message, store)
    }

    // MARK: Requests

    /// The scope under which a request is a destructive action; nil: it is none.
    static func destroys(_ request: TDObject) -> Scope? {
        switch request.type {
        case "deleteMessages", "deleteChatMessagesByDate", "deleteAllCallMessages": return .baseline
        case "deleteChatHistory": return request.bool("remove_from_chat_list") ? .extended : .baseline
        case "deleteChat", "leaveChat", "deleteChatMessagesBySender": return .extended
        default: return nil
        }
    }
}
