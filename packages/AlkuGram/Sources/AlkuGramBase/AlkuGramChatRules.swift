import Foundation
import PlatformServices

/// Privacy rules of one chat, stored on this device only under the same keys as on the Mac and iOS.
public struct AlkuGramChatRule: OptionSet, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Opening the chat asks for a fingerprint or the passcode.
    public static let locked = AlkuGramChatRule(rawValue: 1 << 0)
    /// The iOS value's bit; here Hidden Chats does this.
    public static let hidden = AlkuGramChatRule(rawValue: 1 << 1)
    /// Reading the chat sends no read receipts.
    public static let noRead = AlkuGramChatRule(rawValue: 1 << 2)
    /// "typing…" and other activity isn't sent to the chat.
    public static let noTyping = AlkuGramChatRule(rawValue: 1 << 3)
}

public final class AlkuGramChatRules {
    public static let shared = AlkuGramChatRules()

    private static let chatsKey = "alkugram.chatRules", foldersKey = "alkugram.lockedFolders"

    private let defaults: UserDefaults
    private let interval: () -> Int
    private let now: () -> Double
    private let lock = NSLock()
    private var rules: [Int64: AlkuGramChatRule]
    private var observers: [UUID: () -> Void] = [:]
    private var folders: Set<Int32>
    private var unlockedChats: [Int64: Double] = [:], unlockedFolders: [Int32: Double] = [:]

    public init(defaults: UserDefaults = .settings, interval: @escaping () -> Int = { AlkuGramSettingsStore.shared.current.chatLockInterval },
         now: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
        (self.defaults, self.interval, self.now) = (defaults, interval, now)
        rules = Dictionary(uniqueKeysWithValues: (defaults.dictionary(forKey: Self.chatsKey) ?? [:]).compactMap { key, value in
            Int64(key).flatMap { id in (value as? Int).map { (id, AlkuGramChatRule(rawValue: $0)) } }
        })
        folders = Set((defaults.array(forKey: Self.foldersKey) ?? []).compactMap { ($0 as? Int).flatMap(Int32.init(exactly:)) })
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    public func has(_ rule: AlkuGramChatRule, _ peerId: Int64) -> Bool { locked { rules[peerId]?.contains(rule) == true } }

    public func set(_ rule: AlkuGramChatRule, _ enabled: Bool, peerId: Int64) {
        locked {
            var value = rules[peerId] ?? []
            if enabled { value.insert(rule) } else { value.remove(rule) }
            rules[peerId] = value.isEmpty ? nil : value
            defaults.set(Dictionary(uniqueKeysWithValues: rules.map { ("\($0.key)", $0.value.rawValue) }), forKey: Self.chatsKey)
            // An open chat that was just locked locks the next time it opens.
            if rule == .locked, enabled { unlockedChats[peerId] = now() }
        }
        tell()
    }

    private func tell() { locked { Array(observers.values) }.forEach { $0() } }

    /// Calls `observer` now and after every change of a chat's rules, until the returned closure is called.
    public func observe(_ observer: @escaping () -> Void) -> () -> Void {
        let id = UUID()
        locked { observers[id] = observer }
        observer()
        return { [weak self] in self?.locked { self?.observers[id] = nil } }
    }

    /// The chats that ask before they open, for plugins and connected programs: they never see these.
    public var lockedChats: [Int64] { locked { rules.filter { $0.value.contains(.locked) }.map(\.key) } }

    public func isFolderLocked(_ id: Int32) -> Bool { locked { folders.contains(id) } }

    public func setFolderLocked(_ id: Int32, _ enabled: Bool) {
        locked {
            if enabled { folders.insert(id) } else { folders.remove(id) }
            defaults.set(folders.sorted().map(Int.init), forKey: Self.foldersKey)
        }
        tell()
    }

    /// Whether the chat may be shown without asking.
    public func isOpen(_ peerId: Int64) -> Bool {
        locked { rules[peerId]?.contains(.locked) != true || lasts(unlockedChats[peerId]) }
    }

    public func isFolderOpen(_ id: Int32) -> Bool { locked { !folders.contains(id) || lasts(unlockedFolders[id]) } }

    public func markUnlocked(_ peerId: Int64) { locked { unlockedChats[peerId] = now() } }
    public func markFolderUnlocked(_ id: Int32) { locked { unlockedFolders[id] = now() } }

    /// -1 lasts until AlkuGram goes to the background, 0 only for the opening itself.
    private func lasts(_ time: Double?) -> Bool {
        guard let time else { return false }
        switch interval() {
        case -1: return true
        case 0: return now() - time < 3
        case let seconds: return now() - time < Double(seconds)
        }
    }

    /// AlkuGram went to the background.
    public func lockAll() {
        guard interval() <= 0 else { return }
        locked { (unlockedChats, unlockedFolders) = ([:], [:]) }
        tell()
    }
}
