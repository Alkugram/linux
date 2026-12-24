import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The message menu's items beside the usual ones (ChatMessageMenuItems.swift): who read it or reacted
/// (MessageReadMenuItem), Copy Media, Save All Photos, saved GIFs, favourite stickers, notification sounds, emoji packs,
/// Translate, and Forward's submenu of chats. Everything asked of TDLib while the menu opens only reads.
public final class MessageMenuExtras {
    let account: Account
    let history: ChatHistoryLibrary
    let avatars: Avatars
    let strings: Strings

    /// Puts a picture file on the clipboard; false when it could not be read.
    public var onCopyImage: ((String) -> Bool)?
    public var onToast: ((String) -> Void)?
    public var onOpenPeer: ((Int64) -> Void)?
    /// Opens the windows of sticker sets or emoji packs.
    public var onOpenSets: (([Int64]) -> Void)?
    /// Asks for a folder for the album's photos.
    public var onPickFolder: ((@escaping (String?) -> Void) -> Void)?
    /// Whether Translate is offered, and what it does (Translation.swift).
    public var translates: ((HistoryMessage) -> Bool)?
    public var onTranslate: ((HistoryMessage) -> Void)?
    /// Asks whether to take someone's reactions off a message.
    public var onDeleteReactions: ((HistoryMessage, _ peer: Int64) -> Void)?
    /// A post's statistics, or a poll's.
    public var onStatistics: ((HistoryMessage, _ poll: Bool) -> Void)?
    /// The same for Summarize (MessageSummaries.swift).
    public var summarizes: ((HistoryMessage) -> Bool)?
    public var onSummarize: ((HistoryMessage) -> Void)?
    /// The readers came after the menu had opened: the row's new title.
    public var onReaders: ((String) -> Void)?
    /// How long the menu waits for the readers before it opens without their list.
    public var patience = 0.4

    /// The menu's message and what was found for it.
    private(set) var extras = MessageExtras()
    private var messageId: Int64 = 0
    /// Forward's chats: the ones forwarded to lately, then the ones written to most.
    private var recent: [Int64] = [], favorite: [Int64] = []
    private var topChatsAt = Date.distantPast

    public init(account: Account, history: ChatHistoryLibrary, avatars: Avatars, strings: Strings) {
        self.account = account
        self.history = history
        self.avatars = avatars
        self.strings = strings
    }

    private func ask(_ type: String, _ fields: [String: Any] = [:]) async -> TDObject? {
        try? await account.client.request(TDObject(type, fields))
    }

    // MARK: - Loading

    /// `properties` and `full` are getMessageProperties' and getMessage's answers; nil in demo mode, where the chat decides.
    @MainActor
    func load(_ message: HistoryMessage, properties: TDObject?, full: TDObject?, protected: Bool) async -> MessageExtras {
        var found = MessageExtras()
        messageId = message.id
        menuMessage = message
        extras = found
        guard !message.isService, message.deletedAt == nil else { return found }
        if let properties {
            found.statistics = properties.bool("need_show_statistics")
            found.pollStatistics = properties.bool("can_get_poll_vote_statistics")
            found.deletesReactions = properties.bool("can_delete_reactions")
        } else if let rights = account.chatRights(message.chatId), rights.isAdmin {
            // Without a server the chat decides.
            found.statistics = rights.isChannel && message.poll == nil
            found.pollStatistics = message.poll != nil
            found.deletesReactions = !rights.isChannel && rights.has("deleteMessages")
        }
        found.canTranslate = translates?(message) ?? false
        found.canSummarize = summarizes?(message) ?? false
        let content = message.content
        if !protected {
            if message.contentType == "messagePhoto", message.selfDestruct == nil, let file = message.file { found.canCopyMedia = account.files.state(file).path != nil }
            found.albumPhotos = (history.albums[message.id] ?? []).filter { id in account.history.messages(message.chatId).first { $0.id == id }?.contentType == "messagePhoto" }
            if message.contentType == "messageAnimation", let id = file(content?.object("animation"), "animation") {
                let saved = await ask("getSavedAnimations")
                found.gifSaved = saved?.objects("animations").contains { file($0, "animation") == id } ?? false
            }
            if message.contentType == "messageSticker", let sticker = content?.object("sticker"), let id = file(sticker, "sticker") {
                found.stickerSet = sticker.int("set_id").flatMap { $0 == 0 ? nil : $0 }
                let list = await ask("getFavoriteStickers")
                found.stickerFavorite = list?.objects("stickers").contains { file($0, "sticker") == id } ?? false
            }
            found.sound = await sound(message)
        }
        found.emojiSets = await emojiSets(properties?.ints("custom_emoji_ids") ?? Self.customEmoji(content))
        loadTopChats()
        if var readers = readers(message, properties: properties, full: full) {
            let task = Task { @MainActor () -> MessageReaders? in await self.fetch(&readers, message) ? readers : nil }
            switch await Self.first(task, within: patience) {
            case .some(let done): found.readers = done
            case .none:
                found.readers = readers
                Task { @MainActor [weak self] in
                    let late = await task.value
                    guard let self, self.messageId == message.id else { return }
                    self.extras.readers = late
                    self.onReaders?(self.readersTitle(late ?? readers))
                }
            }
        }
        if messageId == message.id { extras = found }
        return found
    }

    /// A task's value, or nil when it takes longer.
    @MainActor
    private static func first<T>(_ task: Task<T, Never>, within seconds: Double) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            var waiting = true
            func finish(_ value: T?) { if waiting { waiting = false; continuation.resume(returning: value) } }
            Task { @MainActor in finish(await task.value) }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { finish(nil) }
        }
    }

    private func file(_ object: TDObject?, _ key: String) -> String? {
        let file = object?.object(key)
        if let unique = file?.object("remote")?.string("unique_id"), !unique.isEmpty { return unique }
        return file?.int("id").map { "\($0)" }
    }

    static func customEmoji(_ content: TDObject?) -> [Int64] {
        let text = content?.object("text") ?? content?.object("caption")
        return (text?.objects("entities") ?? []).compactMap { $0.object("type")?.int("custom_emoji_id") }
    }

    private func emojiSets(_ ids: [Int64]) async -> [Int64] {
        guard !ids.isEmpty else { return [] }
        var unique: [Int64] = []
        for id in ids where !unique.contains(id) { unique.append(id) }
        let answer = await ask("getCustomEmojiStickers", ["custom_emoji_ids": unique.prefix(200).map(String.init)])
        var sets: [Int64] = []
        for sticker in answer?.objects("stickers") ?? [] { if let set = sticker.int("set_id"), set != 0, !sets.contains(set) { sets.append(set) } }
        return sets
    }

    /// Music and voice messages short and small enough for a notification sound (NotificationSoundSettings).
    private func sound(_ message: HistoryMessage) async -> MessageExtras.Sound? {
        guard ["messageAudio", "messageVoiceNote"].contains(message.contentType), let file = message.file, account.files.state(file).isLocal else { return nil }
        guard let saved = await ask("getSavedNotificationSounds")?.objects("notification_sounds") else { return nil }
        let id = file.object("remote")?.string("unique_id") ?? ""
        if !id.isEmpty, let own = saved.first(where: { $0.object("sound")?.object("remote")?.string("unique_id") == id }) { return .remove(own.int("id") ?? 0) }
        func limit(_ name: String, _ otherwise: Int64) -> Int64 { TDObject(["v": account.store.options[name] ?? 0]).int("v").flatMap { $0 == 0 ? nil : $0 } ?? otherwise }
        let duration = message.content?.object("audio")?.int("duration") ?? message.content?.object("voice_note")?.int("duration") ?? 0
        guard account.files.state(file).size < limit("notification_sound_size_max", 307_200), duration < limit("notification_sound_duration_max", 5),
              saved.count < limit("notification_sound_count_max", 100) else { return nil }
        return .add
    }

    // MARK: - Readers

    /// What is to be asked about the message's readers; nil when the Mac shows no row.
    private func readers(_ message: HistoryMessage, properties: TDObject?, full: TDObject?) -> MessageReaders? {
        let chat = account.store.chats[message.chatId], isPrivate = chat?.userId != nil
        var readers = MessageReaders()
        readers.isPrivate = isPrivate
        readers.kind = message.contentType == "messageVoiceNote" ? .listened : message.contentType == "messageVideoNote" ? .watched : .seen
        let listed = full?.object("interaction_info")?.object("reactions")?.bool("can_get_added_reactions") ?? (properties == nil && ChatHistoryLibrary.isGroup(chat))
        if listed, !isPrivate { readers.reactionCount = message.reactions.reduce(0) { $0 + $1.count } }
        let read = message.isOutgoing && message.delivery == .sent && message.id <= (chat?.lastReadOutboxId ?? 0)
        if isPrivate {
            let bot = chat?.userId.flatMap { account.store.users[$0]?.type == "userTypeBot" } ?? false
            asksDate = properties?.bool("can_get_read_date") ?? (read && !bot && chat?.id != account.store.myId)
            asksViewers = false
            return asksDate ? readers : nil
        }
        asksDate = false
        asksViewers = properties?.bool("can_get_viewers") ?? (read && ChatHistoryLibrary.isGroup(chat))
        return asksViewers || readers.reactionCount > 0 ? readers : nil
    }
    /// The message whose menu is open.
    private var menuMessage: HistoryMessage?
    private var asksDate = false, asksViewers = false

    /// Fills the row; false: there is nothing to show after all.
    @MainActor
    private func fetch(_ readers: inout MessageReaders, _ message: HistoryMessage) async -> Bool {
        let ids: [String: Any] = ["chat_id": message.chatId, "message_id": message.id]
        if asksDate { return readers.take(readDate: await ask("getMessageReadDate", ids)) }
        let hasReactions = readers.reactionCount > 0
        async let viewers = asksViewers ? ask("getMessageViewers", ids) : nil
        async let reactions = hasReactions ? ask("getMessageAddedReactions", ids.merging(["offset": "", "limit": 100]) { $1 }) : nil
        let (seen, reacted) = await (viewers, reactions)
        guard seen != nil || reacted != nil else { return false }
        readers.take(viewers: seen, reactions: reacted)
        return true
    }

    /// The row's text (MessageReadMenuState.text).
    func readersTitle(_ readers: MessageReaders) -> String {
        if readers.isPrivate {
            guard readers.isLoaded else { return "…" }
            guard let date = readers.readDate else { return strings("Chat.Message.ReadStats.ShowDate", fallback: "Show Date") }
            return MediaViewer.dateText(date, language: strings.language)
        }
        if readers.reactionCount > 0 {
            if readers.isLoaded, readers.viewers.count > readers.reactionCount {
                return strings("Chat.Context.Reacted", fallback: "%1$@/%2$@ Reacted").replacingOccurrences(of: "%1$@", with: "\(readers.reactionCount)")
                    .replacingOccurrences(of: "%2$@", with: "\(readers.viewers.count)")
            }
            return strings.plural("Chat.Context.ReactedFast", readers.reactionCount)
        }
        guard readers.isLoaded else { return "…" }
        switch readers.viewers.count {
        case 0: return strings("Chat.Message.ReadStats.EmptyViews", fallback: "No Views")
        case 1: return Self.dotted(name(readers.viewers[0].id))
        case let count:
            switch readers.kind {
            case .seen: return strings.plural("Chat.Message.ReadStats.Seen", count)
            case .listened: return strings.plural("Chat.Message.ReadStats.Listened", count)
            case .watched: return strings.plural("Chat.Message.ReadStats.Watched", count)
            }
        }
    }

    func name(_ id: Int64) -> String {
        if let user = account.store.users[id] { return [user.firstName, user.lastName].filter { !$0.isEmpty }.joined(separator: " ") }
        return account.store.chats[id]?.title ?? ""
    }

    /// The Mac's prefixWithDots(20).
    static func dotted(_ text: String) -> String { text.count > 20 ? String(text.prefix(20)) + "…" : text }

    private func avatar(_ id: Int64) -> String {
        if let chat = account.store.chats[id] { return avatars.name(for: chat, size: 18) }
        return avatars.name(forUser: account.store.users[id], id: id, size: 18)
    }

    func readersMenu() -> MenuSubmenu? {
        guard let readers = extras.readers, readers.isLoaded, !readers.isPrivate, !readers.people.isEmpty else { return nil }
        let items = readers.people.enumerated().map { index, person -> MenuItem in
            var item = MenuItem("peer:\(person.id):\(index)", "", Self.dotted(name(person.id)), icon: avatar(person.id))
            if let reaction = person.reaction, MessageReactions.customId(reaction) == nil { item.detail = MessageReactions.display(reaction) }
            item.submenu = extras.deletesReactions && person.reaction != nil && person.id != account.store.myId
            return item
        }
        func peer(_ id: String) -> Int64? { id.split(separator: ":").dropFirst().first.flatMap { Int64($0) } }
        let title: (MenuItem) -> String = { [strings] in $0.key.isEmpty ? $0.fallback : strings($0.key, fallback: $0.fallback) }
        return MenuSubmenu(items: items, title: title, submenu: { [weak self] item in
            guard item.submenu, let id = peer(item.id) else { return nil }
            return MenuSubmenu(items: [MenuItem("open", "Chat.Context.Peer.OpenInfo", "Open Profile", icon: "menu_open_profile"),
                                       MenuItem("unreact", "DeleteGroupMessages.DeleteAllReactions", "Delete All Reactions", destructive: true, icon: "menu_delete")], title: title) { picked in
                if picked == "open" { self?.onOpenPeer?(id) } else if let self, let message = self.menuMessage, message.id == self.messageId { self.onDeleteReactions?(message, id) }
            }
        }) { [weak self] picked in
            if let id = peer(picked) { self?.onOpenPeer?(id) }
        }
    }

    // MARK: - Forward

    private func loadTopChats() {
        guard Date().timeIntervalSince(topChatsAt) > 600 else { return }
        topChatsAt = Date()
        Task { @MainActor [weak self] in
            let recent = await self?.ask("getTopChats", ["category": ["@type": "topChatCategoryForwardChats"], "limit": 10])
            let people = await self?.ask("getTopChats", ["category": ["@type": "topChatCategoryUsers"], "limit": 10])
            self?.recent = recent?.ints("chat_ids") ?? []
            self?.favorite = people?.ints("chat_ids") ?? []
        }
    }

    /// Forward's submenu: Saved Messages, five recent chats, five frequent ones, five of the list, the folders, More….
    func forwardMenu(_ send: @escaping (Int64) -> Void, more: @escaping () -> Void) -> MenuSubmenu? {
        let peers = PeerList(store: account.store, strings: strings), store = account.store
        var used = Set<Int64>([store.myId ?? 0])
        func item(_ id: Int64) -> MenuItem? {
            guard let chat = store.chats[id] else { return nil }
            return MenuItem("chat:\(id)", "", Self.dotted(peers.title(chat)), icon: avatar(id))
        }
        func five(_ ids: [Int64]) -> [MenuItem] {
            var items: [MenuItem] = []
            for id in ids where items.count < 5 {
                guard !used.contains(id), let chat = store.chats[id], peers.canPost(chat), chat.raw.object("type")?.type != "chatTypeSecret", let made = item(id) else { continue }
                used.insert(id)
                items.append(made)
            }
            return items
        }
        var items = store.myId.flatMap(item).map { [$0] } ?? []
        for block in [five(recent), five(favorite), five(store.list(.main))] where !block.isEmpty { items += [.separator] + block }
        if !store.folders.isEmpty { items += [.separator, MenuItem("folders", "Chat.Context.Folders", "Folders", icon: "menu_folder", submenu: true)] }
        items.append(MenuItem("more", "Chat.Context.Forward.More", "More...", icon: "menu_more"))
        let title: (MenuItem) -> String = { [strings] in $0.key.isEmpty ? $0.fallback : strings($0.key, fallback: $0.fallback) }
        let pick: (String) -> Void = { id in
            if id == "more" { more() } else if id.hasPrefix("chat:"), let chat = Int64(id.dropFirst(5)) { send(chat) }
        }
        var menu = MenuSubmenu(items: items, title: title, submenu: { entry in
            guard entry.id == "folders" else { return nil }
            let folders = store.folders.filter { !peers.chats(in: [.folder($0.id)], where: peers.canPost).isEmpty }
            return MenuSubmenu(items: folders.map { MenuItem("folder:\($0.id)", "", $0.title, icon: "menu_folder", submenu: true) }, title: title, submenu: { folder in
                let id = Int64(folder.id.dropFirst(7)) ?? 0
                return MenuSubmenu(items: peers.chats(in: [.folder(id)], where: peers.canPost).prefix(30).compactMap { item($0.id) }, title: title, pick: pick)
            }, pick: { _ in })
        }, pick: pick)
        menu.parentPicks = true
        return menu
    }

    // MARK: - Titles and picks

    func title(_ item: MenuItem) -> String? {
        switch item.id {
        case "readers": return extras.readers.map(readersTitle)
        case "emojiSets":
            // "Contains emoji from [2 packs]()": the link's brackets go.
            return strings.plural("Chat.Context.Message.ContainsEmoji", extras.emojiSets.count).replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]()", with: "")
        default: return nil
        }
    }

    /// Runs an item of this file; false: it is not one.
    func pick(_ item: String, _ message: HistoryMessage, at point: CGPoint, in bounds: CGSize, menu: MenuOverlay) -> Bool {
        switch item {
        case "translate": onTranslate?(message)
        case "summarize": onSummarize?(message)
        case "copyMedia":
            guard let path = account.files.state(message.file).path else { return true }
            if onCopyImage?(path) == true { onToast?(strings("Context.Alert.Copied", fallback: "Copied to Clipboard")) }
        case "savePhotos": savePhotos(message)
        case "gif.save", "gif.remove":
            guard let id = message.file?.int("id") else { return true }
            let add = item == "gif.save"
            change(TDObject(add ? "addSavedAnimation" : "removeSavedAnimation", ["animation": ["@type": "inputFileId", "id": id] as [String: Any]]),
                   add ? strings("Chat.Context.Gif.Added", fallback: "GIF saved") : strings("Chat.Context.Gif.Removed", fallback: "GIF removed"))
        case "stickerSet": extras.stickerSet.map { onOpenSets?([$0]) }
        case "sticker.favorite", "sticker.unfavorite":
            guard let id = message.content?.object("sticker")?.object("sticker")?.int("id") else { return true }
            let add = item == "sticker.favorite"
            change(TDObject(add ? "addFavoriteSticker" : "removeFavoriteSticker", ["sticker": ["@type": "inputFileId", "id": id] as [String: Any]]),
                   add ? strings("Chat.Context.Sticker.AddedToFavorites", fallback: "Sticker added to Favorites")
                       : strings("Chat.Context.Sticker.RemovedFromFavorites", fallback: "Sticker removed from Favorites"))
        case "sound.add":
            guard let id = message.file?.int("id") else { return true }
            change(TDObject("addSavedNotificationSound", ["sound": ["@type": "inputFileId", "id": id] as [String: Any]]),
                   strings("Chat.Context.SaveRingtone.AddSuccess", fallback: "Sound saved"))
        case "sound.remove":
            guard case .remove(let id)? = extras.sound else { return true }
            change(TDObject("removeSavedNotificationSound", ["notification_sound_id": String(id)]), strings("Chat.Context.SaveRingtone.RemoveSuccess", fallback: "Sound removed"))
        case "statistics", "pollStatistics": onStatistics?(message, item == "pollStatistics")
        case "emojiSets": onOpenSets?(extras.emojiSets)
        case "readers":
            // The list came after the menu had opened (or menus are drawn in the window): it opens in the menu's place.
            if let sub = readersMenu() { menu.openInPlace(sub, at: point, alignRight: false, in: bounds) }
            else if let readers = extras.readers, readers.isPrivate, readers.isLoaded, readers.readDate == nil {
                onToast?(strings("AlkuGram.ReadDate.OwnHidden", fallback: "You hide when you read messages, so Telegram does not tell you when others do."))
            }
        default: return false
        }
        return true
    }

    private func change(_ request: TDObject, _ done: String) {
        account.client.send(request) { [weak self] result in
            self?.onToast?(result.type == "error" ? result.string("message") ?? "" : done)
        }
    }

    /// Every photo of the album into one folder, downloaded first when needed; names already there get a number.
    private func savePhotos(_ message: HistoryMessage) {
        let ids = Set(extras.albumPhotos)
        let photos = account.history.messages(message.chatId).filter { ids.contains($0.id) }
        onPickFolder? { [weak self] folder in
            guard let self, let folder else { return }
            var left = photos.count, saved = 0
            for photo in photos {
                guard let id = photo.file?.int("id") else { left -= 1; continue }
                let finish: (String?) -> Void = { path in
                    if let path, (try? FileManager.default.copyItem(atPath: path, toPath: Self.free(photo.fileName, in: folder))) != nil { saved += 1 }
                    left -= 1
                    guard left == 0 else { return }
                    print("alkugram: \(saved) photos saved to \(folder)")
                    self.onToast?(self.strings("AlkuGram.Album.Saved", fallback: "Photos saved: %@").replacingOccurrences(of: "%@", with: "\(saved)"))
                }
                if let path = self.account.files.state(photo.file).path { finish(path) } else { self.account.files.download(id, done: finish) }
            }
        }
    }

    /// A path for `name` in `folder` that is not taken: "photo.jpeg", "photo (1).jpeg", ….
    static func free(_ name: String, in folder: String) -> String {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var path = folder + "/" + name, number = 1
        while FileManager.default.fileExists(atPath: path) {
            path = "\(folder)/\(base) (\(number))" + (ext.isEmpty ? "" : "." + ext)
            number += 1
        }
        return path
    }
}

extension ChatActions {
    /// The submenus of a message's menu: Forward's chats and the readers.
    func submenu(_ item: MenuItem, _ message: HistoryMessage) -> MenuSubmenu? {
        switch item.id {
        case "readers": return extras?.readersMenu()
        case "forward":
            let ids = history.albums[message.id] ?? [message.id]
            return extras?.forwardMenu({ [weak self] chat in self?.quickForward(ids, from: message.chatId, to: chat) },
                                       more: { [weak self] in self?.forward(ids, from: message.chatId) })
        default: return nil
        }
    }

    /// A chat picked in the submenu gets the messages at once.
    func quickForward(_ ids: [Int64], from chatId: Int64, to target: Int64) {
        account.forwardMessages(ids, from: chatId, to: [target]) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                let title = self.account.store.chats[target].map(PeerList(store: self.account.store, strings: self.strings).title) ?? ""
                self.extras?.onToast?(self.strings("AlkuGram.Forwarded", fallback: "Forwarded to %@").replacingOccurrences(of: "%@", with: title))
            case .failure(let error): self.extras?.onToast?(error.message)
            }
        }
    }
}
