import AlkuCore
import Foundation
import LoomCore
import TDClient

/// What the composer suggests while the user types (ChatInterfaceStateContextQueries.swift on the Mac): members for
/// "@na", recent hashtags for "#ta", emoji for ":smi" or a first word, stickers for a lone emoji. Bots' commands and
/// inline results come before these and share the panel (`BotSuggestions`).
public final class ComposerSuggestions {
    /// An emoji to put into the text.
    public enum Clue: Equatable {
        case text(String)
        case custom(Int64, alt: String)
    }

    public enum Found {
        case members([UserSummary])
        case hashtags([String])
        case emoji([Clue])
        case stickers([TDObject])
    }

    let account: Account
    let entertainment: Entertainment
    let settings: LocalSettings
    let languages: [String]
    /// The query the panel answers and what was found for it.
    public private(set) var query: ComposerQuery?
    public private(set) var found: Found?
    public var onChange: (() -> Void)?
    /// How long a first word rests before its emoji are looked for.
    public var delay: TimeInterval = 0.3

    private var chat: Int64?
    private var turn = 0
    /// The inline bots used last, once they were asked for.
    private var inlineBots: [Int64]?

    public init(account: Account, entertainment: Entertainment, settings: LocalSettings = .shared, language: String = "en") {
        self.account = account
        self.entertainment = entertainment
        self.settings = settings
        languages = Array(Set([language, "en"])).sorted()
    }

    public func stop() {
        turn += 1
        query = nil
        guard found != nil else { return }
        found = nil
        onChange?()
    }

    /// The composer's text, caret or chat changed. The chat is the one written to.
    public func update(_ content: FormattedText, caret: Int, chat: Int64?, editing: Bool) {
        guard let chat, let query = ComposerQuery.find(content.text, caret: caret, editing: editing) else { return stop() }
        if query == self.query, chat == self.chat { return }
        let same = self.query.map { Self.sameKind($0.kind, query.kind) } == true && chat == self.chat
        self.query = query
        self.chat = chat
        turn += 1
        // The old list stays while the same sign's next letters are looked for.
        if !same, found != nil { found = nil; onChange?() }
        switch query.kind {
        case let .mention(atStart): members(query.text, chat, bots: atStart && !editing)
        case .hashtag: hashtags(query.text)
        case let .emoji(predicted):
            guard !predicted || settings.bool(Self.predictionKey) else { return stop() }
            emoji(query.text, predicted: predicted)
        case let .swap(alone):
            let custom = content.entities.contains { $0.object("type")?.type == "textEntityTypeCustomEmoji" && $0.int("offset") == 0 }
            guard alone, !custom else { return stop() }
            stickers(query.text, chat)
        }
    }

    public static let predictionKey = "stickers.predictEmoji"

    private static func sameKind(_ a: ComposerQuery.Kind, _ b: ComposerQuery.Kind) -> Bool {
        switch (a, b) {
        case (.mention, .mention), (.hashtag, .hashtag), (.emoji, .emoji): return true
        default: return false
        }
    }

    private func answer(_ turn: Int, _ found: Found?) {
        guard turn == self.turn else { return }
        self.found = found
        onChange?()
    }

    // MARK: Members

    private func members(_ text: String, _ chat: Int64, bots: Bool) {
        let turn = turn, text = text.lowercased()
        func ask() {
            account.client.send(TDObject("searchChatMembers", ["chat_id": chat, "query": text, "limit": 50])) { [weak self] result in
                guard let self, turn == self.turn else { return }
                let ids = result.objects("members").compactMap { $0.object("member_id")?.int("user_id") }
                let list = self.members(ids.compactMap { self.account.store.users[$0] }, matching: text, chat: chat, bots: bots ? Array((self.inlineBots ?? []).prefix(max(0, AlkuGramNumber.mentionInlineBotsLimit.value))) : [])
                self.answer(turn, list.isEmpty ? nil : .members(list))
            }
        }
        guard bots, inlineBots == nil else { return ask() }
        account.client.send(TDObject("getRecentInlineBots")) { [weak self] result in
            self?.inlineBots = result["user_ids"].flatMap { $0 as? [Any] }?.compactMap { ($0 as? NSNumber)?.int64Value } ?? []
            if turn == self?.turn { ask() }
        }
    }

    /// Recent inline bots, then the members who wrote last, then the rest by name.
    func members(_ users: [UserSummary], matching text: String, chat: Int64, bots: [Int64]) -> [UserSummary] {
        func fits(_ user: UserSummary) -> Bool {
            text.isEmpty || user.username?.lowercased().hasPrefix(text) == true
                || user.name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(text) }
        }
        let type = account.store.chats[chat]?.raw.object("type")
        let channel = type?.type == "chatTypeSupergroup" && type?.bool("is_channel") == true
        var last: [Int64: Int] = [:]
        for (index, message) in account.history.messages(chat).suffix(100).reversed().enumerated() where !message.isService {
            if let id = message.senderUserId, last[id] == nil { last[id] = index }
        }
        let known = users.filter { $0.id != account.store.myId && !$0.name.isEmpty && fits($0) && (!channel || $0.raw.object("type")?.bool("is_inline") == true) }
            .sorted { a, b in
                switch (last[a.id], last[b.id]) {
                case let (x?, y?): return x < y
                case (_?, nil): return true
                case (nil, _?): return false
                default: return a.name.localizedCompare(b.name) == .orderedAscending
                }
            }
        var seen = Set<Int64>()
        return (bots.compactMap { account.store.users[$0] }.filter(fits) + known).filter { seen.insert($0.id).inserted }
    }

    /// The text a chosen member leaves: "@username ", or their first name as a mention of them.
    public static func mention(_ user: UserSummary) -> FormattedText {
        if let name = user.username, !name.isEmpty { return FormattedText("@" + name + " ") }
        let name = user.firstName.isEmpty ? user.name : user.firstName
        return FormattedText(name, entities: [TDObject("textEntity", ["offset": 0, "length": name.utf16.count, "type": ["@type": "textEntityTypeMentionName", "user_id": user.id] as [String: Any]])]) + FormattedText(" ")
    }

    // MARK: Hashtags

    private func hashtags(_ text: String) {
        let turn = turn
        account.client.send(TDObject("searchHashtags", ["prefix": text, "limit": 50])) { [weak self] result in
            let tags = (result["hashtags"] as? [String] ?? []).map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
                .filter { $0.lowercased().hasPrefix(text.lowercased()) }
            self?.answer(turn, .hashtags(tags))
        }
    }

    // MARK: Emoji

    private func emoji(_ text: String, predicted: Bool) {
        let turn = turn
        if text.isEmpty {
            // ":" alone: the ones used last.
            let premium = entertainment.isPremium
            return answer(turn, .emoji((premium ? entertainment.recentCustom.map { .custom($0.id, alt: $0.alt) } : []) + entertainment.recent.map { .text(entertainment.skinned($0)) }))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (predicted ? delay : 0)) { [weak self] in
            guard let self, turn == self.turn else { return }
            self.account.client.send(TDObject("searchEmojis", ["text": text, "input_language_codes": self.languages])) { [weak self] result in
                guard let self, turn == self.turn else { return }
                // Short words match whole keywords only.
                let whole = text.count < 3
                var seen = Set<String>()
                let emojis = result.objects("emoji_keywords").filter { !whole || $0.string("keyword")?.lowercased() == text.lowercased() }
                    .compactMap { $0.string("emoji") }.filter { seen.insert($0).inserted }
                guard !emojis.isEmpty else { return self.answer(turn, nil) }
                let offersCustom = self.entertainment.isPremium && self.settings.string("stickers.suggestEmoji") != "off"
                if offersCustom { self.entertainment.sets.loadPacks() } // read when first needed: the next word has them
                let custom = offersCustom ? self.entertainment.sets.matches(Set(emojis)) : []
                self.answer(turn, .emoji(custom.prefix(30).map { .custom($0.id, alt: $0.alt) } + emojis.map { .text(self.entertainment.skinned($0)) }))
            }
        }
    }

    /// A clue as text.
    public static func text(_ clue: Clue) -> FormattedText {
        switch clue {
        case let .text(emoji): return FormattedText(emoji)
        case let .custom(id, alt):
            let alt = alt.isEmpty ? "⭐" : alt
            return FormattedText(alt, entities: [TDObject("textEntity", ["offset": 0, "length": alt.utf16.count,
                                                                         "type": ["@type": "textEntityTypeCustomEmoji", "custom_emoji_id": String(id)] as [String: Any]])])
        }
    }

    // MARK: Stickers

    private func stickers(_ emoji: String, _ chat: Int64) {
        let turn = turn, mode = settings.string("stickers.suggest") ?? "all"
        guard mode != "none" else { return stop() }
        account.client.send(TDObject("getStickers", ["sticker_type": ["@type": "stickerTypeRegular"], "query": emoji, "limit": 100, "chat_id": chat])) { [weak self] result in
            guard let self, turn == self.turn else { return }
            let mine = result.objects("stickers")
            guard mode == "all" else { return self.answer(turn, mine.isEmpty ? nil : .stickers(mine)) }
            // Telegram's own, after the user's.
            self.account.client.send(TDObject("searchStickers", ["sticker_type": ["@type": "stickerTypeRegular"], "emojis": emoji, "query": "",
                                                                 "input_language_codes": self.languages, "offset": 0, "limit": 100])) { [weak self] result in
                var seen = Set<Int64>()
                let all = (mine + result.objects("stickers")).filter { seen.insert($0.object("sticker")?.int("id") ?? 0).inserted }
                self?.answer(turn, all.isEmpty ? nil : .stickers(all))
            }
        }
    }

    /// The rows of stickers in a panel `width` wide (makeStickerEntries: as many as fit at 80 points each).
    public struct StickerRows {
        public var side: Double
        public var perRow: Int
        public var spacing: Double

        public init(width: Double) {
            side = width / max(1, (width / 80).rounded(.down))
            perRow = max(1, Int((width / side).rounded()))
            spacing = (width - (side - 4) * Double(perRow)) / Double(perRow + 1)
        }

        public func x(_ column: Int) -> Double { spacing + Double(column) * (spacing + side - 4) }
    }
}
