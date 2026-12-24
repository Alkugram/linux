import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import LoomLinux
import TDClient

/// The round button beside a post that opens the forward picker (ChatCompactChrome.shareButton); the history's document
/// shows it while the pointer is over the message.
extension ChatHistoryLibrary {
    /// How much narrower a bubble is that has the button (ChatCompactRowGeometry.blockWidth: 35 for each).
    static let shareRoom: CGFloat = 35
    /// The button's side: (26 + 4) × 1.05; its place is measured with (29 + 4) × 1.05.
    static let shareSide: CGFloat = 31.5

    /// Posts of a channel that does not show its authors' profiles (ChatCompactChrome.channel), posts of a channel that were
    /// forwarded to a chat (ChatCompactForward.canShare), and single pictures from bots
    /// (mediaShares).
    func shares(_ message: HistoryMessage) -> Bool {
        guard message.isIncoming, !message.isService, thread?.scheduled != true, thread?.log != true,
              let chat = account.store.chats[message.chatId], !chat.raw.bool("has_protected_content") else { return false }
        if message.channel != nil { return !showsProfiles(chat) }
        if isSaved(message.chatId) { return false }
        // The first of its sender, the author it was forwarded from and the chat it came through that is a channel, a group or
        // a bot decides.
        func isBot(_ user: Int64?) -> Bool { user.flatMap { account.store.users[$0] }?.type == "userTypeBot" }
        let picture = (message.albumId ?? 0) == 0 && ["messagePhoto", "messageVideo", "messageAnimation"].contains(message.contentType)
        if isBot(message.senderUserId) { return picture }
        guard let forward = message.forward else { return false }
        if let sender = message.senderChatId { return Self.isBroadcast(account.store.chats[sender]) }
        if let origin = forward.chatId { return Self.isBroadcast(account.store.chats[origin]) || forward.isChannelPost }
        if isBot(forward.userId) { return picture }
        return forward.sourceChatId.map { Self.isBroadcast(account.store.chats[$0]) } == true
    }

    /// The message a forward came from; the button opens it then. The server names it in Saved Messages, in the Replies chat and
    /// under a channel's posts in its group (ChatCompactChrome.savedSource); for the user's own forwards it was written down
    /// when they were sent (alkuGramForwardSource).
    func forwardOrigin(_ message: HistoryMessage) -> (chat: Int64, message: Int64)? {
        // A message that a hashtag's search found: its own chat.
        if let origin = account.replies.origin(message.chatId, message.id) { return origin }
        guard let forward = message.forward, message.delivery == .sent, message.listed != true, thread?.scheduled != true, thread?.log != true else { return nil }
        if let chat = forward.sourceOriginChatId, let id = forward.sourceOriginMessageId {
            return chat == message.chatId ? nil : (chat, id)
        }
        guard message.isOutgoing || isSaved(message.chatId) else { return nil }
        return account.forwardSources.source(chat: message.chatId, message: message.id).map { ($0.chat, $0.message) }
    }

    /// Whether a button stands beside the message: that of its source, unless it can be shared (ChatCompactChrome.layout).
    func hasSideButton(_ message: HistoryMessage) -> Bool { shares(message) || forwardOrigin(message) != nil }

    /// Puts the button beside a row's bubble; the pointer over the row shows it.
    func placeShare(_ fields: inout LoomRecord) {
        guard let building, let message = shareMessage, message.id == building, let x = fields["x"]?.asDouble, let y = fields["y"]?.asDouble,
              let w = fields["w"]?.asDouble, let h = fields["h"]?.asDouble, w > 0 else { return }
        let side = Self.shareSide
        let origin = shares(message) ? nil : forwardOrigin(message)
        // On the right of what others sent, on the left of the user's own.
        // Without bubbles at the row's right, under the time (ChatCompactChrome.List).
        let rect = message.listed == true ? CGRect(x: width - 20 - 34.65, y: 22, width: side, height: side) : CGRect(x: message.isIncoming ? CGFloat(x + w) + 10 : CGFloat(x) - 10 - side, y: CGFloat(y + h) - 34.65 + 3, width: side, height: side)
        var chrome: [String: Value] = ["sx": .num(0)]
        if case let .record(own)? = fields["chrome"] { for (name, value) in own { chrome[name] = value } }
        let name = origin == nil ? "icon.chatShare" : overWallpaper ? "icon.chatGotoBubble" : "icon.chatGoto"
        let icon: CGFloat = name == "icon.chatGoto" ? 30 : 28, inset = (side - icon) / 2
        chrome["share"] = .record([
            "x": .num(rect.minX), "y": .num(rect.minY), "w": .num(side), "h": .num(side), "r": .num(side / 2), "ps": .num(1.03), "pid": .string("share"),
            // Over a wallpaper: chatServiceItemTextColor on a blurred black (blurServiceColor); else in the accent.
            "i": .string(overWallpaper ? "\(name)@\(serviceText.hex)" : name),
            "ix": .num(inset), "iy": .num(inset), "iw": .num(icon), "ih": .num(icon),
            "blur": overWallpaper ? .string(RGBA(0, 0, 0, palette.isDark ? 0.5 : 0.25).hex) : .null, "fill": .null,
        ])
        fields["chrome"] = .record(chrome)
        pendingHits.append(HistoryHit(rect: rect, target: origin.map { "goto:\($0.chat):\($0.message)" } ?? "share:\(message.chatId):\(message.id)"))
    }

    /// The messages the button sends on: the post, or all of its album.
    public func shareIds(_ id: Int64) -> [Int64] { albums[id] ?? [id] }
}
