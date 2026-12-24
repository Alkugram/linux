import AlkuCore
import Foundation
import LoomCore
import TDClient

/// `emojies` for `entertainment.emojies.loom` in its emoji mode (EmojiesLoomLibrary.swift): the recent emoji, then
/// the eight sections of the Mac's emoji table, the search field (TDLib's `searchEmojis`, a local read of keyword
/// lists), the search categories (`getEmojiCategories`), and the custom emoji: those used last above the recent ones,
/// a tab and a section for each pack (`StickerSets`), and those the search finds.
extension Entertainment {
    struct EmojiRow {
        let id: String
        let tab: String
        let segment: Int
        let minY: CGFloat
        let maxY: CGFloat
    }

    struct EmojiCategory {
        let id: String
        let title: String
        let icon: String
        let emojis: [String]
    }

    /// The Mac's EmojiSegment.all, with its section names (Emoji.SmilesAndPeople, …).
    static let segmentIds = [1, 2, 3, 4, 5, 6, 7, 8]

    static let sections: [[String]] = {
        let excluded = Set(EmojiTable.excluded.split(separator: " ").map(String.init))
        return EmojiTable.categories.map { $0.split(separator: " ").map(String.init).filter { !excluded.contains($0) && drawable($0) } }
    }()

    /// Emoji 17 characters, which Noto Color Emoji (Emoji 16, as Linux distributions ship it) draws as boxes with the
    /// code inside: left out until the fonts have them.
    static let newerThanFont: [ClosedRange<UInt32>] = [
        0x1FA7D...0x1FA7F, 0x1FA8A...0x1FA8E, 0x1FAC7...0x1FACD, 0x1FADD...0x1FADE, 0x1FAEA...0x1FAEF, 0x1FAF9...0x1FAFF,
    ]

    static func drawable(_ emoji: String) -> Bool {
        !emoji.unicodeScalars.contains { scalar in newerThanFont.contains { $0.contains(scalar.value) } }
    }

    /// EmojiSearchCategories.Group.categoryIcon: the Mac's icon for a category, by its English title.
    static let categoryIcons: [String: String] = [
        "love": "msg_emoji_heart", "approval": "msg_emoji_like", "disapproval": "msg_emoji_dislike", "cheers": "msg_emoji_party",
        "laughter": "msg_emoji_haha", "astonishment": "msg_emoji_omg", "sadness": "msg_emoji_sad", "anger": "msg_emoji_angry",
        "neutral": "msg_emoji_neutral", "doubt": "msg_emoji_what", "silly": "msg_emoji_tongue", "hi": "msg_emoji_hi2",
        "dnd": "msg_emoji_busy", "work / on call": "msg_emoji_work", "eat": "msg_emoji_food", "away / bath": "msg_emoji_bath",
        "sleep": "msg_emoji_sleep", "travel & vacation": "msg_emoji_vacation", "activities": "msg_emoji_activities",
        "home": "msg_emoji_home", "premium": "msg_emoji_premium",
    ]

    func installEmoji(into libraries: LoomLibraries) {
        libraries.implementSource("emojies.state") { [weak self] _, _, emit in
            guard let self else { return {} }
            emit(self.emojiState())
            self.loadCategories()
            self.wanted { $0.sets.loadPacks() }
            return self.emojiEmitters.add(emit)
        }
        libraries.implementSource("emojies.visibleSection") { [weak self] args, _, emit in
            emit(self?.visibleSection(args.first?.asDouble ?? 0) ?? .record(["tabId": .string(""), "segmentId": .int(0)]))
            return {}
        }
        libraries.implement("emojies.duration") { args in .string(Self.duration(args.first?.asInt ?? 0)) }
        libraries.implement("emojies.skinVariants") { args in
            let emoji = args.first?.asString ?? ""
            guard Self.takesSkinTone(emoji) else { return .list([]) }
            return .list([.record(["emoji": .string(emoji), "modifier": .string("")])] + Self.skinModifiers.map {
                .record(["emoji": .string(Self.withSkinTone(emoji, $0)), "modifier": .string($0)])
            })
        }
        libraries.implement("emojies.isControlClick") { _ in .bool(false) }
        libraries.implement("emojies.mediaTime") { _ in .double(Date().timeIntervalSince1970) }
        libraries.implementAction("emojies.search") { [weak self] args, call in
            self?.searchEmoji(args.first?.asString ?? "", category: args.count > 1 ? args[1].asString ?? "" : "")
            call.reply()
        }
        libraries.implementAction("emojies.sendUnicode") { [weak self] args, call in
            if let self, let emoji = args.first?.asString, !emoji.isEmpty {
                self.onEmoji?(emoji)
                self.used(emoji)
            }
            call.reply()
        }
        libraries.implementAction("emojies.setSkinTone") { [weak self] args, call in
            guard let self, args.count >= 2, let emoji = args[0].asString else { call.reply(); return }
            let modifier = args[1].asString ?? ""
            self.skinTones[emoji] = modifier.isEmpty ? nil : modifier
            if args.count > 2, let source = args[2].asString, !source.isEmpty,
               let index = self.recent.firstIndex(where: { Self.stripped($0) == Self.stripped(source) }) {
                self.recent[index] = Self.withSkinTone(emoji, modifier)
            }
            self.saveRecents()
            self.publishEmoji()
            call.reply()
        }
        libraries.implementAction("emojies.removeRecentUnicode") { [weak self] args, call in
            if let self, let emoji = args.first?.asString {
                self.recent.removeAll { Self.stripped($0) == Self.stripped(emoji) }
                self.saveRecents()
                self.publishEmoji()
            }
            call.reply()
        }
        libraries.implementAction("emojies.scrollTo") { [weak self] args, call in
            if let self, let target = args.first?.asString {
                if target == "top" {
                    self.onScroll?("emoji", .string(self.emojiRows.first?.id ?? ""), 46)
                } else if let row = self.emojiRows.first(where: { $0.id == target }) {
                    self.onScroll?("emoji", .string(row.id), 0)
                }
            }
            call.reply()
        }
        func action(_ name: String, _ body: @escaping (Entertainment, String) -> Void) {
            libraries.implementAction(name) { [weak self] args, call in
                if let self, let argument = args.first?.asString ?? args.first?.asInt.map(String.init) { body(self, argument) }
                call.reply()
            }
        }
        libraries.implementAction("emojies.sendAnimated") { [weak self] args, call in
            if let self, let id = args.first.flatMap({ Int64($0.text) }) {
                let alt = self.alt(id), pack = args.count > 1 ? args[1].text : ""
                self.lastPack = pack.isEmpty ? nil : pack
                self.onCustomEmoji?(id, alt)
                self.used(custom: id, alt: alt)
            }
            call.reply()
        }
        action("emojies.removeRecentAnimated") { panel, key in
            panel.recentCustom.removeAll { String($0.id) == key }
            panel.saveRecents()
            panel.publishEmoji()
        }
        action("emojies.copy") { panel, key in panel.copy?(Int64(key).map(panel.alt) ?? key) }
        action("emojies.setStatus") { panel, key in
            panel.sets.change(TDObject("setEmojiStatus", ["emoji_status": ["@type": "emojiStatus", "expiration_date": 0,
                                                                           "type": ["@type": "emojiStatusTypeCustomEmoji", "custom_emoji_id": key]] as [String: Any]]))
        }
        action("emojies.viewSet") { panel, key in Int64(key).map { panel.onOpenSet?($0) } }
        // Added, it stands among the user's packs: the page goes there (scrollToOnNextTransaction).
        action("emojies.installPack") { panel, key in
            guard let id = Int64(key) else { return }
            panel.sets.install(id) { done in if done { panel.awaitedPack = id } }
        }
        // The Mac's menu item of a tab says Archive for an archivable pack and Delete here.
        action("emojies.removePack") { panel, key in Int64(key).map { panel.sets.remove($0) } }
        action("emojies.openPremium") { panel, _ in panel.onPremium?(); panel.onClose?() }
        action("emojies.revealSection") { panel, key in
            // The document unfolds the section itself; the rows below it move.
            panel.unfoldedPacks.insert(key)
            _ = panel.emojiState()
        }
        libraries.implementAction("emojies.reorderPack") { [weak self] args, call in
            if let from = args.first?.asInt, args.count > 1, let to = args[1].asInt { self?.sets.movePack(from: from, to: to) }
            call.reply()
        }
        libraries.implementAction("emojies.peek") { _, call in MediaPeek.shared.onPeek?(); call.reply() }
        libraries.implementAction("emojies.loadMoreSearch") { [weak self] _, call in
            if self?.customSearchMore == true { self?.moreCustom?() }
            call.reply()
        }
        for name in ["emojies.setSearchFocused", "emojies.visibility", "emojies.sendLarge", "emojies.dragItem",
                     "emojies.clearRecentReactions", "emojies.setQuickReaction", "emojies.applyFocusFilter", "emojies.devPackAction", "emojies.devItemAction"] {
            libraries.implementAction(name) { _, call in call.reply() }
        }
    }

    /// The emoji a custom one stands for.
    func alt(_ id: Int64) -> String {
        customEmoji.sticker(id)?.string("emoji") ?? recentCustom.first { $0.id == id }?.alt ?? customSearch.first { $0.id == id }?.alt ?? "⭐"
    }

    static func duration(_ seconds: Int) -> String {
        seconds >= 86400 ? "\(seconds / 86400)d" : seconds >= 3600 ? "\(seconds / 3600)h" : "\(max(1, seconds / 60))m"
    }

    func publishEmoji() {
        emojiEmitters.send(emojiState())
    }

    var emojiColumns: Int { max(1, Int(floor(max(300, 350 - 20) / 41))) }

    /// AnimatedSectionBlock's columns: 40-point cells.
    var customColumns: Int { max(1, Int(floor(max(300, 350 - 20) / 40))) }

    /// The record EmojiesLoomLibrary.buildValue makes for the emoji mode.
    func emojiState() -> Value {
        var rows: [Value] = []
        var offsets: [EmojiRow] = []
        // The search bar (46) scrolls with the list, above it.
        var y: CGFloat = 46
        let cols = emojiColumns
        func append(_ value: Value, _ id: String, tab: String, segment: Int, height: CGFloat) {
            rows.append(value)
            offsets.append(EmojiRow(id: id, tab: tab, segment: segment, minY: y, maxY: y + height))
            y += height
        }
        func header(_ id: String, segment: Int, tab: String) {
            append(.record(["id": .string(id), "kind": .string("stickyHeader"), "segmentId": .int(segment), "clearable": .bool(false)]),
                   id, tab: tab, segment: segment, height: 30)
        }
        func blocks(_ emojis: [String], prefix: String, segment: Int, tab: String, recent: Bool, idPrefix: String) {
            let items: [Value] = emojis.enumerated().map { index, emoji in
                let display = recent ? emoji : skinned(emoji)
                return .record([
                    "id": .string("\(idPrefix)\(index)_\(display)"), "emoji": .string(display),
                    "unmodified": .string(Self.stripped(display)), "source": .string(emoji), "order": .null,
                ])
            }
            for (index, start) in stride(from: 0, to: items.count, by: 64).enumerated() {
                let chunk = Array(items[start..<min(items.count, start + 64)])
                let id = "\(prefix)\(index)"
                append(.record(["id": .string(id), "kind": .string("unicodeBlock"), "isRecent": .bool(recent), "items": .list(chunk)]),
                       id, tab: tab, segment: segment, height: CGFloat((chunk.count + cols - 1) / cols) * 34)
            }
        }
        func custom(_ id: String, _ list: [(id: Int64, alt: String)], recent: Bool) {
            guard !list.isEmpty else { return }
            let (value, height) = StickerSets.block(id, list.map { StickerSets.item($0.id, alt: $0.alt, key: String($0.id)) },
                                                    columns: customColumns, recent: recent)
            append(value, id, tab: "recent", segment: 0, height: height)
        }
        if let results = emojiSearch {
            if !results.isEmpty {
                header("search_e_stick", segment: 0, tab: "recent")
                let items: [Value] = results.enumerated().map { index, emoji in
                    .record(["id": .string("search_\(index)_\(emoji)"), "emoji": .string(emoji), "unmodified": .string(Self.stripped(emoji)),
                             "source": .string(emoji), "order": .null])
                }
                let h = CGFloat((items.count + cols - 1) / cols) * 34
                append(.record(["id": .string("search_e"), "kind": .string("unicodeBlock"), "isRecent": .bool(false), "items": .list(items)]),
                       "search_e", tab: "recent", segment: 0, height: h)
            }
            if !customSearch.isEmpty {
                header("search_ae_stick", segment: 0, tab: "recent")
                for (index, start) in stride(from: 0, to: customSearch.count, by: 24).enumerated() {
                    custom("search_ae_\(index)", Array(customSearch[start..<min(customSearch.count, start + 24)]), recent: false)
                }
            }
            // One added from here shows so at once.
            let found = packSearch.map { pack in sets.installed.first { $0.int("id") == pack.int("id") } ?? pack }
            sets.sections(found, gapFirst: !results.isEmpty || !customSearch.isEmpty, premium: isPremium, columns: customColumns, unfolded: unfoldedPacks,
                          item: { StickerSets.item($0, alt: $1, key: String($0)) }) { value, id, tab, height in
                append(value, id, tab: tab, segment: 0, height: height)
            }
        } else {
            // The recent section has no header while there are no recent animated emoji (the Mac's `key != .Recent ||
            // !recentAnimated.isEmpty`).
            // Without Premium the custom ones are left out: they cannot be sent.
            let recentCustom = isPremium ? recentCustom : []
            custom("recent_animated", recentCustom, recent: true)
            if !recentCustom.isEmpty { header("seg_0", segment: 0, tab: "recent") }
            blocks(recent, prefix: "seg_block_0_", segment: 0, tab: "recent", recent: true, idPrefix: "s0_")
            for (index, list) in Self.sections.enumerated() {
                let segment = index + 1
                header("seg_\(segment)", segment: segment, tab: "segments")
                blocks(list, prefix: "seg_block_\(segment)_", segment: segment, tab: "segments", recent: false, idPrefix: "s\(segment)_")
            }
            if let group = groupEmoji {
                let id = "pack_" + String(group.int("id") ?? 0)
                let items = group.objects("stickers").compactMap { sticker in CustomEmoji.id(of: sticker).map { StickerSets.item($0, alt: sticker.string("emoji") ?? "", key: String($0), premium: false) } }
                let (value, height) = StickerSets.block(id, items, columns: customColumns, packId: String(group.int("id") ?? 0), title: group.string("title") ?? "", group: true)
                append(value, id, tab: id, segment: 0, height: height)
            }
            let own = groupEmoji?.int("id")
            sets.sections(sets.packs.filter { $0.int("id") != own }, gapFirst: own != nil, premium: isPremium, columns: customColumns, unfolded: unfoldedPacks,
                          item: { StickerSets.item($0, alt: $1, key: String($0)) }) { value, id, tab, height in
                append(value, id, tab: tab, segment: 0, height: height)
            }
        }
        emojiRows = offsets
        let segments: [Value] = Self.segmentIds.map { id in
            .record(["id": .int(id), "icon": .string("emojies:seg:\(id):normal:black"), "activeIcon": .string("emojies:seg:\(id):active:black")])
        }
        let categories: [Value] = emojiCategories.map {
            .record(["id": .string($0.id), "title": .string($0.title), "icon": .string($0.icon + ":black"), "media": .string("")])
        }
        return .record([
            "ready": .bool(true), "mode": .string("emoji"), "isPremium": .bool(isPremium), "userIsPremium": .bool(isPremium),
            "isSelfChat": .bool(chatId != nil && chatId == account.store.myId), "ignorePremium": .bool(false),
            "isTransparent": .bool(false), "isGlass": .bool(true), "showsGlassSurface": .bool(place == .emojiAlone), "blackChrome": .bool(true),
            "isFocusSearch": .bool(false), "canDrag": .bool(false), "canSendLarge": .bool(false), "debugFocusFilter": .bool(false),
            "bottomInset": .double(place == .emojiAlone ? 0 : 56), "searchActive": .bool(emojiSearch != nil), "searchLoading": .bool(emojiSearchLoading),
            "hasMoreSearch": .bool(emojiSearch != nil && customSearchMore), "categories": .list(categories), "hasRecentTab": .bool(true), "hasSegmentsTab": .bool(true),
            "recentTabIcon": .string("emojies:tab:recent:normal:black"), "recentTabActiveIcon": .string("emojies:tab:recent:active:black"),
            "segments": .list(segments), "installedTabs": .list((groupEmoji.flatMap { sets.tab($0, premium: isPremium, group: true) }.map { [$0] } ?? [])
                + sets.installed.filter { $0.int("id") != groupEmoji?.int("id") }.compactMap { sets.tab($0, premium: isPremium) }),
            "featuredTabs": .list(sets.trending.filter { $0.int("id") != groupEmoji?.int("id") }.compactMap { sets.tab($0, premium: isPremium) }), "sections": .list(rows),
        ])
    }

    func skinned(_ emoji: String) -> String {
        guard let modifier = skinTones[Self.stripped(emoji)], Self.takesSkinTone(emoji) else { return emoji }
        return Self.withSkinTone(emoji, modifier)
    }

    func visibleSection(_ offset: Double) -> Value {
        let y = CGFloat(offset) + 46 + 1
        let hit = topEmojiRow?().flatMap { row in emojiRows.first { $0.id == row } } ?? emojiRows.first { $0.minY <= y && y < $0.maxY } ?? emojiRows.last
        guard let hit else { return .record(["tabId": .string(""), "segmentId": .int(0)]) }
        return .record(["tabId": .string(hit.tab), "segmentId": .int(hit.segment)])
    }

    // MARK: - Search and categories

    public func searchEmoji(_ text: String, category: String) {
        emojiQueryGeneration += 1
        customSearchMore = false
        packSearch = []
        let generation = emojiQueryGeneration
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !category.isEmpty, let group = emojiCategories.first(where: { $0.id == category }) {
            emojiSearch = group.emojis
            emojiSearchLoading = false
            findCustom("", emojis: group.emojis, generation: generation)
            publishEmoji()
            return
        }
        guard !query.isEmpty else {
            emojiSearch = nil
            customSearch = []
            emojiSearchLoading = false
            publishEmoji()
            return
        }
        // A pasted emoji finds itself.
        if query.unicodeScalars.first?.properties.isEmojiPresentation == true {
            emojiSearch = [query]
            findCustom(query, emojis: [query], generation: generation)
            publishEmoji()
            return
        }
        emojiSearch = emojiSearch ?? []
        emojiSearchLoading = true
        publishEmoji()
        guard loadsFromServer else {
            emojiSearchLoading = false
            publishEmoji()
            return
        }
        let languages = Array(Set([strings.language, "en"]))
        account.client.send(TDObject("searchEmojis", ["text": query, "input_language_codes": languages])) { [weak self] result in
            guard let self, generation == self.emojiQueryGeneration else { return }
            var seen = Set<String>()
            let found = result.objects("emoji_keywords").compactMap { $0.string("emoji") }.filter { seen.insert($0).inserted }
            self.emojiSearch = found
            self.findCustom(query, emojis: found, generation: generation)
            self.emojiSearchLoading = false
            self.publishEmoji()
        }
    }

    /// The search's custom emoji: the packs' at once, then those Telegram finds in all public packs.
    private func findCustom(_ query: String, emojis: [String], generation: Int) {
        customSearch = sets.matches(Set(emojis))
        var offset = 0
        moreCustom = { [weak self] in
            guard let self else { return }
            self.customSearchMore = false
            self.sets.search(query, emojis: query.isEmpty ? emojis : Array(emojis.prefix(20)), languages: Array(Set([self.strings.language, "en"])), offset: offset) { [weak self] list in
                guard let self, generation == self.emojiQueryGeneration, self.emojiSearch != nil else { return }
                let have = Set(self.customSearch.map(\.id))
                self.customSearch += list.filter { !have.contains($0.id) }
                offset += StickerSets.searchPage
                self.customSearchMore = list.count >= StickerSets.searchPage
                self.publishEmoji()
            }
        }
        moreCustom?()
        guard !query.isEmpty else { return }
        sets.searchPacks(query) { [weak self] packs in
            guard let self, generation == self.emojiQueryGeneration, self.emojiSearch != nil else { return }
            self.packSearch = packs
            self.publishEmoji()
        }
    }

    /// The search field's categories (emojiSearchCategories(kind: .emoji) on the Mac): TDLib's default emoji
    /// categories, with the Mac's icon for each it knows; their emoji come from the category's search source.
    func loadCategories() {
        guard loadsFromServer, !categoriesRequested else { return }
        guard sets.isReady() else { return afterSignIn { $0.loadCategories() } }
        categoriesRequested = true
        account.client.send(TDObject("getEmojiCategories", ["type": ["@type": "emojiCategoryTypeDefault"]])) { [weak self] result in
            guard let self else { return }
            self.emojiCategories = result.objects("categories").enumerated().compactMap { index, category in
                let name = category.string("name") ?? ""
                guard let icon = Self.categoryIcons[name.lowercased()] else { return nil }
                let emojis = category.object("source")?.fields["emojis"] as? [String] ?? []
                guard !emojis.isEmpty else { return nil }
                return EmojiCategory(id: String(index), title: name, icon: "emojies:cat:" + icon, emojis: emojis)
            }
            self.publishEmoji()
        }
    }

    // MARK: - Images

    /// `emojies:…` images: the section tabs, the recent tab, the categories and the clear cross.
    public static func iconName(_ name: String) -> String? {
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count >= 2 else { return nil }
        switch parts[1] {
        case "seg" where parts.count >= 4: return "icon.emojiSeg\(parts[2])" + (parts[3] == "active" ? "Active" : "")
        case "tab" where parts.count >= 4: return parts[3] == "active" ? "icon.emojiRecentTabActive" : "icon.emojiRecentTab"
        case "cat" where parts.count >= 3: return "icon.emojiCat." + parts[2]
        case "badge" where parts.count >= 3: return ["lock": "icon.emojiBadgeLock", "plus": "icon.emojiBadgePlus", "headerLock": "icon.emojiBadgeHeaderLock"][parts[2]]
        case "clear": return "icon.stickerPanelClear"
        default: return nil
        }
    }
}
