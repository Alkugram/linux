import AlkuCore
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore
import TDClient

/// The reactions a message can get (TDLib's `getMessageAvailableReactions`), as the strip over its menu and the full
/// picker show them. A reaction is a key: the emoji itself, or "custom:<custom emoji id>".
public struct MessageReactions: Equatable {
    /// The top reactions (the picker's first two rows).
    public var top: [String] = []
    /// The recent ones, then every other available reaction.
    public var rest: [String] = []
    /// What the user already put on the message.
    public var chosen: Set<String> = []
    /// Those only Telegram Premium users may send.
    public var premium: Set<String> = []
    /// Custom emoji reactions are allowed too (the picker offers the user's packs).
    public var allowsCustom = false
    /// The strip has the expand button (the Mac's `accessToAll`: every reaction may be sent; not in channels and
    /// groups with a chosen set, where the strip has them all).
    public var showsMore = true

    public init(top: [String] = [], rest: [String] = [], chosen: Set<String> = [], allowsCustom: Bool = false, showsMore: Bool = true) {
        self.top = top
        self.rest = rest
        self.chosen = chosen
        self.allowsCustom = allowsCustom
        self.showsMore = showsMore
    }

    /// TDLib's `availableReactions`; `chosen` as `messageReactions` marks them.
    public init(_ available: TDObject, chosen: Set<String> = [], accessToAll: Bool) {
        self.chosen = chosen
        allowsCustom = available.bool("allow_custom_emoji")
        var seen = Set<String>()
        func list(_ name: String) -> [String] {
            available.objects(name).compactMap { reaction in
                guard let key = Self.key(reaction.object("type")) ?? (reaction.object("type")?.type == "reactionTypePaid" ? Self.paid : nil) else { return nil }
                if reaction.bool("needs_premium") { premium.insert(key) }
                return seen.insert(key).inserted ? key : nil
            }
        }
        top = list("top_reactions")
        rest = list("recent_reactions") + list("popular_reactions")
        showsMore = accessToAll && !all.isEmpty
    }

    public var all: [String] { top + rest }

    /// The star reaction's key: it is paid for on its own page and never goes with addMessageReaction.
    public static let paid = "⭐"
    static let customPrefix = "custom:"

    /// The key of a TDLib `ReactionType` (nil for the paid star reaction).
    public static func key(_ type: TDObject?) -> String? {
        switch type?.type {
        case "reactionTypeEmoji": return type?.string("emoji")
        case "reactionTypeCustomEmoji": return type?.int("custom_emoji_id").map { customPrefix + String($0) }
        default: return nil
        }
    }

    public static func customId(_ key: String) -> Int64? {
        key.hasPrefix(customPrefix) ? Int64(key.dropFirst(customPrefix.count)) : nil
    }

    /// The TDLib `ReactionType` of a key.
    public static func type(_ key: String) -> [String: Any] {
        if let id = customId(key) { return ["@type": "reactionTypeCustomEmoji", "custom_emoji_id": String(id)] }
        return ["@type": "reactionTypeEmoji", "emoji": key]
    }

    /// The reactions of a `messageInteractionInfo` that are the user's.
    public static func chosen(_ info: TDObject?) -> Set<String> {
        Set((info?.object("reactions")?.objects("reactions") ?? []).filter { $0.bool("is_chosen") }.compactMap { key($0.object("type")) })
    }

    private static let qualified: [String: String] = {
        var map: [String: String] = [:]
        for section in EmojiTable.categories {
            for emoji in section.split(separator: " ").map(String.init) where map[Entertainment.stripped(emoji)] == nil { map[Entertainment.stripped(emoji)] = emoji }
        }
        return map
    }()

    /// The emoji as fonts draw it in colour: Telegram names some reactions without the variation selector ("❤").
    public static func display(_ emoji: String) -> String { qualified[Entertainment.stripped(emoji)] ?? emoji }

    /// Telegram's emoji reactions, for demo mode (which asks no server).
    public static let demo: MessageReactions = {
        let list = "👍 ❤ 🔥 🥰 👏 😁 🤔 🤯 😱 🎉 🤩 🙏 👌 🕊 😍 🐳 ❤‍🔥 🌚 🌭 💯 🤣 ⚡ 🍌 🏆 💔 🤨 😐 🍓 🍾 💋 😈 😴 😭 🤓 👻 👨‍💻 👀 🎃 🙈 😇 😨 🤝 ✍ 🤗 🫡 🎅 🎄 ☃ 💅 🤪 🗿 🆒 💘 🙉 🦄 😘 💊 🙊 😎 👾 🤷‍♂ 🤷 🤷‍♀ 😡 👎 🤬 😢 🤮 💩 🤡 🥱 🥴"
            .split(separator: " ").map(String.init)
        return MessageReactions(top: Array(list.prefix(16)), rest: Array(list.dropFirst(16)))
    }()
}

/// The full reaction picker the strip's expand button opens: Telegram for macOS's ReactionsWindowController, the
/// Mac's own `entertainment.emojies.loom` in its "reactions" mode, 320 by 300, over where the strip was. This class
/// implements the `emojies` library it imports: the top reactions, the recent and other ones, the custom emoji
/// packs (Telegram Premium), the search field and its categories. The host shows it in `alkugram.reactions.picker.loom`.
public final class ReactionPicker {
    public static let size = CGSize(width: 320, height: 300)
    static let columns = 8

    let account: Account
    /// The emoji panel: its pictures of custom emoji, its search categories and Premium state.
    let panel: Entertainment
    public var log: (String) -> Void = { FileHandle.standardError.write(Data("alkugram: \($0)\n".utf8)) }
    /// Scrolls the picker's list so that the row with this key is at the top (`offset` points below it).
    public var onScroll: ((String, CGFloat) -> Void)?
    /// The row at the top of the list, when the host can tell.
    public var topRow: (() -> String?)?
    /// The picker opened (its frame in the window and the first rows' cells carried over from the strip) or closed.
    public var onChange: (() -> Void)?

    public private(set) var isOpen = false
    public private(set) var frame = CGRect.zero
    public private(set) var reactions = MessageReactions()
    /// The cells that were on screen in the strip: they do not grow in again.
    public private(set) var carried: Value = .record([:])
    private var react: ((String, Bool) -> Void)?

    private let emitters = Entertainment.Emitters()
    private var rows: [(id: String, tab: String, minY: CGFloat, maxY: CGFloat)] = []
    /// The search's results (nil: not searching).
    public private(set) var found: [String]?
    private var searching = false
    private var generation = 0
    /// The folded packs the user opened.
    private var unfolded = Set<String>()
    /// The packs are offered: the chat takes custom emoji.
    private var packs: [TDObject] { reactions.allowsCustom ? panel.sets.packs : [] }
    /// Something for Telegram Premium only was clicked.
    public var onPremium: (() -> Void)?
    /// A pack's name was clicked.
    public var onOpenSet: ((Int64) -> Void)?

    public init(account: Account, panel: Entertainment) {
        self.account = account
        self.panel = panel
        panel.sets.watch { [weak self] in if self?.isOpen == true { self?.publish() } }
    }

    // MARK: - Opening

    /// Opens the picker over the strip whose capsule was `bar` (window coordinates): the first row of reactions lies
    /// where the strip's was (ReactionsWindowController.makeView), inside `bounds`.
    public func open(_ reactions: MessageReactions, over bar: CGRect, visible: [String], in bounds: CGSize, react: @escaping (String, Bool) -> Void) {
        self.reactions = reactions
        self.react = react
        found = nil
        searching = false
        generation += 1
        frame = Self.place(over: bar, in: bounds)
        carried = .record(Dictionary(visible.filter(reactions.top.prefix(Self.columns * 2).contains).map { ("a.reactions_popular." + $0, Value.bool(true)) }) { a, _ in a })
        isOpen = true
        panel.customEmoji.load(reactions.all.compactMap(MessageReactions.customId))
        if reactions.allowsCustom { panel.sets.loadPacks() }
        unfolded = []
        panel.loadCategories()
        publish()
        onChange?()
    }

    static func place(over bar: CGRect, in bounds: CGSize) -> CGRect {
        let x = min(max(6, bar.minX), max(6, bounds.width - 6 - size.width))
        let y = min(max(6, bar.minY - 89), max(6, bounds.height - 6 - size.height))
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    public func close() {
        guard isOpen else { return }
        isOpen = false
        react = nil
        onChange?()
    }

    private func pick(_ key: String, big: Bool) {
        // Custom emoji, and some of the others, are for Telegram Premium.
        if isLocked(key) {
            close()
            onPremium?()
            return
        }
        let react = self.react
        close()
        react?(key, big)
    }

    // MARK: - Library

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("emojies.state") { [weak self] _, _, emit in
            guard let self else { return {} }
            emit(self.state())
            return self.emitters.add(emit)
        }
        // The categories arrive in the emoji panel.
        _ = panel.emojiEmitters.add { [weak self] _ in if self?.isOpen == true { self?.publish() } }
        libraries.implementSource("emojies.visibleSection") { [weak self] args, _, emit in
            let y = CGFloat(args.first?.asDouble ?? 0) + 46 + 1
            let hit = self?.topRow?().flatMap { row in self?.rows.first { $0.id == row } } ?? self?.rows.first { $0.minY <= y && y < $0.maxY } ?? self?.rows.last
            emit(.record(["tabId": .string(hit?.tab ?? ""), "segmentId": .int(0)]))
            return {}
        }
        libraries.implement("emojies.duration") { args in .string(Entertainment.duration(args.first?.asInt ?? 0)) }
        libraries.implement("emojies.skinVariants") { _ in .list([]) }
        libraries.implement("emojies.isControlClick") { _ in .bool(false) }
        libraries.implement("emojies.mediaTime") { _ in .double(LoomCACurrentMediaTime()) }
        libraries.implementAction("emojies.search") { [weak self] args, call in
            self?.search(args.first?.asString ?? "", category: args.count > 1 ? args[1].asString ?? "" : "")
            call.reply()
        }
        libraries.implementAction("emojies.sendAnimated") { [weak self] args, call in
            if let key = args.first?.asString { self?.pick(key, big: false) }
            call.reply()
        }
        libraries.implementAction("emojies.sendLarge") { [weak self] args, call in
            if let key = args.first?.asString { self?.pick(key, big: true) }
            call.reply()
        }
        libraries.implementAction("emojies.setQuickReaction") { [weak self] args, call in
            // Stars are never given by a quick reaction.
            if let key = args.first?.asString, key != MessageReactions.paid {
                self?.send(TDObject("setDefaultReactionType", ["reaction_type": MessageReactions.type(key)]))
            }
            call.reply()
        }
        libraries.implementAction("emojies.clearRecentReactions") { [weak self] _, call in
            self?.send(TDObject("clearRecentReactions"))
            if let self {
                self.reactions.rest.removeAll { MessageReactions.customId($0) != nil }
                self.publish()
            }
            call.reply()
        }
        libraries.implementAction("emojies.copy") { [weak self] args, call in
            if let self, let key = args.first?.asString {
                self.copy?(MessageReactions.customId(key).map(self.panel.alt) ?? MessageReactions.display(key))
            }
            call.reply()
        }
        libraries.implementAction("emojies.scrollTo") { [weak self] args, call in
            if let self, let target = args.first?.asString {
                if target == "top" { self.onScroll?(self.rows.first?.id ?? "", 46) }
                else if self.rows.contains(where: { $0.id == target }) { self.onScroll?(target, 0) }
            }
            call.reply()
        }
        libraries.implementAction("emojies.revealSection") { [weak self] args, call in
            if let self, let id = args.first?.asString {
                self.unfolded.insert(id)
                _ = self.state()
            }
            call.reply()
        }
        libraries.implementAction("emojies.installPack") { [weak self] args, call in
            if let id = args.first?.asString.flatMap(Int64.init) { self?.panel.sets.install(id) }
            call.reply()
        }
        libraries.implementAction("emojies.removePack") { [weak self] args, call in
            if let id = args.first?.asString.flatMap(Int64.init) { self?.panel.sets.remove(id) }
            call.reply()
        }
        libraries.implementAction("emojies.reorderPack") { [weak self] args, call in
            if let from = args.first?.asInt, args.count > 1, let to = args[1].asInt { self?.panel.sets.movePack(from: from, to: to) }
            call.reply()
        }
        libraries.implementAction("emojies.viewSet") { [weak self] args, call in
            if let id = args.first?.asString.flatMap(Int64.init) {
                self?.close()
                self?.onOpenSet?(id)
            }
            call.reply()
        }
        libraries.implementAction("emojies.openPremium") { [weak self] _, call in
            self?.close()
            self?.onPremium?()
            call.reply()
        }
        libraries.implementAction("emojies.peek") { _, call in MediaPeek.shared.onPeek?(); call.reply() }
        for name in ["emojies.setSearchFocused", "emojies.visibility", "emojies.loadMoreSearch", "emojies.sendUnicode",
                     "emojies.dragItem", "emojies.removeRecentAnimated", "emojies.setStatus", "emojies.applyFocusFilter",
                     "emojies.devPackAction", "emojies.devItemAction", "emojies.setSkinTone", "emojies.removeRecentUnicode"] {
            libraries.implementAction(name) { _, call in call.reply() }
        }
    }

    /// Puts text on the clipboard (the cell menu's Copy).
    public var copy: ((String) -> Void)?

    private func send(_ request: TDObject) {
        guard panel.loadsFromServer else { log("reaction picker: \(request.type) (demo: nothing sent)"); return }
        account.client.send(request) { [weak self] result in
            if result.type == "error" { self?.log("reaction picker: \(request.type): \(result.string("message") ?? "failed")"); self?.account.client.tell(result) }
        }
    }

    func publish() { emitters.send(state()) }

    // MARK: - The document's record

    /// EmojiesLoomSession.buildReactionBuckets: at most two rows of top reactions, then the others (ten rows).
    static func buckets(_ reactions: MessageReactions) -> (popular: [String], rest: [String]) {
        let popular = Array(reactions.top.prefix(columns * 2))
        return (popular, Array((reactions.rest + reactions.top.dropFirst(columns * 2)).prefix(columns * 10)))
    }

    /// Not to be sent without Telegram Premium: custom emoji, and what TDLib marks so.
    func isLocked(_ key: String) -> Bool {
        !panel.isPremium && (reactions.premium.contains(key) || MessageReactions.customId(key) != nil)
    }

    func item(_ key: String) -> Value {
        let custom = MessageReactions.customId(key)
        return .record([
            "id": .string(key), "media": .string(Self.media(key)), "label": .string(custom.map(panel.alt) ?? key),
            "isPremium": .bool(custom != nil), "isCustomEmoji": .bool(custom != nil), "isAnimatedSticker": .bool(false), "isBundle": .bool(false),
            "locked": .bool(isLocked(key)),
            "selected": .string(reactions.chosen.contains(key) ? "transparent" : ""),
            "order": .null, "placeholder": .bool(false), "collectible": .bool(false),
        ])
    }

    /// The media name of a reaction's cell; `hostedLayer` draws it.
    public static func media(_ key: String) -> String {
        MessageReactions.customId(key).map { CustomEmoji.media($0) } ?? CustomEmoji.reactionPrefix + key
    }

    func state() -> Value {
        var sections: [Value] = []
        rows = []
        var y: CGFloat = 46
        func append(_ value: [String: Value], _ id: String, tab: String, height: CGFloat) {
            sections.append(.record(value))
            rows.append((id, tab, y, y + height))
            y += height
        }
        func block(_ id: String, _ keys: [String]) {
            let (value, height) = StickerSets.block(id, keys.map(item), columns: Self.columns)
            sections.append(value)
            rows.append((id, "recent", y, y + height))
            y += height
        }
        var tabs: [Value] = []
        if let found {
            for (index, start) in stride(from: 0, to: found.count, by: 24).enumerated() {
                block("search_ae_\(index)", Array(found[start..<min(found.count, start + 24)]))
            }
        } else {
            let (popular, rest) = Self.buckets(reactions)
            if !popular.isEmpty { block("reactions_popular", popular) }
            if !rest.isEmpty {
                append(["id": .string("reactions_recent_header"), "kind": .string("stickyHeader"),
                        "clearable": .bool(rest.contains { MessageReactions.customId($0) != nil })], "reactions_recent_header", tab: "recent", height: 30)
                block("reactions_recent", rest)
            }
        }
        var featured: [Value] = []
        if reactions.allowsCustom {
            tabs = panel.sets.installed.compactMap { panel.sets.tab($0, premium: panel.isPremium) }
            featured = panel.sets.trending.compactMap { panel.sets.tab($0, premium: panel.isPremium) }
            if found == nil {
                panel.sets.sections(premium: panel.isPremium, columns: Self.columns, unfolded: unfolded,
                                    item: { id, _ in self.item(MessageReactions.customPrefix + String(id)) }) { value, id, tab, height in
                    sections.append(value)
                    rows.append((id, tab, y, y + height))
                    y += height
                }
            }
        }
        let categories: [Value] = panel.emojiCategories.map {
            .record(["id": .string($0.id), "title": .string($0.title), "icon": .string($0.icon), "media": .string("")])
        }
        return .record([
            "ready": .bool(true), "mode": .string("reactions"), "isPremium": .bool(panel.isPremium), "userIsPremium": .bool(panel.isPremium),
            "isSelfChat": .bool(false), "ignorePremium": .bool(false), "isTransparent": .bool(false), "isGlass": .bool(false),
            "showsGlassSurface": .bool(false), "blackChrome": .bool(false), "isFocusSearch": .bool(true), "canDrag": .bool(false),
            "canSendLarge": .bool(true), "debugFocusFilter": .bool(false), "bottomInset": .double(0),
            "searchActive": .bool(found != nil), "searchLoading": .bool(searching), "hasMoreSearch": .bool(false),
            "categories": .list(categories), "hasRecentTab": .bool(true), "hasSegmentsTab": .bool(false),
            "recentTabIcon": .string("emojies:tab:recent:normal"), "recentTabActiveIcon": .string("emojies:tab:recent:active"),
            "segments": .list([]), "installedTabs": .list(tabs), "featuredTabs": .list(featured), "sections": .list(sections),
        ])
    }

    // MARK: - Search

    /// The available reactions (and the packs' emoji) among `emojis`, in the picker's order.
    func matches(_ emojis: Set<String>, name: String = "") -> [String] {
        let wanted = Set(emojis.map(Entertainment.stripped))
        let word = name.lowercased()
        func fits(_ emoji: String) -> Bool {
            if wanted.contains(Entertainment.stripped(emoji)) { return true }
            return !word.isEmpty && emoji.unicodeScalars.contains { ($0.properties.name ?? "").lowercased().split(separator: " ").contains { $0.hasPrefix(word) } }
        }
        var keys = reactions.all
        for set in packs { keys += set.objects("stickers").compactMap { CustomEmoji.id(of: $0).map { MessageReactions.customPrefix + String($0) } } }
        var seen = Set<String>()
        return keys.filter { key in fits(MessageReactions.customId(key).map(panel.alt) ?? key) && seen.insert(key).inserted }
    }

    public func search(_ text: String, category: String) {
        generation += 1
        let generation = self.generation
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        searching = false
        if !category.isEmpty, let group = panel.emojiCategories.first(where: { $0.id == category }) {
            found = matches(Set(group.emojis))
        } else if query.isEmpty {
            found = nil
        } else {
            // The emoji itself or a word of its Unicode name at once; TDLib's keywords when they come.
            found = matches([query], name: query)
            if panel.loadsFromServer {
                searching = true
                let languages = Array(Set([panel.strings.language, "en"]))
                account.client.send(TDObject("searchEmojis", ["text": query, "input_language_codes": languages])) { [weak self] result in
                    guard let self, generation == self.generation else { return }
                    self.found = self.matches(Set(result.objects("emoji_keywords").compactMap { $0.string("emoji") } + [query]), name: query)
                    self.searching = false
                    self.publish()
                }
            }
        }
        publish()
    }

    // MARK: - Pictures

    /// The hosted layer of a reaction's cell (the strip's and the picker's).
    public func hostedLayer(_ element: Element) -> LoomHostedLayer? { panel.customEmoji.hostedLayer(element) }
}
