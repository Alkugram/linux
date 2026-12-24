import Foundation
import TDClient

/// The rest of a message's menu, beside what `MessagePermissions` decides: Translate, Copy Media, the album's photos,
/// GIFs, stickers, sounds, who read it or reacted, and the emoji packs in the text (ChatMessageMenuItems.swift's
/// third, fourth and sixth blocks).
public struct MessageExtras: Equatable {
    public enum Sound: Equatable { case add, remove(Int64) }

    public var canTranslate = false
    public var canSummarize = false
    /// Copy Media: a photo that is on disk.
    public var canCopyMedia = false
    /// The photos of the message's album ("Save All Photos…" from two on).
    public var albumPhotos: [Int64] = []
    /// A GIF: whether it is among the saved ones (nil: not a GIF).
    public var gifSaved: Bool?
    /// A sticker's set, and whether the sticker is a favourite (nil: not a sticker).
    public var stickerSet: Int64?
    public var stickerFavorite: Bool?
    /// Music and voice messages that can become a notification sound, or are one.
    public var sound: Sound?
    /// The row about readers and reactions; nil when the message has none. `text` is empty while it loads.
    public var readers: MessageReaders?
    /// The emoji packs of the custom emoji in the text.
    public var emojiSets: [Int64] = []
    /// A post's statistics may be seen; a poll's votes over time.
    public var statistics = false, pollStatistics = false
    /// Somebody else's reactions may be taken off the message.
    public var deletesReactions = false

    public init() {}
}

/// Who read a message and who reacted (MessageReadMenuState). In a private chat: when it was read.
public struct MessageReaders: Equatable {
    public struct Person: Equatable {
        public var id: Int64
        /// A reaction as MessageReactions names it (the emoji, or "custom:<id>").
        public var reaction: String?
        public var date: Int
        public init(id: Int64, reaction: String? = nil, date: Int = 0) {
            self.id = id
            self.reaction = reaction
            self.date = date
        }
    }
    /// What the row counts: a voice message is listened to, a round video watched.
    public enum Kind: Equatable { case seen, listened, watched }

    public var isPrivate = false
    public var isLoaded = false
    public var kind = Kind.seen
    /// The message has reactions (the row's icon, and its count while it loads).
    public var reactionCount = 0
    public var reacted: [Person] = []
    public var viewers: [Person] = []
    /// Private chats: when it was read; nil when the user hides their own read time (the row then offers "Show Date").
    public var readDate: Int?

    public init() {}

    /// Reactions first, then the readers who did not react.
    public var people: [Person] {
        let first = Set(reacted.map(\.id))
        return reacted + viewers.filter { !first.contains($0.id) }
    }

    /// From TDLib's `messageViewers` and `addedReactions`.
    public mutating func take(viewers: TDObject?, reactions: TDObject?) {
        self.viewers = (viewers?.objects("viewers") ?? []).map { Person(id: $0.int("user_id") ?? 0, date: Int($0.int("view_date") ?? 0)) }
        reacted = (reactions?.objects("reactions") ?? []).compactMap { item in
            let sender = item.object("sender_id"), type = item.object("type")
            guard let id = sender?.int("user_id") ?? sender?.int("chat_id") else { return nil }
            let key = type?.type == "reactionTypeEmoji" ? type?.string("emoji") : type?.type == "reactionTypePaid" ? "⭐" : type?.int("custom_emoji_id").map { "custom:\($0)" }
            return Person(id: id, reaction: key, date: Int(item.int("date") ?? 0))
        }
        if let total = reactions?.int("total_count") { reactionCount = Int(total) }
        isLoaded = true
    }

    /// Which of TDLib's answers to getMessageReadDate make a row; false: none.
    public mutating func take(readDate: TDObject?) -> Bool {
        isPrivate = true
        isLoaded = true
        switch readDate?.type {
        case "messageReadDateRead": self.readDate = Int(readDate?.int("read_date") ?? 0); return true
        case "messageReadDateMyPrivacyRestricted": return true
        default: return false
        }
    }
}

extension MessageMenu {
    /// Copy Media and Save As… follow Copy Text; the row's order is the Mac's third block.
    static func thirdBlock(_ message: HistoryMessage, copy: [MenuItem], save: MenuItem?, _ extras: MessageExtras) -> [MenuItem] {
        guard !message.isService else { return copy }
        var block: [MenuItem] = []
        if extras.canTranslate { block.append(MenuItem("translate", "Chat.Context.Translate", "Translate", icon: "menu_translate")) }
        if extras.canSummarize { block.append(MenuItem("summarize", "Chat.Context.Summarize", "Summarize", icon: "menu_collapse")) }
        block += copy
        if extras.albumPhotos.count > 1 { block.append(MenuItem("savePhotos", "Chat.Context.SaveAllPhotos", "Save All Photos…", icon: "menu_save_as")) }
        if let saved = extras.gifSaved {
            block.append(saved ? MenuItem("gif.remove", "Message.Context.RemoveGif", "Remove GIF", icon: "menu_remove_gif")
                               : MenuItem("gif.save", "Message.Context.SaveGif", "Save GIF", icon: "menu_add_gif"))
        }
        if extras.stickerSet != nil { block.append(MenuItem("stickerSet", "Context.ViewStickerSet", "View Sticker Set", icon: "menu_view_sticker_set")) }
        if let favorite = extras.stickerFavorite {
            block.append(favorite ? MenuItem("sticker.unfavorite", "Chat.Context.RemoveFavoriteSticker", "Remove from Favorites", icon: "menu_remove_from_favorites")
                                  : MenuItem("sticker.favorite", "Chat.Context.AddFavoriteSticker", "Add to Favorites", icon: "menu_add_to_favorites"))
        }
        switch extras.sound {
        case .add: block.append(MenuItem("sound.add", "Chat.Context.SaveRingtone.Add", "Save for Notifications", icon: "menu_note_download"))
        case .remove: block.append(MenuItem("sound.remove", "Chat.Context.SaveRingtone.Remove", "Remove from Notifications", icon: "menu_note_slash"))
        case nil: break
        }
        if extras.canCopyMedia { block.append(MenuItem("copyMedia", "Chat.Context.CopyMedia", "Copy Media", icon: "menu_copy_media", shortcut: "C")) }
        if let save { block.append(save) }
        if extras.statistics { block.append(MenuItem("statistics", "Chat.Context.ViewStatistics", "View Statistics", icon: "menu_statistics")) }
        if extras.pollStatistics { block.append(MenuItem("pollStatistics", "MessagePollStats.Title", "Poll Statistics", icon: "menu_statistics")) }
        return block
    }
}
