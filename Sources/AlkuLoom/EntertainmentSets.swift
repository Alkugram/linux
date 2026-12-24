import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The sticker and GIF pages' search and changes: sets, favourites, recents, saved GIFs (StickersPanelLoomLibrary and
/// GifPanelLoomLibrary on the Mac). The changes go through `StickerSets`; the pages follow TDLib's updates.
extension Entertainment {
    /// How a sticker or GIF of the panel is sent (its menu's Send Without Sound and Schedule Message).
    public struct SendWay {
        public var silent = false
        public var scheduled = false
        public init(silent: Bool = false, scheduled: Bool = false) { self.silent = silent; self.scheduled = scheduled }
    }

    var languages: [String] { Array(Set([strings.language, "en"])) }

    /// TDLib's update types: what changed is read again.
    public func accountChanged(_ type: String) {
        sets.update(type)
        switch type {
        case "updateFavoriteStickers", "updateRecentStickers", "updateInstalledStickerSets":
            guard stickersRequested else { return }
            stickersRequested = false
            loadStickers()
        case "updateSavedAnimations":
            guard gifsRequested else { return }
            gifsRequested = false
            loadGifs()
        default: break
        }
    }

    // MARK: - Stickers

    func installStickerActions(into libraries: LoomLibraries) {
        func action(_ name: String, _ body: @escaping (Entertainment, [Value], LoomCall) -> Void) {
            libraries.implementAction("stickerPanel." + name) { [weak self] args, call in
                if let self { body(self, args, call) }
                call.reply()
            }
        }
        func setId(_ value: Value?) -> Int64 { Int64(value?.text ?? "") ?? 0 }
        action("search") { panel, args, call in
            guard args.count >= 4 else { return }
            panel.searchStickers(args[2].text, category: args[3].text) { call.send(args[0].text, [args[1], $0]) }
        }
        action("cancelSearch") { panel, _, _ in panel.stickerSearch += 1 }
        action("send") { panel, args, _ in
            guard let sticker = args.first.flatMap({ panel.media[$0.text] }) else { return }
            panel.onSendSticker?(sticker, SendWay(silent: args.count > 1 && args[1].isTruthy, scheduled: args.count > 2 && args[2].isTruthy))
        }
        action("premiumPreview") { panel, _, _ in panel.onPremium?() }
        action("showPack") { panel, args, _ in panel.onOpenSet?(setId(args.first)) }
        action("showFileSet") { panel, args, _ in
            if let id = args.first.flatMap({ panel.media[$0.text] })?.int("set_id"), id != 0 { panel.onOpenSet?(id) }
        }
        action("addPack") { panel, args, call in
            guard args.count >= 2 else { return }
            let id = setId(args[1])
            panel.sets.install(id) { done in
                guard done else { return }
                panel.stickerSearch += 1
                // The set's section must be there before the page scrolls to it.
                panel.afterReload = { call.send(args[0].text, [.string(String(id))]) }
            }
        }
        // The found set's "Added" button takes it back for good; a tab's menu only archives it.
        action("removePack") { panel, args, _ in panel.sets.remove(setId(args.first)) }
        action("archivePack") { panel, args, _ in panel.sets.archive(setId(args.first)) }
        action("movePack") { panel, args, _ in
            guard args.count >= 3 else { return }
            let before = panel.stickerSets
            guard let moved = StickerSets.moved(before, id: setId(args[0]), beside: setId(args[1]), after: args[2].isTruthy) else { return }
            panel.stickerSets = moved
            panel.publishPacks()
            panel.sets.reorder(.regular, moved.compactMap { $0.int("id") }) { done in if !done { panel.stickerSets = before; panel.publishPacks() } }
        }
        action("clearRecent") { panel, _, _ in panel.sets.clearRecent() }
        action("removeRecent") { panel, args, _ in if let sticker = args.first.flatMap({ panel.media[$0.text] }) { panel.sets.removeRecent(sticker) } }
        action("removeFavorite") { panel, args, _ in if let sticker = args.first.flatMap({ panel.media[$0.text] }) { panel.sets.removeFavorite(sticker) } }
        action("addFavorite") { panel, args, call in
            guard args.count >= 2, let sticker = panel.media[args[1].text] else { return }
            panel.sets.addFavorite(sticker) { call.send(args[0].text, [.bool($0)]) }
        }
        action("favoriteLimitNotice") { panel, _, _ in
            panel.onNotice?(panel.strings("Chat.Context.FavoriteStickers.Limit.Title"), Self.plain(panel.strings("Chat.Context.FavoriteStickers.Limit.Info"), "10"))
        }
        action("createSticker") { panel, _, _ in panel.onCreateSticker?() }
        for name in ["visibility", "pinMenu", "drag"] { action(name) { _, _, _ in } }
        action("peek") { _, _, _ in MediaPeek.shared.onPeek?() }
    }

    /// A string with its number put in and "[text](link)" left as its text.
    static func plain(_ text: String, _ number: String) -> String {
        text.replacingOccurrences(of: "%@", with: number).replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
    }

    /// The categories of the sticker search field (EmojiSearchCategories, kind .combinedChatStickers).
    func loadStickerCategories(_ emit: @escaping (Value) -> Void) {
        guard loadsFromServer else { return emit(.list([])) }
        guard sets.isReady() else { return afterSignIn { $0.loadStickerCategories(emit) } }
        account.client.send(TDObject("getEmojiCategories", ["type": ["@type": "emojiCategoryTypeRegularStickers"]])) { [weak self] result in
            guard let self else { return }
            self.stickerCategories = result.objects("categories").enumerated().compactMap { index, category in
                let name = category.string("name") ?? "", source = category.object("source")
                let premium = source?.type == "emojiCategorySourcePremium"
                guard let icon = premium ? "msg_emoji_premium" : Self.categoryIcons[name.lowercased()] else { return nil }
                let emojis = source?.fields["emojis"] as? [String] ?? []
                return premium || !emojis.isEmpty ? EmojiCategory(id: String(index), title: name, icon: "icon.emojiCat." + icon, emojis: emojis) : nil
            }
            emit(.list(self.stickerCategories.map {
                .record(["id": .string($0.id), "title": .string($0.title), "greeting": .bool(false), "premium": .bool($0.icon.hasSuffix("msg_emoji_premium")),
                         "identifiers": .list($0.emojis.map(Value.string))])
            }))
        }
    }

    /// The count of Telegram's trending sets, for the tab that leads to them.
    func loadFeatured(_ emit: @escaping (Value) -> Void) {
        guard loadsFromServer else { return }
        guard sets.isReady() else { return afterSignIn { $0.loadFeatured(emit) } }
        account.client.send(TDObject("getTrendingStickerSets", ["sticker_type": StickerSets.Kind.regular.td, "offset": 0, "limit": 1])) { result in
            emit(.record(["count": .int(Int(result.int("total_count") ?? 0)), "loaded": .bool(true), "unread": .bool(false)]))
        }
    }

    /// The search over the user's stickers at once, then Telegram's: stickers for the text or a category's emoji, sets by
    /// name. `reply` is called as the parts come in, for the newest search only.
    func searchStickers(_ query: String, category: String, reply: @escaping (Value) -> Void) {
        stickerSearch += 1
        let generation = stickerSearch
        let text = query.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        let group = stickerCategories.first { $0.id == category }
        var related: [TDObject] = []
        var seen = Set<Int64>()
        func add(_ list: [TDObject]) {
            for sticker in list { if let id = sticker.object("sticker")?.int("id"), seen.insert(id).inserted { related.append(sticker) } }
        }
        var found: [TDObject] = [], final = !loadsFromServer, remote = !loadsFromServer
        func publish() {
            guard generation == self.stickerSearch else { return }
            // What this search shows is in `media` under its own section names.
            let empty: Value = .list([])
            let items: [Value] = related.map { stickerItem($0, section: "related") }
            let have = Set(stickerSets.compactMap { $0.int("id") })
            let list: [Value] = found.map { set in
                let key = String(set.int("id") ?? 0), all = set.objects("stickers"), covers = all.isEmpty ? set.objects("covers") : all
                return .record(["packId": .string(key), "title": .string(set.string("title") ?? ""), "shortName": .string(set.string("name") ?? ""),
                                "installed": .bool(have.contains(set.int("id") ?? 0)), "count": .int(Int(set.int("size") ?? Int64(all.count))),
                                "items": .record(["regular": .list(covers.prefix(5).map { stickerItem($0, section: "found." + key) }), "premium": empty])])
            }
            reply(.record([
                "related": items.isEmpty ? .null : .record(["regular": .record(["animated": .list(items), "other": empty]),
                                                            "premium": .record(["animated": empty, "other": empty])]),
                "found": .list(list), "premium": .null, "relatedFinal": .bool(final), "categorySearch": .bool(group != nil),
                "remoteReady": .bool(remote), "loading": .bool(false), "entryCount": .int(list.count),
                "relatedCount": .int(items.count), "premiumCount": .int(0),
            ]))
        }
        func stickers(_ request: TDObject) {
            account.client.send(request) { result in
                add(result.objects("stickers").map { TDObject(StickerSets.light(sticker: $0.fields)) })
                final = true
                publish()
            }
        }
        func search(_ query: String, _ emojis: [String]) {
            stickers(TDObject("searchStickers", ["sticker_type": StickerSets.Kind.regular.td, "emojis": emojis.joined(separator: " "), "query": query,
                                                 "input_language_codes": languages, "offset": 0, "limit": 100]))
        }
        let own = stickerSets.flatMap { $0.objects("stickers") }
        func ofEmoji(_ emojis: [String]) {
            let wanted = Set(emojis.map(Self.stripped))
            add(own.filter { wanted.contains(Self.stripped($0.string("emoji") ?? "")) })
        }
        if let group {
            remote = true
            ofEmoji(group.emojis)
            publish()
            guard loadsFromServer else { return }
            if group.emojis.isEmpty { stickers(TDObject("getPremiumStickers", ["limit": 100])) } else { search("", group.emojis) }
            return
        }
        found = stickerSets.filter { ($0.string("title") ?? "").lowercased().contains(text) }
        let isEmoji = text.count == 1 && text.unicodeScalars.first?.properties.isEmoji == true && !text.allSatisfy(\.isASCII)
        if isEmoji { ofEmoji([text]) }
        publish()
        guard loadsFromServer else { return }
        // After a pause in the typing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, generation == self.stickerSearch else { return }
            if isEmoji { search("", [text]) } else {
                self.account.client.send(TDObject("searchEmojis", ["text": text, "input_language_codes": self.languages])) { result in
                    guard generation == self.stickerSearch else { return }
                    var once = Set<String>()
                    let emojis = result.objects("emoji_keywords").compactMap { $0.string("emoji") }.filter { once.insert($0).inserted }
                    ofEmoji(emojis)
                    search(text, Array(emojis.prefix(20)))
                }
            }
            self.account.client.send(TDObject("searchStickerSets", ["sticker_type": StickerSets.Kind.regular.td, "query": text])) { result in
                let have = Set(found.compactMap { $0.int("id") })
                found += result.objects("sets").filter { !have.contains($0.int("id") ?? 0) }
                remote = true
                publish()
            }
        }
    }

    /// The n-th cell of a section ("saved", "recent", "pack.<id>") or saved GIF ("gif"), for checks.
    public func demoCell(_ section: String, _ index: Int) -> Value? {
        if section == "gif" { return savedGifs.indices.contains(index) ? .string(gifId(savedGifs[index])) : nil }
        let list = section == "saved" ? favoriteStickers : section == "recent" ? recentStickers
            : stickerSets.first { "pack.\($0.int("id") ?? 0)" == section }?.objects("stickers") ?? []
        return list.indices.contains(index) ? stickerItem(list[index], section: section) : nil
    }

    // MARK: - GIFs

    func installGifActions(into libraries: LoomLibraries) {
        func action(_ name: String, _ body: @escaping (Entertainment, [Value], LoomCall) -> Void) {
            libraries.implementAction("gifPanel." + name) { [weak self] args, call in
                if let self { body(self, args, call) }
                call.reply()
            }
        }
        action("search") { panel, args, call in
            guard args.count >= 5 else { return }
            panel.searchGifs(key: args[1].text, args[2].text, offset: args[3].text) { ids, next in
                call.send(args[0].text, [args[1], args[2], args[3], args[4], .list(ids), .string(next)])
            }
        }
        action("cancel") { panel, _, _ in panel.gifSearch += 1 }
        action("send") { panel, args, call in
            guard args.count >= 2 else { return }
            let gif = panel.gifs[args[1].text]
            if let gif { panel.onSendGif?(gif, SendWay(silent: args.count > 2 && args[2].isTruthy, scheduled: args.count > 3 && args[3].isTruthy)) }
            call.send(args[0].text, [.bool(gif != nil)])
        }
        action("save") { panel, args, _ in if let gif = args.first.flatMap({ panel.gifs[$0.text] }) { panel.sets.saveGif(gif) } }
        action("remove") { panel, args, _ in if let gif = args.first.flatMap({ panel.gifs[$0.text] }) { panel.sets.removeGif(gif) } }
        action("caption") { panel, args, call in
            guard args.count >= 2, let gif = panel.gifs[args[1].text] else { return }
            panel.onCaptionGif?(gif) { call.send(args[0].text, []) }
        }
        action("saveAs") { panel, args, _ in if let gif = args.first.flatMap({ panel.gifs[$0.text] }) { panel.onSaveGif?(gif) } }
        action("limitNotice") { panel, _, _ in
            panel.onNotice?(panel.strings("Chat.Context.FavoriteGifs.Limit.Title"), Self.plain(panel.strings("Chat.Context.FavoriteGifs.Limit.Info"), "400"))
        }
        for name in ["visibility", "keepTab", "pinMenu", "close", "drag"] { action(name) { _, _, _ in } }
        action("peek") { _, _, _ in MediaPeek.shared.onPeek?() }
    }

    /// GIFs come from the inline bot @gif, which sees what is asked of it. So it is asked only for what the user types
    /// into the search field: the trending tab, which the Mac fills from the same bot when the page opens, stays empty.
    func searchGifs(key: String, _ query: String, offset: String, done: @escaping (_ ids: [Value], _ next: String) -> Void) {
        guard key == "search", !query.isEmpty, loadsFromServer, sets.isReady() else { return done([], "") }
        gifSearch += 1
        let generation = gifSearch
        DispatchQueue.main.asyncAfter(deadline: .now() + (offset.isEmpty ? 0.4 : 0)) { [weak self] in
            guard let self, generation == self.gifSearch else { return }
            func ask(_ bot: Int64) {
                self.account.client.send(TDObject("getInlineQueryResults", ["bot_user_id": bot, "chat_id": self.chatId ?? 0, "query": query, "offset": offset])) { result in
                    guard generation == self.gifSearch else { return }
                    let ids = result.objects("results").compactMap { $0.object("animation") }.map { Value.record(["id": .string(self.gifId($0)), "file": .bool(true)]) }
                    done(ids, result.string("next_offset") ?? "")
                }
            }
            if let bot = self.gifBot { return ask(bot) }
            self.account.client.send(TDObject("searchPublicChat", ["username": "gif"])) { result in
                guard let bot = result.object("type")?.int("user_id") else { return done([], "") }
                self.gifBot = bot
                ask(bot)
            }
        }
    }
}
