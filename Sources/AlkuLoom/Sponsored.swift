import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// A sponsored message as TDLib gives it (`sponsoredMessage`).
public struct SponsoredAd {
    public var chatId: Int64
    public var id: Int64
    public var recommended: Bool
    public var reportable: Bool
    public var title: String
    public var button: String
    public var url: String
    public var sponsor: String
    public var info: String
    /// The text of the advertisement (`formattedText`) and its picture (`photo`): the content's, else the sponsor's.
    public var text: TDObject?
    public var picture: TDObject?
    /// The content is a photo, a video or an animation: drawn large, and a click on it is a click on the media.
    public var hasMedia: Bool

    public init?(_ ad: TDObject, chat: Int64) {
        guard let id = ad.int("message_id"), id != 0 else { return nil }
        chatId = chat
        self.id = id
        recommended = ad.bool("is_recommended")
        reportable = ad.bool("can_be_reported")
        title = ad.string("title") ?? ""
        button = ad.string("button_text") ?? ""
        let sponsor = ad.object("sponsor"), content = ad.object("content")
        url = sponsor?.string("url") ?? ""
        self.sponsor = sponsor?.string("info") ?? ""
        info = ad.string("additional_info") ?? ""
        text = content?.object("text") ?? content?.object("caption")
        hasMedia = ["messagePhoto", "messageVideo", "messageAnimation"].contains(content?.type)
        let media = content?.object("video") ?? content?.object("animation")
        if let photo = content?.object("photo") { picture = photo }
        else if hasMedia, let cover = content?.object("cover") { picture = cover }
        else if hasMedia, let thumbnail = media?.object("thumbnail") {
            picture = TDObject("photo", ["sizes": [["@type": "photoSize", "type": "m", "width": thumbnail.int("width") ?? 0, "height": thumbnail.int("height") ?? 0, "photo": thumbnail.object("file")?.fields ?? [:]] as [String: Any]]])
        } else { picture = sponsor?.object("photo") }
    }

    /// The advertisement as a post of the channel, which the history draws as a link preview with the ad's own button.
    func message(date: Int, label: String) -> HistoryMessage {
        var preview: [String: Any] = ["@type": "linkPreview", "sponsored": true, "reportable": reportable, "url": url, "site_name": label, "title": title,
                                      "ad_button": button, "show_large_media": hasMedia]
        if let text { preview["description"] = text.fields }
        if let picture { preview["type"] = ["@type": "linkPreviewTypePhoto", "photo": picture.fields] as [String: Any] }
        return HistoryMessage(TDObject("message", [
            "id": id, "chat_id": chatId, "date": date, "is_outgoing": false, "is_channel_post": true,
            "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "", "entities": [Any]()] as [String: Any], "link_preview": preview] as [String: Any],
        ]))
    }
}

/// Telegram's sponsored messages, which section 3.3 of its API terms asks every client to show, by the rules of
/// core.telegram.org/api/sponsored-messages: asked for when a channel or a bot's chat opens and kept for five minutes;
/// in a channel after the last post (and, if the server says so, every `messages_between` posts above it), in a bot's
/// chat above the messages; reported as seen once the whole of it was on screen, and as clicked for any click.
public final class SponsoredMessages {
    static let lifetime: TimeInterval = 300
    let account: Account
    let strings: Strings
    public var now: () -> Date = Date.init
    /// Off in runs that only look at a real account.
    public var isOn = true
    /// AlkuGram's Disable Ads: none are asked for nor shown.
    public var isHidden: () -> Bool = { false }
    /// The advertisements of a chat came or went.
    public var onChange: ((Int64) -> Void)?

    struct Loaded { var at: Date; var ads: [SponsoredAd]; var between: Int }
    private(set) var loaded: [Int64: Loaded] = [:]
    private var asking: Set<Int64> = []
    /// Where advertisements between posts stand: the post each one follows, by chat.
    private var places: [Int64: [Int64: Int64]] = [:]
    private var seen: Set<String> = []

    public init(account: Account, strings: Strings) {
        self.account = account
        self.strings = strings
    }

    func isBot(_ chat: Int64) -> Bool {
        account.store.chats[chat]?.userId.map { account.store.users[$0]?.type == "userTypeBot" } ?? false
    }

    /// The chat was opened.
    public func open(_ chat: Int64) {
        guard isOn, !isHidden(), isBot(chat) || ChatHistoryLibrary.isBroadcast(account.store.chats[chat]), !asking.contains(chat) else { return }
        if let have = loaded[chat], now().timeIntervalSince(have.at) < Self.lifetime { return }
        asking.insert(chat)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let answer = try? await self.account.client.request(TDObject("getChatSponsoredMessages", ["chat_id": chat]))
            var ads = (answer?.objects("messages") ?? []).compactMap { SponsoredAd($0, chat: chat) }
            for (index, ad) in ads.enumerated() { ads[index].picture = await self.download(ad.picture) }
            self.asking.remove(chat)
            self.places[chat] = nil
            self.loaded[chat] = Loaded(at: self.now(), ads: ads, between: Int(answer?.int("messages_between") ?? 0))
            self.onChange?(chat)
        }
    }

    /// "The content must be fully downloaded before the message is shown": the picture with its file on disk.
    @MainActor
    func download(_ picture: TDObject?) async -> TDObject? {
        guard let picture else { return nil }
        guard let shown = ChatHistoryLibrary.previewPicture(TDObject("linkPreviewTypePhoto", ["photo": picture.fields])) else { return nil }
        if shown.path != nil { return picture }
        guard let file = try? await account.client.request(TDObject("downloadFile", ["file_id": shown.fileId, "priority": 16, "offset": 0, "limit": 0, "synchronous": true])),
              file.object("local")?.bool("is_downloading_completed") == true else { return nil }
        return TDObject("photo", ["sizes": [["@type": "photoSize", "type": "m", "width": Int(shown.size.width), "height": Int(shown.size.height), "photo": file.fields] as [String: Any]]])
    }

    private func current(_ chat: Int64) -> Loaded? { isOn && !isHidden() ? loaded[chat] : nil }

    public func ad(_ chat: Int64, _ id: Int64) -> SponsoredAd? { current(chat)?.ads.first { $0.id == id } }

    /// The advertisement above a bot's chat.
    public func bar(_ chat: Int64) -> SponsoredAd? { isBot(chat) ? current(chat)?.ads.first : nil }

    func label(_ ad: SponsoredAd) -> String {
        ad.recommended ? strings("ChatMessage.Recommended.Title", fallback: "Recommended") : strings("ChatMessage.Sponsored.Title", fallback: "Ad")
    }

    /// The advertisements among a channel's shown posts (oldest first), by the post each one follows. The first is
    /// under the newest post; the rest go `between` posts apart above it and then stay where they were put.
    public func rows(_ chat: Int64, posts: [HistoryMessage], atEnd: Bool) -> [Int64: HistoryMessage] {
        guard !isBot(chat), let loaded = current(chat), let first = loaded.ads.first, let last = posts.last else { return [:] }
        var result: [Int64: HistoryMessage] = [:]
        if loaded.between > 0 {
            var places = self.places[chat] ?? [:]
            let index = Dictionary(posts.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { $1 })
            var above = places.values.compactMap { index[$0] }.min() ?? posts.count - 1
            for ad in loaded.ads.dropFirst() where places[ad.id] == nil {
                guard places.isEmpty || !places.values.compactMap({ index[$0] }).isEmpty else { break }
                above -= loaded.between
                guard above >= 0 else { break }
                places[ad.id] = posts[above].id
            }
            self.places[chat] = places
            for ad in loaded.ads.dropFirst() {
                if let post = places[ad.id], let at = index[post] { result[post] = ad.message(date: posts[at].date, label: label(ad)) }
            }
        }
        if atEnd { result[last.id] = first.message(date: last.date, label: label(first)) }
        return result
    }

    /// The whole of an advertisement is on screen. Told to the server once each time it is loaded, and only in a normal
    /// run (`viewMessages` is one of the client's `telling` requests).
    public func viewed(_ chat: Int64, _ id: Int64) {
        guard let loaded = current(chat), ad(chat, id) != nil, seen.insert("\(chat):\(id):\(loaded.at.timeIntervalSince1970)").inserted else { return }
        account.client.send(TDObject("viewMessages", ["chat_id": chat, "message_ids": [id], "source": ["@type": "messageSourceChatHistory"], "force_read": false]))
    }

    /// The advertisement was opened, by its button, its title, its text or (`media`) its picture.
    public func clicked(_ ad: SponsoredAd, media: Bool) {
        account.client.send(TDObject("clickChatSponsoredMessage", ["chat_id": ad.chatId, "message_id": ad.id, "is_media_click": media, "from_fullscreen": false]))
    }

    public func remove(_ chat: Int64, _ id: Int64) {
        loaded[chat]?.ads.removeAll { $0.id == id }
        onChange?(chat)
    }

    /// The advertisement's menu (ChatMessageMenuItems): who pays for it, about, report, hide.
    public func menuItems(_ ad: SponsoredAd) -> [MenuItem] {
        var items: [MenuItem] = []
        if !ad.sponsor.isEmpty || !ad.info.isEmpty { items.append(MenuItem("advertiser", "Chat.Message.Sponsored.Advertiser", "Advertiser info")) }
        if ad.reportable {
            items.append(MenuItem("about", "ChatMessage.Sponsored.About", "About This Ad"))
            items.append(MenuItem("report", "ChatMessage.Sponsored.Report", "Report Ad"))
        } else { items.append(MenuItem("what", "Chat.Message.Sponsored.What", "What are sponsored messages?")) }
        items.append(MenuItem("hide", "Chat.Context.HideAd", "Hide Ad"))
        return items
    }

    public enum ReportStep: Equatable {
        case options(title: String, [Option]), done, hidden, premium, failed
        public struct Option: Equatable { public var id: String, text: String }
    }

    /// One step of a report: with no option the server answers what there is to choose from.
    @MainActor
    public func report(_ ad: SponsoredAd, option: String) async -> ReportStep {
        await report("reportChatSponsoredMessage", ["chat_id": ad.chatId, "message_id": ad.id], option: option)
    }
    @MainActor
    public func report(_ ad: SponsoredChat, option: String) async -> ReportStep {
        await report("reportSponsoredChat", ["sponsored_chat_unique_id": ad.id], option: option)
    }
    @MainActor
    public func report(_ ad: VideoAd, option: String) async -> ReportStep {
        await report("reportVideoMessageAdvertisement", ["advertisement_unique_id": ad.id], option: option)
    }
    @MainActor
    private func report(_ method: String, _ fields: [String: Any], option: String) async -> ReportStep {
        let answer = try? await account.client.request(TDObject(method, fields.merging(["option_id": option]) { $1 }))
        switch answer?.type {
        case "reportSponsoredResultOk": return .done
        case "reportSponsoredResultAdsHidden": return .hidden
        case "reportSponsoredResultPremiumRequired": return .premium
        case "reportSponsoredResultOptionRequired":
            return .options(title: answer?.string("title") ?? "", (answer?.objects("options") ?? []).map { .init(id: $0.string("id") ?? "", text: $0.string("text") ?? "") })
        default: return .failed
        }
    }

    public var isPremium: () -> Bool = { false }

    /// The runs of a text with "[words](address)" links, for the Mac's "About These Ads" (monetization.adInfoRuns).
    public static func runs(_ text: String) -> Value {
        let markdown = LoomMarkdown.parse(text), words = markdown.string as NSString
        var runs: [Value] = [], offset = 0
        func add(_ end: Int, _ link: String?) {
            guard end > offset else { return }
            var run: [String: Value] = ["text": .string(words.substring(with: NSRange(location: offset, length: end - offset)))]
            if let link { run["link"] = .string(link) }
            runs.append(.record(LoomRecord(run)))
            offset = end
        }
        for (range, target) in markdown.links { add(min(range.location, words.length), nil); add(min(range.location + range.length, words.length), target) }
        add(words.length, nil)
        return .list(runs)
    }

    /// Turns advertisements off for a Premium user (false: Premium is needed).
    public func hide() -> Bool {
        guard isPremium() else { return false }
        account.client.send(TDObject("toggleHasSponsoredMessagesEnabled", ["has_sponsored_messages_enabled": false]))
        let chats = Array(loaded.keys)
        loaded = [:]
        for chat in chats { onChange?(chat) }
        return true
    }
}

extension HistoryMessage {
    /// An advertisement drawn as a post (`SponsoredAd.message`).
    var isSponsored: Bool { contentType == "messageText" && text.isEmpty && content?.object("link_preview")?.bool("sponsored") == true }
}

extension ChatHistoryLibrary {
    /// The row of an advertisement: the bubble of a link preview without a time, "what's this?" after its label, and the
    /// round column with ✕ and ⋯ beside the bubble (ChatLoomDrawnWebpageMedia.addAdSettings).
    func adRow(_ ad: HistoryMessage, showsAvatar: Bool) -> (CGFloat, Value) {
        bubbleRow(ad, group: showsAvatar, showsName: false, showsAvatar: false, neighbors: .make(mergedAbove: false, mergedBelow: false))
    }

    /// A click on "ad:<what>:<chat>:<id>" (without "ad:").
    public func adClicked(_ target: String) {
        let parts = target.split(separator: ":").map(String.init)
        guard parts.count == 3, let chat = Int64(parts[1]), let id = Int64(parts[2]), let row = adRows.first(where: { $0.value == id })?.key else { return }
        onAd?(parts[0], chat, id, row)
    }

    func drawAdChrome(_ ad: HistoryMessage, preview: CGRect, picture: CGRect?, bubble: CGRect, color: RGBA, boxes: inout [Value], parts: inout [Value]) {
        let link = ad.content?.object("link_preview"), id = "\(ad.chatId):\(ad.id)", reportable = link?.bool("reportable") == true
        func hit(_ rect: CGRect, _ what: String) { pendingHits.append(HistoryHit(rect: rect, target: "ad:\(what):\(id)")) }
        if reportable {
            let what = texts.shape("adw\(id)", [TextPiece(strings("Chat.Ad.WhatThis", fallback: "what's this?"), LoomShapedFont.systemFont(ofSize: 11), color)], maxWidth: 1000)
            let label = ChatPaneLibrary.width(link?.string("site_name") ?? "", nameFont)
            let pill = CGRect(x: preview.minX + 8 + label + 5, y: preview.minY + 4, width: what.size.width + 6, height: what.size.height + 2)
            boxes.append(.record(["x": .num(pill.minX), "y": .num(pill.minY), "w": .num(pill.width), "h": .num(pill.height), "r": .num(pill.height / 2), "c": .string(color.withAlpha(0.2).hex)]))
            parts.append(.record(["s": what.spans, "x": .num(pill.minX + 3), "y": .num(pill.minY + 1), "f": .null]))
            hit(pill, "about")
        }
        let column = CGRect(x: bubble.maxX + 10, y: bubble.minY, width: 30, height: reportable ? 69 : 30), gray = palette["grayIcon"]
        func box(_ r: CGRect, _ radius: CGFloat, _ fill: String, image: String? = nil) {
            var fields: [String: Value] = ["x": .num(r.minX), "y": .num(r.minY), "w": .num(r.width), "h": .num(r.height), "r": .num(radius), "c": .string(fill)]
            if let image { fields["bi"] = .string(image); fields["bw"] = .num(r.width); fields["bh"] = .num(r.height); fields["bx"] = .num(0); fields["by"] = .num(0) }
            boxes.append(.record(LoomRecord(fields)))
        }
        box(column, 15, palette["background"].hex)
        box(CGRect(x: column.midX - 4.5, y: column.minY + 10.5, width: 9, height: 9), 0, "#00000000", image: "media:cards:close:\(gray.hex)")
        hit(CGRect(x: column.minX, y: column.minY, width: 30, height: 30), "hide")
        if reportable {
            box(CGRect(x: column.minX + 6, y: column.minY + 33, width: 18, height: 1), 0, gray.withAlpha(0.4).hex)
            for i in 0..<3 { box(CGRect(x: column.midX - 7 + CGFloat(i) * 5.5, y: column.minY + 49.5, width: 3, height: 3), 1.5, gray.hex) }
            hit(CGRect(x: column.minX, y: column.minY + 36, width: 30, height: 30), "more")
        }
        // The picture is a click on the media, the rest opens the advertisement too.
        if let picture, link?.bool("show_large_media") == true { hit(picture, "media") }
        hit(preview, "open")
    }
}

extension ChatPaneLibrary {
    /// The advertisement above a bot's chat: its fields and its height (ChatHeaderState.BotAdMessage).
    func adPanel() -> (record: Value, height: Double)? {
        guard panels.thread == nil, let ad = panels.ad?() else { return nil }
        let label = ad.recommended ? strings("ChatMessage.Recommended.Title", fallback: "Recommended") : strings("Chat.BotAd.Ad", fallback: "Ad")
        let words = ad.text?.string("text") ?? "", width = max(80, panels.width - (panels.topics == .strip ? 92 : 0) - 24 - 20 - 70)
        let font = LoomShapedFont.systemFont(ofSize: 13)
        // Lines by words, as the text wraps.
        var lines = 1, line = ""
        for piece in words.replacingOccurrences(of: "\n", with: " \n ").split(separator: " ", omittingEmptySubsequences: true) {
            if piece == "\n" { lines += 1; line = ""; continue }
            let longer = line.isEmpty ? String(piece) : line + " " + piece
            if Double(Self.width(longer, font)) > width, !line.isEmpty { lines += 1; line = String(piece) } else { line = longer }
        }
        let height = Double(50 + lines * 16 + 10)
        let picture = ad.picture.flatMap { ChatHistoryLibrary.previewPicture(TDObject("linkPreviewTypePhoto", ["photo": $0.fields])) }
        return (.record([
            "ad": .string(label), "adW": .double(Double(Self.width(label, Self.titleFont))), "what": .string(strings("Chat.Ad.WhatThis", fallback: "what's this?")),
            "title": .string(ad.title), "text": .string(words), "textW": .double(width), "h": .double(height),
            "image": .string(picture.flatMap { found in found.path.map { "avatar:photo:40:" + $0 } } ?? ""),
        ]), height)
    }
}
