import AlkuCore
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// Inline mode: "@bot query" at the start of the composer's text asks the bot for results (ChatInteraction's
/// contextQueryResult). What is typed goes to the bot, as in every Telegram app; the user's location never does.
public final class InlineBots {
    public struct Query: Equatable {
        public var username: String
        public var text: String
    }

    /// The results of one query, growing page by page.
    public struct Results {
        public var bot: Int64
        public var chat: Int64
        public var query: Query
        public var id: Int64
        public var items: [TDObject]
        public var button: TDObject?
        var next: String
    }

    let account: Account
    /// How long the text rests before the bot is asked.
    public var delay: TimeInterval = 0.4
    /// Off in headless shots of a real account.
    public var active = true
    public private(set) var results: Results?
    /// `more`: only a page was added.
    public var onChange: ((_ more: Bool) -> Void)?

    private var current: (query: Query, chat: Int64)?
    /// Usernames asked for; 0: not an inline bot.
    private var bots: [String: Int64] = [:]
    /// Raised with each new query: an answer to an older one is dropped.
    private var turn = 0
    private var loadsMore = false

    public init(account: Account) { self.account = account }

    /// "@name text"; the space ends the name.
    public static func parse(_ text: String) -> Query? {
        guard text.hasPrefix("@"), let space = text.firstIndex(where: { $0 == " " || $0 == "\n" }) else { return nil }
        let name = text[text.index(after: text.startIndex)..<space]
        guard (3...32).contains(name.count), name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else { return nil }
        return Query(username: name.lowercased(), text: String(text[text.index(after: space)...]).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The bot was found (or is none): `placeholder` may have an answer now.
    public var onBot: (() -> Void)?

    /// What the bot asks for, shown after "@bot " while nothing follows it.
    public func placeholder(_ text: String) -> String? {
        guard let query = Self.parse(text), query.text.isEmpty, text.utf16.count == query.username.utf16.count + 2, text.hasSuffix(" "),
              let user = bots[query.username].flatMap({ account.store.users[$0] }) ?? account.store.users.values.first(where: { $0.username?.lowercased() == query.username }),
              let type = user.raw.object("type"), type.bool("is_inline"), let hint = type.string("inline_query_placeholder"), !hint.isEmpty else { return nil }
        return hint
    }

    /// The composer's text or chat changed.
    public func update(_ text: String, chat: Int64?) {
        guard active, let chat, account.store.chats[chat]?.type != "chatTypeSecret", let query = Self.parse(text) else { stop(); return }
        if let current, current.query == query, current.chat == chat { return }
        let sameBot = current?.query.username == query.username && current?.chat == chat
        current = (query, chat)
        turn += 1
        loadsMore = false
        // The old results stay while the same bot looks for the new ones.
        if !sameBot, results != nil { results = nil; onChange?(false) }
        let turn = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.turn == turn else { return }
            self.bot(query.username) { [weak self] bot in
                guard let self, self.turn == turn else { return }
                self.onBot?()
                if let bot { self.ask(bot, chat, query, offset: "") } else if self.results != nil { self.results = nil; self.onChange?(false) }
            }
        }
    }

    public func stop() {
        turn += 1
        current = nil
        loadsMore = false
        guard results != nil else { return }
        results = nil
        onChange?(false)
    }

    /// The next page, when the list is near its end.
    public func more() {
        guard let results, !results.next.isEmpty, !loadsMore else { return }
        loadsMore = true
        ask(results.bot, results.chat, results.query, offset: results.next)
    }

    private func bot(_ name: String, done: @escaping (Int64?) -> Void) {
        func inline(_ user: UserSummary?) -> Bool { user?.type == "userTypeBot" && user?.raw.object("type")?.bool("is_inline") == true }
        if let id = bots[name] { done(id == 0 ? nil : id); return }
        if let user = account.store.users.values.first(where: { $0.username?.lowercased() == name }) {
            bots[name] = inline(user) ? user.id : 0
            done(inline(user) ? user.id : nil)
            return
        }
        account.client.send(TDObject("searchPublicChat", ["username": name])) { [weak self] chat in
            guard let self else { return }
            let user = chat.object("type")?.int("user_id").flatMap { self.account.store.users[$0] }
            // A failed request may work later.
            if chat.type == "chat" || chat.int("code") == 400 { self.bots[name] = inline(user) ? user?.id : 0 }
            done(inline(user) ? user?.id : nil)
        }
    }

    private func ask(_ bot: Int64, _ chat: Int64, _ query: Query, offset: String) {
        let turn = turn
        account.client.send(TDObject("getInlineQueryResults", ["bot_user_id": bot, "chat_id": chat, "query": query.text, "offset": offset])) { [weak self] answer in
            guard let self, self.turn == turn else { return }
            self.loadsMore = false
            guard answer.type == "inlineQueryResults" else {
                // No answer in time: a later page can be asked for again, a first one leaves nothing.
                if offset.isEmpty, self.results != nil { self.results = nil; self.onChange?(false) }
                return
            }
            let items = answer.objects("results").filter { !($0.string("id") ?? "").isEmpty }
            if offset.isEmpty {
                self.results = Results(bot: bot, chat: chat, query: query, id: answer.int("inline_query_id") ?? 0, items: items, button: answer.object("button"), next: answer.string("next_offset") ?? "")
                self.onChange?(false)
            } else {
                guard self.results != nil else { return }
                let known = Set(self.results?.items.compactMap { $0.string("id") } ?? [])
                self.results?.items += items.filter { !known.contains($0.string("id") ?? "") }
                self.results?.id = answer.int("inline_query_id") ?? self.results?.id ?? 0
                // An empty page is the last one, whatever the bot says.
                self.results?.next = items.isEmpty ? "" : answer.string("next_offset") ?? ""
                self.onChange?(true)
            }
        }
    }
}

extension ChatPaneLibrary {
    /// Sends an inline bot's result to the open chat, with the reply and options of any message. False when the chat
    /// does not take it now.
    @discardableResult
    public func sendInline(_ query: Int64, _ result: String, _ change: ((inout SendOptions) -> Void)? = nil) -> Bool {
        guard let chat = writeChatId else { return false }
        if place == .scheduled, change == nil {
            askSchedule { [weak self] schedule in self?.sendInline(query, result) { $0.schedule = schedule } }
            return true
        }
        // Inline bots go with stickers and GIFs in a group's permissions (can_send_other_messages).
        let stands: [Batch] = [[["@type": "inputMessageSticker"]]]
        var asked = sendDefaults
        change?(&asked)
        if let refusal = refusal(asked, stands) { onNotice?(refusal); return false }
        guard mayWrite?(asked, stands) ?? true else { return false }
        let options = optionsForSending(change)
        var request = TDObject("sendInlineQueryResultMessage", ["chat_id": chat, "query_id": query, "result_id": result, "hide_via_bot": false])
        options.apply(to: &request)
        account.client.send(request) { [weak self] answer in
            if answer.type == "error" { self?.onNotice?(answer.string("message") ?? "") }
        }
        onSent?(options)
        return true
    }
}

/// How the results look: a grid of pictures when all are pictures, otherwise rows of 60.
public enum InlineResultRows {
    public struct Cell: Equatable {
        public var index: Int
        public var x, y, width, height: Double
    }

    public static func isGrid(_ items: [TDObject]) -> Bool {
        !items.isEmpty && items.allSatisfy { ["inlineQueryResultPhoto", "inlineQueryResultAnimation", "inlineQueryResultSticker"].contains($0.type) }
    }

    /// Rows about 100 high that fill the width (makeMediaEnties); the last keeps its height. A gap of 1 between.
    public static func pack(_ sizes: [CGSize], width: Double, from start: Int = 0) -> [(height: Double, cells: [Cell])] {
        var rows: [(height: Double, cells: [Cell])] = [], line: [(Int, Double)] = []
        func close(_ fills: Bool) {
            guard !line.isEmpty else { return }
            let gaps = Double(line.count - 1), sum = line.reduce(0) { $0 + $1.1 }
            let height = fills ? min(120, ((width - gaps) / sum).rounded()) : min(100, (width - gaps) / sum)
            var x = 0.0
            let cells = line.enumerated().map { place, item -> Cell in
                let last = fills && place == line.count - 1
                let w = last ? width - x : min(width - x, (item.1 * height).rounded())
                defer { x += w + 1 }
                return Cell(index: item.0 + start, x: x, y: 0, width: w, height: height)
            }
            rows.append((height + 1, cells))
            line = []
        }
        for (index, size) in sizes.enumerated() {
            line.append((index, min(3, max(0.5, size.height > 0 ? size.width / size.height : 1))))
            if line.reduce(0, { $0 + $1.1 }) * 100 + Double(line.count - 1) >= width { close(true) }
        }
        close(false)
        return rows
    }

    public static func size(_ item: TDObject) -> CGSize {
        let object = item.object("animation") ?? item.object("sticker") ?? item.object("photo")?.objects("sizes").last
        return CGSize(width: Double(object?.int("width") ?? 1), height: Double(object?.int("height") ?? 1))
    }

    /// The picture's file: a small one that is enough for a row, a larger one for the grid.
    public static func file(_ item: TDObject, large: Bool) -> TDObject? {
        if let sizes = item.object("photo")?.objects("sizes"), !sizes.isEmpty {
            return (sizes.first { ($0.int("width") ?? 0) >= (large ? 240 : 100) } ?? sizes.last)?.object("photo")
        }
        if let sizes = item.object("game")?.object("photo")?.objects("sizes"), !sizes.isEmpty { return sizes.first?.object("photo") }
        for key in ["animation", "video", "document"] { if let file = item.object(key)?.object("thumbnail")?.object("file") { return file } }
        return (item.object("audio")?.object("album_cover_thumbnail") ?? item.object("thumbnail"))?.object("file")
    }

    /// The largest picture up to 1280 points of a photo, for a held look; other kinds have their thumbnail alone.
    public static func full(_ item: TDObject) -> TDObject? {
        item.object("photo")?.objects("sizes").filter { max($0.int("width") ?? 0, $0.int("height") ?? 0) <= 1280 }.max { ($0.int("width") ?? 0) < ($1.int("width") ?? 0) }?.object("photo")
    }

    public static func texts(_ item: TDObject, _ strings: Strings) -> (title: String, detail: String) {
        func text(_ object: TDObject?, _ key: String) -> String { object?.string(key) ?? "" }
        var title = item.string("title") ?? "", detail = item.string("description") ?? ""
        switch item.type {
        case "inlineQueryResultArticle": if detail.isEmpty { detail = text(item, "url") }
        case "inlineQueryResultContact":
            let contact = item.object("contact")
            title = [text(contact, "first_name"), text(contact, "last_name")].filter { !$0.isEmpty }.joined(separator: " ")
            detail = PhoneNumbers.formatted(text(contact, "phone_number"))
        case "inlineQueryResultVenue": (title, detail) = (text(item.object("venue"), "title"), text(item.object("venue"), "address"))
        case "inlineQueryResultGame": (title, detail) = (text(item.object("game"), "title"), text(item.object("game"), "description"))
        case "inlineQueryResultAudio":
            let audio = item.object("audio")
            (title, detail) = (text(audio, "title"), text(audio, "performer"))
            if title.isEmpty { title = text(audio, "file_name") }
        case "inlineQueryResultSticker": title = text(item.object("sticker"), "emoji")
        case "inlineQueryResultDocument": if title.isEmpty { title = text(item.object("document"), "file_name") }
        case "inlineQueryResultVoiceNote", "inlineQueryResultVideo":
            if detail.isEmpty, let seconds = (item.object("voice_note") ?? item.object("video"))?.int("duration") { detail = ChatPaneLibrary.clock(Int(seconds)) }
        default: break
        }
        if title.isEmpty, detail.isEmpty, item.type != "inlineQueryResultPhoto", item.type != "inlineQueryResultAnimation" { title = strings("Peer.ServiceMessage", fallback: "Message") }
        return (title, detail)
    }
}

/// The results' pictures: `Media("inlineResult:<key>")` slots.
public final class InlinePictures {
    let account: Account
    let avatars: Avatars
    private var slots: [String: (file: TDObject?, full: TDObject?, letter: String, fills: Bool)] = [:]
    private var images: [Int64: LoomCGImage] = [:]
    private var asked: Set<Int64> = []
    private var layers: [() -> Layer?] = []

    public init(account: Account, avatars: Avatars) {
        self.account = account
        self.avatars = avatars
    }

    static let prefix = "inlineResult:"

    /// The name of a result's picture; without one, the first letter of its title. `full` is the picture for a held look.
    public func name(_ key: String, _ file: TDObject?, full: TDObject? = nil, title: String, fills: Bool) -> String {
        let name = Self.prefix + key
        slots[name] = (file, full, title, fills)
        return name
    }

    public func reset() { slots = [:]; asked = []; images = [:] }

    public func hostedLayer(_ element: Element) -> LoomHostedLayer? {
        guard element.style.image.hasPrefix(Self.prefix) else { return nil }
        let layer = Layer(self)
        layers.removeAll { $0() == nil }
        layers.append { [weak layer] in layer }
        return layer
    }

    private func image(_ name: String, full: Bool) -> LoomCGImage? {
        guard let slot = slots[name] else { return nil }
        if full, let id = slot.full?.int("id") {
            if let image = images[id] { return image }
            load(id)
        }
        if let id = slot.file?.int("id") {
            if let image = images[id] { return image }
            load(id)
            if slot.fills { return nil }
        }
        let letter = Avatars.initials(slot.letter)
        return avatars.image("avatar:letters:50:\(abs(slot.letter.utf8.reduce(0) { $0 &* 31 &+ Int($1) }) % 7):\(letter.prefix(1))")
    }

    private func load(_ id: Int64) {
        guard asked.insert(id).inserted else { return }
        account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 8, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
            guard let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let image = MapPictures.image(at: path)
                DispatchQueue.main.async {
                    guard let self, let image, self.asked.contains(id) else { return }
                    self.images[id] = image
                    for layer in self.layers { layer()?.refresh() }
                }
            }
        }
    }

    final class Layer: LoomHostedLayer {
        let layer = LoomCALayer()
        private weak var owner: InlinePictures?
        private var name = "", full = false

        init(_ owner: InlinePictures) {
            self.owner = owner
            layer.contentsGravity = .resizeAspectFill
            layer.masksToBounds = true
        }

        func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
            name = element.style.image
            full = max(size.width, size.height) > 250
            layer.contentsScale = scale
            layer.cornerRadius = owner?.slots[name]?.fills == true ? 0 : 10
            refresh()
        }

        func refresh() { layer.contents = owner?.image(name, full: full) }
    }
}
