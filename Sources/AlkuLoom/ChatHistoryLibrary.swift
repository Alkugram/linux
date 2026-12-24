import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import LoomLinux
import TDClient

/// Feeds Telegram for macOS's `chat.history.list.drawn.loom`: the `rows` state (keys and heights, oldest first) and
/// `chatHistoryDrawn.presentation(key, revision)`, the record each row draws. Geometry follows the Mac's
/// `ChatCompactRowGeometry` / `ChatRowGeometry`; text is laid out here (`HostTexts`) so bubbles fit it exactly.
public final class ChatHistoryLibrary {
    let account: Account
    var palette: Palette
    let avatars: Avatars
    let strings: Strings
    public let texts = HostTexts(movesDust: true)

    /// The history's width in points; rows are laid out for it.
    public var width: CGFloat = 600 {
        didSet { if width != oldValue { setNeedsUpdate() } }
    }
    /// What the strip with a forum's topics takes at the left (TopicStrip.swift): 80, or nothing. Incoming messages stand
    /// 89 further in (ChatCompactRowGeometry.monoforumLeadingInset), the user's own are 80 narrower, pills and cards move by 40.
    public var topicRoom: CGFloat = 0 {
        didSet { if topicRoom != oldValue { setNeedsUpdate() } }
    }
    /// The column of the senders' photos.
    var avatarRoom: CGFloat { topicRoom > 0 ? 36 + 89 : 36 }
    /// Where a row's text begins without bubbles; the strip moves both sides there.
    var listX: CGFloat { topicRoom > 0 ? 59 + 89 : 59 }
    var avatarX: Double { 13 + Double(avatarRoom) - 36 }
    public internal(set) var chatId: Int64?
    /// Receives the new `rows` list.
    public var onRows: ((Value) -> Void)?
    /// Room kept free under the last message, for the composer floating over the history.
    public var bottomInset: CGFloat = 64 {
        didSet { if bottomInset != oldValue { setNeedsUpdate() } }
    }
    /// Room above the first message, under the floating header.
    public var topInset: CGFloat = 62
    /// Off in the settings' previews (ChatPreviews).
    var showsDates = true
    /// Pixels per point of the bubble masks.
    public var scale = 2
    /// Off for invented data (`--demo`): nothing is asked of TDLib then.
    public var loadsFromServer = true
    /// Demo shots of files that are not here (`--media-states`): a file without a path is otherwise taken for one.
    public var showsWaitingFiles = false

    public internal(set) var presentations: [Int: Value] = [:]
    /// Each row's clickable places (links, the reply, the comments row, spoilers), in the row's coordinates.
    var hits: [Int: [HistoryHit]] = [:]
    /// The hits the row being built collected; `put` files them under its key.
    var pendingHits: [HistoryHit] = []
    /// Small photos the row being built adds to its chrome (the forward line's).
    var pendingFaces: [Value] = []
    /// What else the row's builder left for its chrome (SenderMarks.swift).
    var chromeExtras = ChromeExtras()
    public let admins = ChatAdmins()
    /// Clickable places of the file row being built, from its content's corner.
    var kindHits: [(rect: CGRect, target: String)] = []
    /// The albums drawn: each member's id with all of its album's.
    public internal(set) var albums: [Int64: [Int64]] = [:]
    /// The files of the drawn rows whose transfers show (HistoryFiles).
    var transferFiles: Set<Int64> = []
    /// A picture or a video in the drawn rows is being sent or fetched: its progress is part of its row.
    var hasMediaTransfers = false
    /// Called after the rows were laid out.
    public var onPublished: (() -> Void)?
    /// Advertisements among the shown posts, by the post each follows (Sponsored.swift); their rows; and a click on one.
    public var sponsored: ((_ chat: Int64, _ posts: [HistoryMessage], _ atEnd: Bool) -> [Int64: HistoryMessage])?
    public private(set) var adRows: [Int: Int64] = [:]
    public var onAd: ((_ what: String, _ chat: Int64, _ id: Int64, _ row: Int) -> Void)?
    public var serviceColors: (() -> (fill: RGBA, text: RGBA))?
    /// Whether the chat's background is one plain colour (`Wallpaper.isPlain`).
    public var isPlainWallpaper: (() -> Bool)?
    /// The Mac's `hasWallpaper`: what stands outside the bubbles is drawn for a picture or a pattern under it.
    var overWallpaper: Bool { palette.bubbled && isPlainWallpaper?() != true }
    /// The part of the chat's messages shown after a jump into the past (branch mac6-reading).
    public lazy var pager = HistoryPager(account: account)
    /// Messages ("chat:id") whose spoilers were clicked open.
    public var revealedSpoilers: Set<String> = []
    /// Long quotes that were clicked open, by "<chat>:<message>" (FoldingQuotes.swift).
    var openQuotes: [String: Set<Int>] = [:]
    /// Fact checks shown in full (FactCheck.swift).
    public var revealedFactChecks: Set<String> = []
    /// Poll options picked and not sent, votes on their way, and open explanations, by "<chat>:<message>" (HistoryPolls).
    var pollAnswers: [String: Set<Int>] = [:]
    var pollSending: Set<String> = []
    var pollSolutions: Set<String> = []
    /// The message rows by key, for the clicks.
    var rowMessages: [Int: Int64] = [:]
    var building: Int64?
    /// What draws the emoji behind replies (ReplyPattern.swift).
    public weak var customEmoji: CustomEmoji?
    var drawnMarks: Set<String> = []
    /// The texts that can be selected by row, those rows from top to bottom, and those of the row being built
    /// (TextSelection.swift).
    var selectables: [Int: [SelectableText]] = [:]
    var textRows: [Int] = []
    var pendingTexts: [SelectableText] = []
    /// The dates shown as "in 5 minutes", and what is written now (DateEntities.swift).
    var relativeDates: [Int: String] = [:]
    /// The message built now when it has the share button (ShareButton.swift).
    var shareMessage: HistoryMessage?
    /// Winning dice whose confetti was started.
    var celebrated: Set<String> = []
    /// A channel post's comments shown instead of a chat (ChatHistoryInteract.swift).
    public internal(set) var thread: HistoryThread?
    /// Bots' widgets (Widgets/); nil: they are shown as text.
    public var widgets: BotWidgets?
    /// The text of voice messages (Transcription/).
    public var transcriptions: Transcriptions?
    var keys: [String: Int] = [:]
    var nextKey = 1
    /// What the row with a key was called: messages are "m<id>".
    func names(of key: Int) -> [String] { keys.filter { $0.value == key }.map(\.key) }
    func wasDeletedHere(_ chat: Int64, _ id: Int64) -> Bool { account.history.wasDeletedHere(chat, id) }
    /// What the published rows are (HistoryMotion).
    var rowKinds: [Int: HistoryRowKind] = [:]
    var revision = 0
    var scheduled = false
    /// The shown chat's incoming messages leave room for their senders' photos.
    var avatarsShown = false
    /// Recent Actions, while the thread shows them.
    public var log: ChatEventLog?

    // Telegram for macOS: TGFont .text 13 for bodies and names, .small 11 for times.
    // The texts follow Settings ▸ Appearance ▸ Text Size.
    var bodyFont: LoomShapedFont { ChatFont.body }
    let nameFont = LoomShapedFont.systemFont(ofSize: 13, weight: .medium)
    let timeFont = LoomShapedFont.systemFont(ofSize: 11)
    var historyFont: LoomShapedFont { ChatFont.history }
    /// EditHistoryMessageAttribute.maxStoredVersions on the Mac.
    static let maxEditVersions = 10
    var serviceFont: LoomShapedFont { ChatFont.service }

    public init(account: Account, palette: Palette, avatars: Avatars, strings: Strings) {
        self.account = account
        self.palette = palette
        self.avatars = avatars
        self.strings = strings
    }

    public func install(into libraries: LoomLibraries) {
        libraries.implement("chatHistoryDrawn.presentation") { [weak self] args in
            guard let self, let key = args.first?.asDouble else { return .null }
            return self.presentations[Int(key)] ?? .null
        }
    }

    /// Shows a chat: publishes what is known and loads its latest messages (read-only).
    /// Told the chat about to be shown.
    public var onShow: ((Int64) -> Void)?
    /// Changes a message before it is drawn (its translation: ChatTranslation.swift).
    public var display: ((HistoryMessage) -> HistoryMessage)?
    /// Whether a message's summary is asked for or shown (MessageSummaries.swift).
    public var summarized: ((HistoryMessage) -> Summarized?)?

    public func show(_ chatId: Int64) {
        let known = chatId == self.chatId
        self.chatId = chatId
        onShow?(chatId)
        if Self.isGroup(account.store.chats[chatId]) { admins.load(chatId, account) { [weak self] in self?.setNeedsUpdate() } }
        thread = nil
        pager.opened(chatId)
        opening += 1
        let turn = opening
        waits = loadsFromServer && !known // the open chat again: its rows stay
        publish()
        guard loadsFromServer else { return }
        Task { @MainActor in
            let lowest = await account.loadHistory(chatId)
            if turn == opening { waits = false }
            if let lowest { pager.loadedNewest(chatId, lowest: lowest) }
            setNeedsUpdate()
        }
        // Without a connection what is known is better than nothing.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.openingPatience) { [weak self] in
            guard let self, turn == self.opening, self.waits else { return }
            self.waits = false
            self.setNeedsUpdate()
        }
    }

    /// The chat just opened is still loading: until a screenful is known it stays empty rather than show its last message
    /// alone (the chat list brings that one) and grow upwards.
    private(set) var waits = false
    private var opening = 0
    static let screenful = 20
    static let openingPatience = 5.0

    /// No chat is open: its rows go.
    public func close() {
        chatId = nil
        thread = nil
        publish()
    }

    public func setNeedsUpdate() {
        if ResizePass.takes(self, { [weak self] in self?.scheduled = false; self?.publish() }) { return }
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.scheduled else { return }
            self.scheduled = false
            self.publish()
        }
    }

    // MARK: - Rows

    func key(_ name: String) -> Int {
        if let key = keys[name] { return key }
        // A message the server has taken has another id, but it is the row it was.
        if name.hasPrefix("m"), let id = Int64(name.dropFirst()), let old = account.history.sentAs[id], let key = keys["m\(old)"] { keys[name] = key; return key }
        let key = nextKey
        nextKey += 1
        keys[name] = key
        return key
    }

    func publish() {
        revision += 1
        presentations.removeAll(keepingCapacity: true)
        hits.removeAll(keepingCapacity: true)
        rowKinds.removeAll(keepingCapacity: true)
        rowMessages.removeAll(keepingCapacity: true)
        selectables.removeAll(keepingCapacity: true)
        textRows.removeAll(keepingCapacity: true)
        pendingTexts = []
        transferFiles.removeAll(keepingCapacity: true)
        hasMediaTransfers = false
        pendingHits = []
        var rows: [Value] = []
        guard let chatId else { onRows?(.list([])); return }
        let chat = account.store.chats[chatId]
        let isGroup = Self.isGroup(chat)
        let isChannel = Self.isBroadcast(chat)
        // Posts of a broadcast channel are drawn incoming even when TDLib calls them outgoing (a channel you own);
        // messages kept from before `is_channel_post` was stored learn it from the chat.
        var shown = account.history.messages(chatId)
        if let thread, thread.scheduled { shown = account.scheduled.items(chatId, in: thread.scheduledTopic).map(\.message) }
        else if thread?.log == true { shown = log?.messages ?? [] }
        else if let thread, thread.chatId == chatId { shown = shown.filter { thread.ids.contains($0.id) } }
        else if let range = pager.range(chatId) { shown = shown.filter { range.contains($0.id) } }
        if waits, thread == nil, shown.count < Self.screenful { shown = [] }
        let saved = isSaved(chatId)
        if saved, let me = account.store.myId { shown = shown.map { $0.inSaved(accountId: me) } }
        if let display { shown = shown.map(display) }
        // Without bubbles (Settings ▸ Appearance) every message stands on the left with its author.
        let listed = !palette.bubbled
        let messages = isChannel || listed ? shown.map { message -> HistoryMessage in
            var post = message
            if isChannel { post.channelPost = true }
            if listed { post.listed = true }
            return post
        } : shown
        // Group messages carry their sender's photo, and so do the posts of a channel that shows its authors' profiles
        // (ChatCompactChrome.historyLayout); other channels show none. In Saved Messages what others wrote stands on
        // the left under its author (savedLayout).
        let showsAvatars = ((isGroup || (isChannel && showsProfiles(chat)) || saved) && !AlkuGramSwitch.hideGroupAvatars.isOn) || listed
        avatarsShown = showsAvatars
        avatarCounts.removeAll(keepingCapacity: true)
        let calendar = Calendar.current
        if topInset > 0 {
            rows.append(.record(["k": .num(Double(key("top"))), "h": .num(Double(topInset)), "r": .num(Double(revision)), "spacer": .bool(true)]))
        }
        let unreadAt = thread == nil ? firstUnread(messages, chat: chat) : firstUnreadInThread(messages)
        let groups = HistoryMessage.grouped(messages)
        adRows.removeAll(keepingCapacity: true)
        let ads = thread == nil && isChannel ? sponsored?(chatId, groups.compactMap(\.last), pager.range(chatId)?.upper == nil) ?? [:] : [:]
        func placeAd(after post: HistoryMessage?) {
            guard let post, let ad = ads[post.id] else { return }
            let k = key("ad\(ad.id)")
            building = nil
            shareMessage = nil
            let (height, record) = adRow(ad, showsAvatar: showsAvatars)
            put(k, record)
            adRows[k] = ad.id
            rows.append(row(k, height))
        }
        albums.removeAll(keepingCapacity: true)
        for (index, group) in groups.enumerated() {
            let message = group[0]
            defer { appendMarkup(message, to: &rows) } // a bot's buttons, under the message's last row (HistoryMarkup.swift)
            let previous = index > 0 ? groups[index - 1].last : nil
            let next = index + 1 < groups.count ? groups[index + 1].first : nil
            placeAd(after: previous)
            if index > 0 { appendDiscussionStart(after: groups[index - 1], isLast: false, to: &rows) }
            if group.count > 1 { for member in group { albums[member.id] = group.map(\.id) } }
            // (Recent Actions' "nothing here" has no date.)
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(message.date)))
            if showsDates, message.date > 0 || (thread?.log != true && !TDRooms.contains(message.chatId)), previous.map({ calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval($0.date))) != day }) ?? true {
                let k = key("d\(Int(day.timeIntervalSince1970))")
                let (height, record) = dateRow(day, key: k)
                presentations[k] = record
                hits[k] = pendingHits
                pendingHits = []
                rowKinds[k] = .init(kind: .date)
                rows.append(row(k, height))
            }
            if group.contains(where: { $0.id == unreadAt }) {
                let (uh, ur) = unreadRow()
                presentations[key("unread")] = ur
                rows.append(row(key("unread"), uh))
            }
            appendSuggestionTerms(message, to: &rows) // a suggested post's terms (SuggestedPostRows.swift)
            let k = key("m\(message.id)")
            building = message.id
            shareMessage = hasSideButton(message) ? message : nil
            var height: CGFloat, record: Value
            if message.contentType == "messageUpgradedGift", let content = message.content, let card = giftRow(message, content) {
                (height, record) = card
            } else if message.isService {
                (height, record) = serviceRow(message, key: k)
            } else {
                let firstInSeries = previous.map { !merges($0, message, unreadAt: unreadAt) } ?? true
                let lastInSeries = next.map { !merges(message, $0, unreadAt: unreadAt) } ?? true
                let tailless = !lastInSeries || listed
                // Beside the last bubble of a series; without bubbles beside its first line.
                let avatarHere = showsAvatars && (listed ? firstInSeries : lastInSeries) && message.isIncoming
                // A channel post's comments row: in the caption's bubble, else a bubble of its own joined under the media.
                let comments = message.isIncoming ? group.lazy.compactMap(self.comments).first : nil
                let neighbors = BubbleNeighbors.make(mergedAbove: !firstInSeries, mergedBelow: tailless)
                if let picture = picture(group, inGroup: showsAvatars, comments: comments != nil) {
                    // A photo, a video, a GIF or an album of them, with its forward line, caption, reactions and comments.
                    (height, record) = pictureRow(group, picture, neighbors: neighbors, showsAvatar: avatarHere,
                                                  inGroup: showsAvatars, showsName: listed && firstInSeries, comments: comments)
                } else if let media = mediaRow(message, MediaRowContext(showsAvatar: avatarHere,
                                                                        showsName: (isGroup || listed) && firstInSeries, group: showsAvatars,
                                                                        neighbors: neighbors, album: group)) {
                    (height, record) = media
                    // Reactions to a sticker or a card stand under it (files have them in the bubble).
                    if message.albumKind == nil, !Self.fileTypes.contains(message.contentType), !Self.hasOwnReactions(message), !message.reactions.isEmpty {
                        reactionsBelow(message, &height, &record)
                    }
                    if let comments { addComments(message, comments, &height, &record) }
                } else if message.contentType == "messageText", !message.hasFormatting, LocalSettings.shared.bool("general.bigEmoji"), Self.isBigEmoji(message.text) {
                    (height, record) = emojiRow(message, showsAvatar: avatarHere, group: showsAvatars, showsName: listed && firstInSeries)
                    if !message.reactions.isEmpty { reactionsBelow(message, &height, &record) }
                } else {
                    // A channel that shows its authors' profiles (TDLib's sender is then the admin) names them above the
                    // text, as a group names its members (ChatCompactChrome.hasProfiles).
                    let named = isGroup || saved || listed || (isChannel && message.senderUserId != nil)
                    var shown = message
                    if let text = Self.unsupportedText(message, strings) { shown.text = text }
                    (height, record) = bubbleRow(shown, group: showsAvatars, showsName: named && firstInSeries, showsAvatar: avatarHere,
                                                 neighbors: neighbors)
                }
            }
            put(k, record)
            rowKinds[k] = .init(kind: message.isService ? .service : .message, outgoing: message.isOutgoing && !isChannel)
            rows.append(row(k, height))
        }
        placeAd(after: groups.last?.last)
        if let last = groups.last { appendDiscussionStart(after: last, isLast: true, to: &rows) }
        if bottomInset > 0 {
            rows.append(.record(["k": .num(Double(key("bottom"))), "h": .num(Double(bottomInset)), "r": .num(Double(revision)), "spacer": .bool(true)]))
        }
        onRows?(.list(rows))
        onPublished?()
    }

    /// Under the message a thread is about (a post's copy): "Discussion started", or that nobody wrote yet (the Mac's commentsHeader).
    private func appendDiscussionStart(after group: [HistoryMessage], isLast: Bool, to rows: inout [Value]) {
        guard let thread, case .thread = thread.topic, group.contains(where: { thread.rootIds.contains($0.id) }) else { return }
        let text = isLast ? strings("Chat.CommentsHeader.Empty", fallback: "No comments here yet...")
            : strings("Chat.CommentsHeader.Full", fallback: "Discussion started")
        let k = key("discussion")
        building = nil
        shareMessage = nil
        let (height, record) = pill(text, id: isLast ? "discussion0" : "discussion1", top: 4, rowHeight: 30, key: k, kind: "discussion")
        presentations[k] = record
        hits[k] = pendingHits
        pendingHits = []
        rowKinds[k] = .init(kind: .service)
        rows.append(row(k, height))
    }

    /// The bubble width in a media row's record.
    static func rowWidth(_ record: Value) -> CGFloat {
        guard case let .record(fields) = record, let w = fields["w"]?.asDouble else { return 0 }
        return CGFloat(w)
    }

    func row(_ k: Int, _ height: CGFloat) -> Value {
        .record(["k": .num(Double(k)), "h": .num(Double(max(1, ceil(height)))), "r": .num(Double(revision)), "ins": .num(0), "upd": .null])
    }

    /// A broadcast channel (not a supergroup): its posts are always incoming.
    static func isBroadcast(_ chat: ChatSummary?) -> Bool {
        guard let type = chat?.raw.object("type") else { return false }
        return type.type == "chatTypeSupergroup" && type.bool("is_channel")
    }

    /// A channel whose posts carry their authors' names and photos (`messagesShouldHaveProfiles`).
    func showsProfiles(_ chat: ChatSummary?) -> Bool {
        guard let id = chat?.raw.object("type")?.int("supergroup_id") else { return false }
        return account.store.supergroups[id]?.bool("show_message_sender") == true
    }

    static func isGroup(_ chat: ChatSummary?) -> Bool {
        guard let type = chat?.raw.object("type") else { return false }
        if type.type == "chatTypeBasicGroup" { return true }
        return type.type == "chatTypeSupergroup" && !type.bool("is_channel")
    }

    // MARK: - Bubbles

    struct RightFrames {
        var width: CGFloat = 0
        var date: CGRect = .zero
        var state: CGRect?
        var read: CGRect?
    }

    /// `ChatCompactRowGeometry.rightFrames`: a bubble's time, then for outgoing messages the checks; in a list the checks come first.
    /// `lead`: room before the time for a channel post's views and signature.
    func rightFrames(dateWidth: CGFloat, dateHeight: CGFloat, incoming: Bool, state: Bool, read: Bool, lead: CGFloat = 0, listed: Bool = false) -> RightFrames {
        func focus(_ w: CGFloat, _ h: CGFloat, x: CGFloat) -> CGRect { CGRect(x: x, y: floor((16 - h) / 2), width: w, height: h) }
        var frames = RightFrames(), x = lead
        func date() {
            frames.date = focus(dateWidth, dateHeight, x: x + 2)
            x = frames.date.maxX
        }
        if !listed { date() }
        if !incoming, state {
            frames.state = focus(12, 12, x: x + 2)
            x += 14
            if read {
                frames.read = focus(12, 12, x: x - 8)
                x += 4
            } else {
                x += 4
            }
        }
        if listed { date() }
        frames.width = x + 1
        return frames
    }

    func bubbleRow(_ message: HistoryMessage, group: Bool, showsName: Bool, showsAvatar: Bool, neighbors: BubbleNeighbors) -> (CGFloat, Value) {
        let incoming = message.isIncoming
        let rowWidth = width, listed = message.listed == true, inner: CGFloat = 28
        let avatarInset: CGFloat = group && incoming ? avatarRoom : 0
        let leftInset: CGFloat = listed ? listX : 13 + avatarInset
        let topOffset: CGFloat = listed ? 6 : 10
        let sponsored = message.isSponsored
        let stamp = bubbleStamp(message), comments = self.comments(message)
        let right = sponsored ? RightFrames(width: 0) : stamp.right
        let fullWidth = listed ? min(800, rowWidth) - leftInset - right.width - 44
            : min(rowWidth - avatarInset - (incoming ? 0 : topicRoom) - 13 - inner - 36 - 20 - (shareMessage != nil ? Self.shareRoom : 0), 450)
        let hasPreview = message.contentType == "messageText" && message.content?.object("link_preview") != nil
        let blockWidth = max(40, hasPreview && !listed ? min(fullWidth, 340) : fullWidth)

        // The text; a link preview 7 under it, or over it (ChatCompactRowGeometry: webpage, webpageAbove).
        var body = messageBody(message, incoming: incoming, maxWidth: blockWidth)
        let preview = linkPreview(message, incoming: incoming, maxWidth: blockWidth)
        if sponsored || (preview != nil && message.text.isEmpty) { body = HostTexts.Shaped(spans: .list([]), size: .zero, lastLine: 0, lines: 0) }
        let above = preview != nil && !sponsored && message.content?.object("link_preview")?.bool("show_above_text") == true
        var content = body.size
        if let preview {
            content.width = max(content.width, preview.size.width)
            content.height += preview.size.height + (sponsored ? 3 : 7)
        }
        let textTop = above ? preview!.size.height + 6 : 0
        let previewTop = above ? 1 : content.height - (preview?.size.height ?? 0)
        let factCheck = factCheck(message, incoming: incoming, width: max(content.width, 220), maxWidth: blockWidth)

        var parts: [Value] = []
        let header = rowHeader(message, showsName: showsName, media: false, mergedAbove: neighbors.mergedAbove, maxWidth: listed ? blockWidth - right.width : blockWidth)
        let reply = replyBlock(message, incoming: incoming, maxWidth: listed ? blockWidth : max(200, blockWidth - inner))
        let chips = reactionChips(message, incoming: incoming, maxWidth: listed ? max(content.width, blockWidth) : blockWidth)

        // Whether the time stands beside the last line or under it.
        var lastLine: (width: CGFloat, single: Bool)?
        if let chips { lastLine = (chips.lastLine, chips.oneLine) }
        else if preview != nil, !above { lastLine = nil }
        else if let factCheck { lastLine = (factCheck.size.width, false) }
        else if !MessageText.endsRightToLeft(message.text) { lastLine = (body.lastLine, body.single) }
        let titleWidth = max(header?.forwardWidth ?? 0, (header?.nameWidth ?? 0) - 8, listed ? 0 : min(200, reply?.width ?? 0))
        let dated = right.width + 10
        var additional: CGFloat?
        if let lastLine {
            if lastLine.single {
                if leftInset + lastLine.width + dated > blockWidth { additional = 16 }
            } else if max(content.width, titleWidth, chips?.width ?? 0) < lastLine.width + dated {
                additional = 16
            }
        } else {
            additional = 16
        }
        if sponsored || listed { additional = nil }
        if additional != nil, content.width < right.width { content.width = right.width }

        var bubbleWidth = content.width
        if additional == nil, right.width > 0, let lastLine, lastLine.single { bubbleWidth = max(bubbleWidth, lastLine.width + dated) }
        bubbleWidth = max(bubbleWidth, header?.width ?? 0, chips?.width ?? 0, factCheck?.size.width ?? 0, listed ? 0 : reply?.width ?? 0, 8) + inner
        bubbleWidth = max(bubbleWidth, comments?.width ?? 0, markupWidth(message, text: body.size.width, block: blockWidth))
        var headerHeight = header?.height ?? 0
        if listed, header?.name != nil { headerHeight += 2 }
        let contentTop = topOffset + headerHeight + (reply != nil ? Reply.contentInset : 0) + (above ? 2 : 0)
        let factCheckTop = content.height + FactCheckBlock.inset
        let reactionsTop = content.height + (factCheck.map { $0.size.height + FactCheckBlock.inset } ?? 0) + 7
        var height = contentTop + (chips.map { reactionsTop + $0.height } ?? (reactionsTop - 7)) + topOffset + (additional ?? 0)
        height = max(16 + 8, height)
        let commentsHeight: CGFloat = comments != nil ? Self.commentsHeight : 0
        height += commentsHeight

        let bubble = CGRect(x: incoming ? leftInset : rowWidth - bubbleWidth - 13, y: 2, width: bubbleWidth, height: height - 4)
        let contentX = listed ? leftInset : bubble.minX + 11 + (incoming ? 6 : 0)
        let stampX = listed ? rowWidth - right.width - 12 : bubble.maxX - right.width - 11 - (incoming ? 0 : 6)
        let stampY = listed ? topOffset : bubble.maxY - 16 - 6 - commentsHeight
        var marks: [Value] = []
        if !sponsored {
            let placed = placeStamp(stamp, CGPoint(x: stampX, y: stampY), state: false)
            parts += placed.parts.dropFirst() // (the time has a field of its own)
            marks = placed.marks
        }

        if let header { parts += placeHeader(header, message, x: contentX, top: topOffset, right: listed ? nil : bubble.maxX - 11) }
        var boxes: [Value] = []
        let replyRecord = reply.map {
            placeReply($0, message, CGRect(x: contentX, y: Reply.top(headerHeight: headerHeight) - (listed ? 4 : 0), width: listed ? max($0.width, content.width) : bubbleWidth - inner, height: Reply.height))
        }
        if let preview { preview.draw(x: contentX, y: contentTop + previewTop, boxes: &boxes, parts: &parts) }
        if sponsored, let preview {
            let origin = CGPoint(x: contentX, y: contentTop + previewTop)
            drawAdChrome(message, preview: CGRect(origin: origin, size: preview.size), picture: preview.image?.frame.offsetBy(dx: origin.x, dy: origin.y),
                         bubble: bubble, color: preview.color, boxes: &boxes, parts: &parts)
        }
        // What a click does here (ChatHistoryInteract.swift): the text's links and spoilers, the reply, the preview,
        // the comments row.
        pendingHits += body.links.map {
            HistoryHit(rect: $0.rect.offsetBy(dx: contentX, dy: contentTop + textTop),
                       target: Self.textTarget($0.target, message))
        }
        if !sponsored {
            selectable(body, of: message, at: CGPoint(x: contentX, y: contentTop + textTop))
        }
        if !sponsored, let preview, let url = message.content?.object("link_preview")?.string("url"), !url.isEmpty {
            pendingHits.append(HistoryHit(rect: CGRect(x: contentX, y: contentTop + previewTop, width: preview.size.width, height: preview.size.height),
                                          target: "url:" + url))
            if preview.video != nil, let picture = preview.image?.frame {
                pendingHits.insert(HistoryHit(rect: picture.offsetBy(dx: contentX, dy: contentTop + previewTop), target: "video:\(message.chatId):\(message.id)"), at: 0)
            }
            if let action = preview.actionFrame, preview.action?.icon != nil {
                pendingHits.insert(HistoryHit(rect: action.offsetBy(dx: contentX, dy: contentTop + previewTop), target: "instant:\(message.chatId):\(message.id)"), at: 0)
            }
        }
        if comments != nil {
            pendingHits.append(HistoryHit(rect: CGRect(x: bubble.minX, y: bubble.maxY - Self.commentsHeight, width: bubble.width, height: Self.commentsHeight),
                                          target: "comments:\(message.id)"))
        }

        var record: [String: Value] = [
            "x": .num(bubble.minX), "y": .num(bubble.minY), "w": .num(bubble.width), "h": .num(bubble.height),
            "reactions": .list(chips.map { $0.records(x: contentX, y: contentTop + reactionsTop) } ?? []),
            "list": .bool(listed), "direct": .bool(true), "hosted": .bool(false),
            "fill": .string(incoming ? "bubble:incoming" : "bubble:outgoing"), "fm": .string("stretch"),
            "mask": .string(BubbleMask.name(incoming: incoming, neighbors: neighbors)),
            "slice": .string(BubbleMask.slice(incoming: incoming)), "assetScale": .num(Double(scale)),
            "boxes": .list(boxes),
            "text": body.spans, "tx": .num(contentX), "ty": .num(contentTop + textTop), "tf": shimmer(message),
            "time": sponsored ? .list([]) : stamp.time.spans, "dx": .num(stampX + right.date.minX), "dy": .num(stampY + right.date.minY),
            "parts": .list(parts),
            "dim": .bool(message.isDimmed),
        ]
        if let replyRecord { record["reply"] = replyRecord }
        if let state = right.state {
            record["state"] = .string(message.delivery == .pending ? "icon.bubbleSending" : "icon.bubbleSent")
            record["sx"] = .num(stampX + state.minX); record["sy"] = .num(stampY + state.minY)
            record["sw"] = .num(state.width); record["sh"] = .num(state.height)
        }
        if !marks.isEmpty { record["marks"] = .list(marks) }
        if let readFrame = right.read {
            record["read"] = .string("icon.bubbleRead")
            record["rx"] = .num(stampX + readFrame.minX); record["ry"] = .num(stampY + readFrame.minY)
            record["rw"] = .num(readFrame.width); record["rh"] = .num(readFrame.height)
        }
        var chrome: [String: Value] = ["sx": .num(0)]
        var faces: [Value] = []
        if showsAvatar {
            faces.append(avatarFace(message, y: listed ? 6 : ceil(height) - 36))
        }
        if let comments {
            let drawn = commentsChrome(comments, bubble: bubble, incoming: incoming)
            faces += drawn.avatars
            chrome["boxes"] = .list(drawn.boxes)
            chrome["marks"] = .list(drawn.marks)
            chrome["cm"] = drawn.counter
            if !drawn.dots.isEmpty { chrome["dots"] = .list(drawn.dots) }
        }
        if !faces.isEmpty { chrome["av"] = .list(faces) }
        if let factCheck {
            chrome["fc"] = placeFactCheck(factCheck, message, CGPoint(x: contentX, y: contentTop + factCheckTop))
        }
        if chrome.count > 1 { record["chrome"] = .record(chrome) }
        return (height, .record(record))
    }

    // MARK: - Replies

    var replyRequested: Set<String> = []

    /// The text cut to one line no wider than `width`, with an ellipsis.
    static func oneLine(_ text: String, _ font: LoomShapedFont, _ width: CGFloat) -> String {
        let line = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? text
        if ChatPaneLibrary.width(line, font) <= width { return line }
        var chars = Array(line)
        while !chars.isEmpty, ChatPaneLibrary.width(String(chars) + "…", font) > width { chars.removeLast(max(1, chars.count / 8)) }
        return String(chars) + "…"
    }

    static func pretty(_ n: Int) -> String { Numbers.short(n) }

    // MARK: - Photos

    var photoPaths: [Int64: String] = [:]
    var photoRequested: Set<Int64> = []
    private var asked: Set<Int64> = []
    /// Stories shown in messages ("poster:id"): asked for, and gone (MediaContent).
    var storiesAsked: Set<String> = []
    var storiesGone: Set<String> = []
    /// Dice and effects that came while the app was looking (isFresh).
    var fresh: Set<String> = []
    public weak var effects: MessageEffects?
    /// The gifts' pictures (StarsLibrary); without it their emoji stand in.
    public weak var gifts: StarsLibrary?
    /// The "Instant View" button of a link preview (InstantView+Host.swift).
    public var onInstantView: ((TDObject) -> Void)?
    var photoImages: [String: LoomCGImage] = [:]

    /// Whether Lockdown Mode keeps a photo that is not here yet back until a click.
    func waits(_ message: HistoryMessage, _ photo: HistoryMessage.Photo) -> Bool {
        photo.path == nil && photoPaths[photo.fileId] == nil && !asked.contains(photo.fileId) && !Lockdown.loadsAlone(message, photo: true, account.store)
    }

    func photoPath(_ photo: HistoryMessage.Photo) -> String? {
        if let path = photo.path ?? photoPaths[photo.fileId] { return path }
        guard asked.contains(photo.fileId) || AutoDownload.allows(.photo, size: photo.size, in: openChat) else { return nil }
        return photoPath(fileId: photo.fileId, local: photo.path)
    }

    /// Files whose download the user asked for with a click, whatever the automatic download rules say.
    var openChat: ChatSummary? { chatId.flatMap { account.store.chats[$0] } }

    /// Whether the automatic download rules keep a photo back until a click.
    func isHeld(_ photo: HistoryMessage.Photo) -> Bool {
        photo.path == nil && photoPaths[photo.fileId] == nil && !photoRequested.contains(photo.fileId) && loadsFromServer
    }

    /// A click on a photo that waits for one (AutoDownload keeps it back): starts its download. False when it is here or on its way.
    public func loadHeldPhoto(_ messageId: Int64) -> Bool {
        guard loadsFromServer, let chatId, let photo = account.history.messages(chatId).first(where: { $0.id == messageId })?.photo,
              photo.path == nil, photoPaths[photo.fileId] == nil, !photoRequested.contains(photo.fileId) else { return false }
        asked.insert(photo.fileId)
        setNeedsUpdate()
        return true
    }

    /// A picture's local path, downloading it first (then publishing again) when TDLib has not got it yet.
    func photoPath(fileId: Int64, local: String?) -> String? {
        if let path = local ?? photoPaths[fileId] { return path }
        guard loadsFromServer, photoRequested.insert(fileId).inserted else { return nil }
        // Downloading a photo is a read; it does not mark the message seen.
        account.client.send(TDObject("downloadFile", ["file_id": fileId, "priority": 2, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
            guard let self, let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path") else { return }
            self.photoPaths[fileId] = path
            self.setNeedsUpdate()
        }
        return nil
    }

    // MARK: - Big emoji

    /// bigEmojiMessage: a text of emoji only (spaces and line breaks aside; ZWJ, variation selectors, skin tones,
    /// keycaps and tags join them).
    static func isBigEmoji(_ text: String) -> Bool {
        var content = false
        let scalars = Array(text.unicodeScalars)
        for (i, scalar) in scalars.enumerated() {
            if scalar == " " || scalar == "\n" { continue }
            content = true
            let p = scalar.properties
            if p.isEmojiPresentation || p.isEmojiModifier || scalar.value == 0x200D || scalar.value == 0xFE0F || scalar.value == 0x20E3
                || (0xE0020...0xE007F).contains(scalar.value) { continue }
            // Text-default emoji (©, ❤, digits…) count when a variation selector or keycap follows.
            if p.isEmoji, i + 1 < scalars.count, scalars[i + 1].value == 0xFE0F || scalars[i + 1].value == 0x20E3 { continue }
            if p.isEmoji, scalar.value > 0xFF { continue }
            return false
        }
        return content
    }

    /// ChatCompactStickerItem in .bigEmoji: the text without a bubble in 13 × max(2, 9 − characters) points, the time
    /// in a pill under its right edge (the sticker stamp).
    func emojiRow(_ message: HistoryMessage, showsAvatar: Bool, group: Bool, showsName: Bool = false) -> (CGFloat, Value) {
        let incoming = message.isIncoming
        let avatarInset: CGFloat = group && incoming ? avatarRoom : 0
        let font = LoomShapedFont.systemFont(ofSize: CGFloat(ChatFont.size) * CGFloat(max(2, 9 - message.text.count)))
        let available = max(40, width - avatarInset - 13 * 2 - 60)
        let body = texts.shape("be\(message.chatId):\(message.id)", MessageText(palette: palette, incoming: incoming, font: font, copyLabel: "")
            .pieces(message.text, entities: MessageText.customEmoji(message)), maxWidth: available)
        let head = listHead(message, showsName: showsName)
        let ex = head?.origin.x ?? (incoming ? Self.freeInset + avatarInset : width - Self.freeInset - body.size.width), ey = head?.origin.y ?? 2
        selectable(body, of: message, at: CGPoint(x: ex, y: ey))
        let time = texts.shape("bt\(message.chatId):\(message.id)", [TextPiece(stampText(message), timeFont, serviceText)], maxWidth: 1000)
        // Under the emoji, 1 in from their right edge, either side.
        let stamp = freePill(message, time, right: ex + body.size.width - 1, y: ey + body.size.height, hit: head == nil)
        var record: [String: Value] = [
            "sticker": .bool(true), "sx": .num(0), "ax": .num(0),
            "body": body.spans, "bx": .num(ex), "by": .num(ey),
            "pill": stamp.pill,
            "dim": .bool(message.isDimmed),
        ]
        if showsAvatar {
            record["chrome"] = visualAvatar(message, bottom: stamp.frame.maxY)
        }
        return freeRow(message, head, content: CGRect(x: ex, y: ey, width: body.size.width, height: body.size.height), (stamp.frame.maxY + 2, .record(record)))
    }

    func photoImage(_ name: String) -> LoomCGImage? {
        if let image = photoImages[name] { return image }
        let parts = name.split(separator: ":", maxSplits: 2)
        if parts.count == 3, parts[2] == "demo" {
            // Demo mode's invented photo: an opaque sunset gradient, 320×240; another tint for each of DemoContent's.
            let w = 320, h = 240
            let tint = Int64(parts[1]).map { $0 > 50_000 ? Double($0 % 5) * 0.2 : 0 } ?? 0
            var pixels = [UInt8](repeating: 255, count: w * h * 4)
            for y in 0..<h {
                for x in 0..<w {
                    let t = Double(y) / Double(h), u = Double(x) / Double(w)
                    let i = (y * w + x) * 4
                    pixels[i] = UInt8((120 + 100 * (1 - t)) * (1 - tint * 0.6)) // b
                    pixels[i + 1] = UInt8(90 + 80 * t * (1 - u * 0.5)) // g
                    pixels[i + 2] = UInt8((80 + 170 * t) * (0.4 + 0.6 * (1 - tint))) // r
                }
            }
            let image = LoomCGImage.bgra(pixels, width: w, height: h)
            photoImages[name] = image
            return image
        }
        guard parts.count == 3, let data = FileManager.default.contents(atPath: String(parts[2])),
              let decoded = ImageCodec.decode([UInt8](data)),
              let image = LoomCGImage.bgra(decoded.bgra, width: decoded.width, height: decoded.height) else { return nil }
        if photoImages.count > 64 { photoImages.removeAll() }
        photoImages[name] = image
        return image
    }

    /// The bubble's fill: the palette's incoming colour, or the outgoing gradient drawn into the rounded box.
    func bubbleBox(_ bubble: CGRect, incoming: Bool) -> Value {
        var box: [String: Value] = [
            "x": .num(bubble.minX), "y": .num(bubble.minY), "w": .num(bubble.width), "h": .num(bubble.height),
            "r": .num(Self.bubbleRadius),
        ]
        if incoming {
            box["c"] = .string(palette["bubbleBackground_incoming"].hex)
        } else {
            let stops = palette.outgoingBubble
            box["c"] = .string(stops[0].hex)
            if stops.count > 1 {
                box["bi"] = .string("bubble:outgoing")
                box["bw"] = .num(bubble.width); box["bh"] = .num(bubble.height)
                box["bx"] = .num(0); box["by"] = .num(0)
            }
        }
        return .record(box)
    }

    static let bubbleRadius: CGFloat = 15

    var gradientImage: LoomCGImage?

    /// Images named `bubble:…`: the outgoing gradient, a 1×64 strip the box stretches over the bubble.
    var maskImages: [String: LoomCGImage] = [:]
    var incomingFill: LoomCGImage?
    /// The senders whose avatars show, with the unread counts of their private chats (AlkuGramChats.swift).
    var avatarCounts: [Int64: Int] = [:]

    public func image(_ name: String) -> LoomCGImage? {
        if name.hasPrefix("photo:") { return photoImage(name) }
        if name.hasPrefix("media:") { return mediaImage(name) }
        if name.hasPrefix("bubble:mask:") {
            if let image = maskImages[name] { return image }
            let parts = name.split(separator: ":")
            guard parts.count == 4, let neighbors = BubbleNeighbors(rawValue: String(parts[3])) else { return nil }
            let (pixels, w, h) = BubbleMask.pixels(incoming: parts[2] == "i", neighbors: neighbors, scale: scale)
            let image = LoomCGImage.bgra(pixels, width: w, height: h)
            maskImages[name] = image
            return image
        }
        if name == "bubble:incoming" {
            if let incomingFill { return incomingFill }
            let c = palette["bubbleBackground_incoming"]
            func byte(_ v: Double) -> UInt8 { UInt8(max(0, min(255, (v * c.a * 255).rounded()))) }
            incomingFill = LoomCGImage.bgra([byte(c.b), byte(c.g), byte(c.r), UInt8((c.a * 255).rounded())], width: 1, height: 1)
            return incomingFill
        }
        guard name == "bubble:outgoing" else { return nil }
        if let gradientImage { return gradientImage }
        let stops = palette.outgoingBubble
        let height = 64
        var pixels = [UInt8](repeating: 0, count: height * 4)
        for y in 0..<height {
            let t = Double(y) / Double(height - 1) * Double(stops.count - 1)
            let i = min(Int(t), stops.count - 1), j = min(i + 1, stops.count - 1), f = t - Double(i)
            let a = stops[i], b = stops[j]
            let alpha = a.a + (b.a - a.a) * f
            func channel(_ x: Double, _ y: Double) -> UInt8 { UInt8(max(0, min(255, ((x + (y - x) * f) * alpha * 255).rounded()))) }
            pixels[y * 4] = channel(a.b, b.b)
            pixels[y * 4 + 1] = channel(a.g, b.g)
            pixels[y * 4 + 2] = channel(a.r, b.r)
            pixels[y * 4 + 3] = UInt8((alpha * 255).rounded())
        }
        gradientImage = LoomCGImage.bgra(pixels, width: 1, height: height)
        return gradientImage
    }

    /// The Mac's bubble time: the system's 12 or 24 hours, with seconds when AlkuGram shows them (TimeFormat).
    static func time(_ date: Int) -> String {
        // A message scheduled for "when online" has no time, nor a quick reply.
        date == ScheduledMessages.Item.online || date == 0 ? "" : TimeFormat.messageTime(date)
    }

    // MARK: - Service rows

    /// The pill colours `presentation.chatServiceItemColor` / `chatServiceItemTextColor` give over a plain background.
    /// Derived from the wallpaper (`Wallpaper.serviceColors`).
    var serviceFill: RGBA { palette.bubbled ? serviceColors?().fill ?? RGBA(0, 0, 0, 0.3) : .clear }
    var serviceText: RGBA { palette.bubbled ? serviceColors?().text ?? RGBA(1, 1, 1) : palette["grayText"] }

    func pill(_ text: String, id: String, top: CGFloat, rowHeight: CGFloat, key: Int, kind: String) -> (CGFloat, Value) {
        pill([TextPiece(text, serviceFont, serviceText)], id: id, top: top, rowHeight: rowHeight, key: key, kind: kind)
    }

    func pill(_ pieces: [TextPiece], id: String, top: CGFloat, rowHeight: CGFloat, key: Int, kind: String) -> (CGFloat, Value) {
        let shaped = texts.shape(id, pieces, maxWidth: max(60, min(width - 80 - topicRoom, 400)), centered: true)
        let pillWidth = shaped.size.width + 16
        let pillHeight = shaped.size.height + 6
        let x = floor((width - pillWidth) / 2) + topicRoom / 2
        let height = max(rowHeight, top + pillHeight + 4)
        let layers: [Value] = [
            .record(["t": .string("fill"), "k": .string("fill"), "x": .num(x), "y": .num(top), "w": .num(pillWidth), "h": .num(pillHeight),
                     "c": .string(serviceFill.hex), "r": .num(shaped.single ? pillHeight / 2 : 12)]),
            .record(["t": .string("text"), "k": .string("text"), "s": shaped.spans, "x": .num(x + 8), "y": .num(top + 3)]),
        ]
        for link in shaped.links { pendingHits.append(HistoryHit(rect: link.rect.offsetBy(dx: x + 8, dy: top + 3), target: link.target)) }
        return (height, .record(["svc": .bool(true), "kind": .string(kind), "layers": .list(layers)]))
    }

    /// chatHistoryDateTitle: "Today", else the day and month in the language's order (chatDateFormat), and the year
    /// when it is not this one.
    /// The scheduled messages' date headers (ChatDateStickItem).
    func scheduledTitle(_ day: Date, now: Date = Date()) -> String {
        if day.timeIntervalSince1970 > TimeInterval(ScheduledMessages.Item.online) - 2 * 86400 { return strings("Chat.Date.ScheduledUntilOnline", fallback: "Scheduled until online") }
        if Calendar.current.isDate(day, inSameDayAs: now) { return strings("Chat.Date.ScheduledForToday", fallback: "Scheduled for today") }
        return strings.filled("Chat.Date.ScheduledFor", [dayTitle(day, now: now)], fallback: "Scheduled for %@")
    }

    func dayTitle(_ day: Date, now: Date = Date()) -> String {
        if Calendar.current.isDate(day, inSameDayAs: now) { return strings("Date.Today", fallback: "Today") }
        let withYear = !Calendar.current.isDate(day, equalTo: now, toGranularity: .year)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: strings.language)
        formatter.dateFormat = Self.dayFormat(language: strings.language, withYear: withYear)
        return formatter.string(from: day)
    }

    static func dayFormat(language: String, withYear: Bool) -> String {
        let fixed = withYear ? "dd MMMM yyyy" : "dd MMMM"
        guard language != "en", let localized = DateFormatter.dateFormat(fromTemplate: withYear ? "dMMMMyyyy" : "dMMMM", options: 0, locale: Locale(identifier: language)) else { return fixed }
        // The language's own order only when it puts the month first.
        let fields = localized.split(separator: "'", omittingEmptySubsequences: false).enumerated().filter { $0.offset % 2 == 0 }.map(\.element).joined()
        guard let day = fields.firstIndex(of: "d"), let month = fields.firstIndex(of: "M"), month < day else { return fixed }
        return localized
    }

    func dateRow(_ day: Date, key: Int) -> (CGFloat, Value) {
        let seconds = Int(day.timeIntervalSince1970)
        // A click opens the calendar on that day.
        let link = thread?.scheduled == true || thread?.log == true ? nil : "calendar:\(seconds)"
        return pill([TextPiece(thread?.scheduled == true ? scheduledTitle(day) : dayTitle(day), serviceFont, serviceText, link: link)], id: "d\(seconds)", top: 4, rowHeight: 30, key: key, kind: "date")
    }

    func serviceWords(_ message: HistoryMessage) -> [ServiceText.Piece] {
        // The names may have become known after the message came: the words are made anew.
        var words = [ServiceText.Piece(message.text)]
        if let content = message.content,
           let pieces = ServiceText.pieces(TDObject("message", ["chat_id": message.chatId, "is_outgoing": message.isOutgoing, "content": content.fields,
                                                                "sender_id": (message.senderId < 0 ? ["@type": "messageSenderChat", "chat_id": message.senderId]
                                                                                                   : ["@type": "messageSenderUser", "user_id": message.senderId]) as [String: Any]])), !pieces.isEmpty {
            words = pieces
        }
        if thread?.log == true, let told = log?.words[message.id] { words = told }
        return words
    }
}
