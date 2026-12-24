import Foundation

/// AlkuGram's per-chat rules, kept on this device only (AlkuGramChatRules on the Mac: the same key and bits). Linux
/// honours the lock (with the passcode), "don't send read receipts" and "hide typing"; hidden messages are not there, but
/// their bit is kept.
public struct ChatRules {
    public static let key = "alkugram.chatRules"
    public static let locked = 1 << 0
    public static let noRead = 1 << 2
    public static let noTyping = 1 << 3
    static let bits = ["rule.locked": locked, "rule.noRead": noRead, "rule.noTyping": noTyping]

    let settings: LocalSettings

    public init(_ settings: LocalSettings) { self.settings = settings }

    private var all: [String: Int] {
        (settings.value(Self.key) as? [String: Any])?.compactMapValues { ($0 as? NSNumber)?.intValue } ?? [:]
    }

    public func has(_ rule: Int, _ chatId: Int64) -> Bool { (all[String(chatId)] ?? 0) & rule != 0 }

    /// The menu items ("rule.noRead", …) that are on for a chat.
    public func on(_ chatId: Int64) -> Set<String> { Set(Self.bits.filter { has($0.value, chatId) }.map(\.key)) }

    /// Turns a menu item's rule on or off; false when Linux has no such rule yet.
    @discardableResult
    public func toggle(_ item: String, _ chatId: Int64) -> Bool {
        guard let bit = Self.bits[item] else { return false }
        var rules = all
        let value = (rules[String(chatId)] ?? 0) ^ bit
        rules[String(chatId)] = value == 0 ? nil : value
        settings.set(Self.key, rules)
        return true
    }

    var isSpying: Bool { AlkuGramSwitch.spyMode.isOn(in: settings) }
    var isGhost: Bool { AlkuGramSwitch.ghostMode.isOn(in: settings) }

    /// Whether this chat may be told it was read: not in Spy Mode, nor with the chat's own rule.
    public func sendsReads(_ chatId: Int64) -> Bool { !isSpying && !has(Self.noRead, chatId) }

    /// Whether this chat may be told what the user is doing: not in Ghost Mode, nor with the chat's own rule.
    public func sendsTyping(_ chatId: Int64) -> Bool { !isGhost && !has(Self.noTyping, chatId) }
}
