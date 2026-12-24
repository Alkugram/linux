import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// A chat somebody pays to show in the search's results (`sponsoredChat`).
public struct SponsoredChat: Equatable {
    public var id: Int64, chatId: Int64
    public var sponsor: String, info: String

    init?(_ ad: TDObject) {
        guard let id = ad.int("unique_id"), let chat = ad.int("chat_id") else { return nil }
        (self.id, chatId) = (id, chat)
        (sponsor, info) = (ad.string("sponsor_info") ?? "", ad.string("additional_info") ?? "")
    }
}

/// An advertisement over a channel's video (`videoMessageAdvertisement`).
public struct VideoAd: Equatable {
    public var id: Int64
    public var title: String, text: String, url: String, sponsor: String, info: String
    public var shortest: Double, longest: Double
    /// The sponsor's picture, when it is on disk.
    public var picture: String?

    init?(_ ad: TDObject) {
        guard let id = ad.int("unique_id") else { return nil }
        self.id = id
        (title, text) = (ad.string("title") ?? "", ad.string("text") ?? "")
        let sponsor = ad.object("sponsor")
        (url, self.sponsor, info) = (sponsor?.string("url") ?? "", sponsor?.string("info") ?? "", ad.string("additional_info") ?? "")
        (shortest, longest) = (Double(ad.int("min_display_duration") ?? 15), Double(ad.int("max_display_duration") ?? 30))
    }
}

extension SponsoredMessages {
    /// What the search shows for a query (the Mac asks from four letters on).
    @MainActor
    public func chats(_ query: String) async -> [SponsoredChat] {
        guard isOn, !isHidden(), query.count >= 4 else { return [] }
        let answer = try? await account.client.request(TDObject("getSearchSponsoredChats", ["query": query]))
        return (answer?.objects("chats") ?? []).compactMap(SponsoredChat.init)
    }
    public func viewed(_ ad: SponsoredChat) { account.client.send(TDObject("viewSponsoredChat", ["sponsored_chat_unique_id": ad.id])) }
    public func opened(_ ad: SponsoredChat) { account.client.send(TDObject("openSponsoredChat", ["sponsored_chat_unique_id": ad.id])) }

    /// The menu of the "Ad" mark in the search (searchSponsoredMenu).
    public static func searchMenu() -> [MenuItem] {
        [MenuItem("about", "ChatMessage.Sponsored.About", "About This Ad"), MenuItem("report", "ChatMessage.Sponsored.Report", "Report Ad"),
         MenuItem("line", "", "", kind: .separator), MenuItem("hide", "Search.Ad.RemoveAd", "Remove Ad")]
    }

    /// The advertisements of a channel's video.
    @MainActor
    func video(_ message: Int64, in chat: Int64) async -> (ads: [VideoAd], start: Double, between: Double)? {
        guard isOn, !isHidden(), message > 0, ChatHistoryLibrary.isBroadcast(account.store.chats[chat]),
              let properties = try? await account.client.request(TDObject("getMessageProperties", ["chat_id": chat, "message_id": message])),
              properties.bool("can_get_video_advertisements"),
              let answer = try? await account.client.request(TDObject("getVideoMessageAdvertisements", ["chat_id": chat, "message_id": message])) else { return nil }
        var ads: [VideoAd] = []
        for object in answer.objects("advertisements") {
            guard var ad = VideoAd(object) else { continue }
            if let photo = await download(object.object("sponsor")?.object("photo")) {
                ad.picture = ChatHistoryLibrary.previewPicture(TDObject("linkPreviewTypePhoto", ["photo": photo.fields]))?.path
            }
            ads.append(ad)
        }
        return ads.isEmpty ? nil : (ads, Double(answer.int("start_delay") ?? 0), Double(answer.int("between_delay") ?? 0))
    }
    func viewed(_ ad: VideoAd) { account.client.send(TDObject("viewVideoMessageAdvertisement", ["advertisement_unique_id": ad.id])) }
    public func clicked(_ ad: VideoAd) { account.client.send(TDObject("clickVideoMessageAdvertisement", ["advertisement_unique_id": ad.id])) }
}

/// The advertisements over the video in the media viewer (SVideoController.runAdMessages, GalleryVideoLoomLibrary.setAd):
/// the first after its delay of playing, each for at least its shortest time (a countdown, then ✕) and at most its
/// longest, the next one some seconds later. The countdown stands still while the ad's menu is open.
public final class VideoAds {
    let ads: SponsoredMessages
    public var now: () -> Double = { Date().timeIntervalSince1970 }
    var later: (Double, @escaping () -> Void) -> Void = { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) }
    /// The panel's record changed.
    var onChange: (() -> Void)?
    public var onOpen: ((VideoAd) -> Void)?
    public var onMenu: (([MenuItem], VideoAd) -> Void)?
    public var onPremium: (() -> Void)?
    public var onAbout: (() -> Void)?
    public var onReport: ((VideoAd) -> Void)?
    public var onCopy: ((String) -> Void)?
    /// Asked while the countdown stands still: menus do not tell that they closed without a pick.
    public var isMenuOpen: (() -> Bool)?

    private var queue: [VideoAd] = []
    private var start = 0.0, between = 0.0
    private var started = false
    /// Changes with every video and every advertisement: what was waiting for the last one is dropped.
    private var turn = 0
    public private(set) var shown: VideoAd?
    private var deadline = 0.0, end = 0.0
    private var paused: Double?
    private let texts = HostTexts()

    public init(_ ads: SponsoredMessages) { self.ads = ads }

    /// Another video is in the viewer (nil: none).
    func opened(_ message: Int64?, in chat: Int64) {
        turn += 1
        (queue, started, shown, paused) = ([], false, nil, nil)
        guard let message else { return }
        let turn = turn
        Task { @MainActor [weak self] in
            guard let self, let found = await self.ads.video(message, in: chat), self.turn == turn else { return }
            (self.queue, self.start, self.between) = found
        }
    }

    /// The video plays at this second.
    func played(_ position: Double) {
        guard !started, !queue.isEmpty, position >= start else { return }
        started = true
        show()
    }

    private func show() {
        guard !ads.isHidden(), !queue.isEmpty else { return clear() }
        let ad = queue.removeFirst()
        turn += 1
        (shown, paused) = (ad, nil)
        deadline = now() + ad.shortest
        end = now() + max(ad.shortest, ad.longest)
        ads.viewed(ad)
        tick(turn)
        onChange?()
    }

    /// Runs the countdown and ends the advertisement.
    private func tick(_ turn: Int) {
        guard self.turn == turn, shown != nil else { return }
        if paused != nil, isMenuOpen?() == false { pause(false) }
        if paused == nil, now() >= end { return next() }
        onChange?()
        later(paused != nil ? 0.2 : min(0.5, max(0.05, end - now()))) { [weak self] in self?.tick(turn) }
    }

    /// Takes the advertisement away; the next one follows after the pause between them.
    public func next() {
        guard shown != nil else { return }
        clear()
        guard !queue.isEmpty else { return }
        let turn = turn
        later(between) { [weak self] in if let self, self.turn == turn { self.show() } }
    }
    private func clear() {
        turn += 1
        (shown, paused) = (nil, nil)
        onChange?()
    }
    /// No more of them: the user turned them off.
    public func stop() { queue = []; clear() }

    /// The advertisement's menu came up or went away.
    public func pause(_ on: Bool) {
        if on { if shown != nil, paused == nil { paused = now() } } else if let since = paused {
            deadline += now() - since; end += now() - since; paused = nil
        }
        onChange?()
    }

    func press(_ action: String, _ args: [Value]) {
        guard let ad = shown else { return }
        switch action {
        case "invokeAd": ads.clicked(ad); onOpen?(ad)
        case "nextAd": next()
        case "disableAds": if ads.hide() { stop() }
        case "showPremiumNoAds": onPremium?()
        case "showAdAbout": onAbout?()
        case "reportAd": onReport?(ad)
        case "copyAdInfo": onCopy?(args.first?.asString == "additional" ? ad.info : ad.sponsor)
        case "showAdMenu":
            // The document lists the items; the advertiser's two lines are a submenu there.
            let list = (args.count > 1 ? args[1].asList : nil) ?? []
            onMenu?(list.compactMap { value in
                guard case let .record(item) = value else { return nil }
                if item["separator"]?.isTruthy == true { return MenuItem("line", "", "", kind: .separator) }
                return MenuItem(item["id"]?.asString ?? "advertiser", "", item["title"]?.asString ?? "")
            }, ad)
        default: break
        }
    }

    /// The fields of `galleryVideo.state` about the advertisement, for a video this wide.
    func fields(width: Double) -> [String: Value] {
        guard let ad = shown else { return ["ad": .null, "adPausedAt": .null] }
        let room = max(1, (width < 300 ? 220 : min(max(0, width - 10), 510)) - 106), white = RGBA(1, 1, 1)
        func height(_ part: String, _ text: String, _ weight: LoomShapedFont.Weight, _ width: Double) -> Value {
            .num(text.isEmpty ? 0 : Double(texts.shape(part, [TextPiece(text, .systemFont(ofSize: 13, weight: weight), white)], maxWidth: CGFloat(width)).size.height))
        }
        return [
            "ad": .record(["authorId": .string("ad:" + (ad.picture ?? ad.title)), "title": .string(ad.title),
                           "runs": .list(ad.text.isEmpty ? [] : [.record(["attributes": .record(["text": .string(ad.text)]), "bold": .bool(false), "link": .bool(false)])]),
                           "sponsorInfo": ad.sponsor.isEmpty ? .null : .string(ad.sponsor), "additionalInfo": ad.info.isEmpty ? .null : .string(ad.info)]),
            "adTextHeights": .record(["title": height("title", ad.title, .medium, 10_000), "body": height("body", ad.text, .regular, room)]),
            "adDeadline": .num(deadline), "adPausedAt": paused.map { .num($0) } ?? .null, "adClock": .num(now()), "adMinDuration": .num(ad.shortest),
            "isPremium": .bool(ads.isPremium()),
        ]
    }
}
