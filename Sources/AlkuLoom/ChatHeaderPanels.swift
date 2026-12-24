import AlkuCore
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// What the chat header shows beside and under the title pill, as Telegram for macOS's ChatHeaderController: the
/// pinned message (beside the title when the header is wide enough, ChatHeaderInlineLayout.pinnedFrame, else in the
/// glass panel stack under it) and the video chat bar (chat.header.part.panels.loom HeaderGroupCall). Read-only:
/// `getChatPinnedMessage`, `getChatMessageCount` (pinned), `getGroupCall`, and `openChat` for the online count.
public final class ChatHeaderPanels {
    /// The newest pinned message and how many there are.
    public var pinned: TDObject?
    public var pinnedCount = 0
    /// The chat's video chat (`groupCall`), when `video_chat.group_call_id` is not 0.
    public var call: TDObject?
    /// The header's width (the chat pane's).
    public var width: Double = 600
    var generation = 0
    var openedChat: Int64?
    /// Join requests dismissed with ✕, by chat: the waiting users then (the bar shows again when others ask).
    public var dismissedRequests: [Int64: Set<Int64>] = [:]
    /// A channel post's comments shown in the history: the header's title and status then, and the back button.
    public var thread: (title: String, status: String)?
    /// The back button stands left of the title: out of a thread, or to the list in one column. A topic picked in the strip
    /// or the tabs is left by picking another.
    public var showsBack: Bool { thread != nil && !(threadIsTopic && topics != .none) || backToList }
    var threadIsTopic = false
    var callTicks = false
    /// Messages are being selected: the buttons make way for the one that ends it.
    public var isSelecting = false
    public var onDone: (() -> Void)?
    /// Where the open forum's topics are shown inside the chat (TopicStrip.swift), and the tabs' record.
    public var topics = TopicsPlace.none
    public var topicTabs: (() -> Value)?
    public var onTopic: ((_ action: String, _ value: String) -> Void)?
    /// A closed topic's bar, and "Remove Fee" for who pays to write here.
    public var onRestartTopic: (() -> Void)?
    public var onRemoveFee: ((ChatPaneLibrary.FeeBar) -> Void)?
    /// Called for the back button (leave the thread) and a click on the join requests bar.
    public var onBack: (() -> Void)?
    /// The window has one column: the back button leads from the chat to the list.
    public var backToList = false
    public var onRequests: (() -> Void)?
    /// Which pinned message is shown, from the newest (0), and the pinned messages' list: its button's words while the
    /// history shows it (PinnedMessages.swift).
    public var pinnedIndex = 0
    /// The pinned message that was shown before, while it slides away.
    final class LeavingPin {
        let message: TDObject, header: String, up: Bool
        init(message: TDObject, header: String, up: Bool) { (self.message, self.header, self.up) = (message, header, up) }
    }
    var pinnedLeaving: LeavingPin?
    public var pinnedList: String?
    /// The panel ("open", "icon", "menu") and the list's button.
    public var onPinned: ((String) -> Void)?
    public var onPinnedList: (() -> Void)?
    /// Loads the shown chat's pinned messages.
    public var loadPinned: (() -> Void)?
    /// The translate bar was clicked, or (true) its ⋯.
    public var onTranslate: ((Bool) -> Void)?
    /// The translate bar's words ("Translate to English") when the open chat has the bar (ChatTranslation.swift).
    public var translate: (() -> String?)?
    /// The location the user shares in this chat (LiveLocation+Host.swift), and its controls: "open", "stop", "resume".
    public struct Live: Equatable {
        public var title: String, status: String, stop: String
        /// Shown while the moves are not sent.
        public var resume: String?
        public init(title: String, status: String, stop: String, resume: String?) { self.title = title; self.status = status; self.stop = stop; self.resume = resume }
    }
    public var live: ((Int64) -> Live?)?
    public var onLive: ((_ what: String, _ chat: Int64) -> Void)?
    /// The advertisement above a bot's chat (Sponsored.swift), and a click on it: "ad", "adDismiss" or "adMenu".
    public var ad: (() -> SponsoredAd?)?
    public var onAd: ((String) -> Void)?
    /// A button of the stranger's bar: "add", "block", "blockBot", "report", "unarchive", "share", "dismiss".
    public var onBar: ((_ button: String, _ chatId: Int64) -> Void)?
    /// The bar of the business bot: "botManage", "botToggle" or "botMenu".
    public var onBot: ((String) -> Void)?
    /// The name of the pinned message's 30-point picture, if it has one (PinnedMessages.swift).
    public var thumbnail: ((TDObject) -> String?)?
    /// Demo mode's pinned message, pinned count and video chat for a chat (there is no server to ask).
    public var demo: ((Int64) -> (pinned: TDObject?, count: Int, call: TDObject?))?

    public init() {}

    /// ChatHeaderBubblesView's metrics: bubbles 40 high, 12 from the top and the sides, 10 apart.
    static let side = 12.0, top = 12.0, bubble = 40.0, spacing = 10.0, bar = 62.0

    struct Layout: Equatable {
        var titleWidth: Double
        /// The panel that stands beside the title in one row, if any: "pinned", "actions", "translate", "search" or "restart".
        var inline: String?
        var pinnedX: Double
        var pinnedWidth: Double
        /// The panel stack under the bar, top to bottom: 40 points each, 36 for the join requests and other one-line
        /// bars (ChatHeaderState.height).
        var slots: [String]
        /// The title pill's left edge: after the back button in a thread.
        var titleX: Double = side
        /// The advertisement's height, by the lines of its text.
        var adHeight = 40.0
        /// The stack's place: right of the topics' strip when there is one.
        var stackX = side
        var stackWidth = 0.0
        /// Under the search field of Saved Messages stand its tags (ChatHeaderState.primaryHeight: 35 more).
        var searchHasTags = false
        var pinnedInline: Bool { inline == "pinned" }
        func height(_ slot: String) -> Double { slot == "ad" ? adHeight : slot == "search" && searchHasTags ? 75 : ["requests", "actions", "translate", "restart"].contains(slot) ? 36 : 40 }
        var slotTops: [Double] {
            var y = 0.0
            return slots.map { slot in defer { y += height(slot) }; return y }
        }
        var stackHeight: Double { slots.reduce(0) { $0 + height($1) } }
        /// How wide a panel is drawn, in the stack or beside the title.
        func width(_ slot: String) -> Double { inline == slot ? pinnedWidth : stackWidth }
    }

    /// The one panel of the chat's own state (ChatHeaderState.main), in the Mac's order of importance.
    enum Main: String {
        case none = "", fee, restart, requests, actions, pinned, search
    }

    /// The bar's layout for `width`: the cluster of `clusterCount` buttons on the right, the pinned message beside the
    /// title when `available ≥ 260 + 10 + 280` (its title then no wider than `titleContent`), the title filling the
    /// rest when there are panels, else as wide as its text (ChatHeaderBubblesView.updateLayout, `compactTitle`).
    /// The header shows one state of the chat (ChatControllerView.updateHeader): the join requests come before a
    /// stranger's bar, that before the pinned message, and the search takes the place of them, with the pinned message
    /// beside the title if it fits there. What may stand beside the title: the pinned message or `inlineActions` (the bar
    /// that offers one's number), else the translate bar; a search or a closed topic's bar only when it is all there is
    /// (ChatHeaderState.canDisplayInline). `back`: a 40-point back button left of the title (a thread). `strip`: the
    /// topics' strip takes 80 points at the left under the title.
    static func layout(width: Double, clusterCount: Int, titleContent: Double, hasPinned: Bool, hasCall: Bool,
                       hasRequests: Bool = false, hasActions: Bool = false, inlineActions: Bool = false, back: Bool = false, hasSearch: Bool = false,
                       searchHasTags: Bool = false, hasTranslate: Bool = false, hasLive: Bool = false, hasBot: Bool = false, adHeight: Double? = nil,
                       hasFee: Bool = false, hasRestart: Bool = false, hasTabs: Bool = false, strip: Bool = false) -> Layout {
        let own: Main = hasFee ? .fee : hasRestart ? .restart : hasRequests ? .requests : hasActions ? .actions : hasPinned ? .pinned : .none
        let main: Main = hasSearch && own != .fee ? .search : own
        let hasTranslate = hasTranslate && main != .search
        let clusterWidth = Double(clusterCount) * bubble + (clusterCount > 1 ? 8 : 0)
        let right = width - side - clusterWidth - (clusterCount > 0 ? spacing : 0)
        let left = side + (back ? bubble + spacing : 0)
        let available = max(0, right - left)
        var inline: String?, inlineWidth = 0.0
        let wanted = main == .pinned || main == .search && own == .pinned ? "pinned" : main == .actions && inlineActions ? "actions" : hasTranslate ? "translate" : nil
        var slots: [String] = []
        if hasTabs { slots.append("tabs") }
        if hasCall { slots.append("groupcall") }
        if hasLive { slots.append("live") }
        let alone = slots.isEmpty && !hasTranslate && !hasBot && adHeight == nil
        if let wanted {
            if available >= 260 + spacing + 280 {
                inline = wanted
                inlineWidth = available - spacing - min(available - spacing - 280, titleContent)
            }
        } else if alone, main == .restart || main == .search && !searchHasTags {
            let room = available - spacing - min(260, max(220, titleContent + 4))
            if room >= 320 { inline = main.rawValue; inlineWidth = room }
        }
        if main != .none, inline != main.rawValue { slots.append(main.rawValue) }
        if hasTranslate, inline != "translate" { slots.append("translate") }
        // An advertisement takes the business bot's place.
        if adHeight != nil { slots.append("ad") } else if hasBot { slots.append("bot") }
        let x = inline == nil ? 0 : right - inlineWidth
        let maxTitle = max(0, (inline != nil ? x - spacing : right) - left)
        let titleWidth = slots.isEmpty && inline == nil ? min(maxTitle, titleContent) : maxTitle
        let stackX = side + (strip ? 80 : 0) + (strip ? side : 0)
        return Layout(titleWidth: titleWidth, inline: inline, pinnedX: x, pinnedWidth: inlineWidth, slots: slots, titleX: left, adHeight: adHeight ?? 40,
                      stackX: stackX, stackWidth: max(0, width - stackX - side), searchHasTags: searchHasTags)
    }
}

/// What became of a chat's video chat (ChatControllerView.updateHeader, ChatHeaderBubblesView's call button).
enum HeaderCall: Equatable {
    case none
    /// Nobody is in it: only a button beside the search.
    case button
    /// Somebody is, or it is planned for later: the bar with its Join.
    case bar
}

extension ChatPaneLibrary {
    var headerCall: HeaderCall {
        guard let chatId, panels.thread == nil, room == nil, let chat = account.store.videoChats[chatId], (chat.int("group_call_id") ?? 0) != 0, panels.call?.bool("is_joined") != true else { return .none }
        // Until the call itself is known the chat tells whether somebody is in it.
        let count = panels.call?.int("participant_count") ?? (chat.bool("has_participants") ? 1 : 0)
        return count > 0 || (panels.call?.int("scheduled_start_date") ?? 0) > 0 ? .bar : .button
    }

    /// Whether a private chat's header offers to call.
    func canCall(_ chat: ChatSummary) -> Bool {
        guard chat.id != account.store.myId, room == nil, let user = chat.userId else { return false }
        return account.store.users[user]?.type != "userTypeBot"
    }

    /// The buttons at the header's right, left to right (ChatHeaderBarModel.Button); while messages are selected only
    /// the one that ends it.
    func headerCluster(_ chat: ChatSummary) -> [String] {
        if panels.isSelecting { return ["done"] }
        if room != nil { return ["more"] }
        var names: [String] = []
        if canCall(chat) { names.append("call") } else if headerCall == .button { names.append("voice") }
        if forumButton?(chat.id) != nil { names.append("forum") }
        return names + ["search", "more"]
    }

    /// The header's height under the bar: the panel stack.
    public var panelsHeight: CGFloat { CGFloat(panelLayout()?.stackHeight ?? 0) }

    /// Where the tags stand under the search field (ChatSearchController: 12 from the sides, 35 down), in the header's view.
    public var searchTagsFrame: CGRect? {
        guard let layout = panelLayout(), layout.searchHasTags, let index = layout.slots.firstIndex(of: "search") else { return nil }
        return CGRect(x: layout.stackX + 12, y: 62 + layout.slotTops[index] + 35, width: max(0, layout.stackWidth - 24), height: 40)
    }

    /// The header view's height: the bar, the panels and the search's list under them.
    public var headerViewHeight: CGFloat { 62 + panelsHeight + CGFloat(findListHeight) }

    func panelLayout() -> ChatHeaderPanels.Layout? {
        guard let chatId, let chat = account.store.chats[chatId] else { return nil }
        let inThread = panels.thread != nil, actions = inThread ? nil : actionBar
        return ChatHeaderPanels.layout(width: panels.width, clusterCount: headerCluster(chat).count, titleContent: titleContentWidth(chat),
                                       hasPinned: panels.pinned != nil && !inThread, hasCall: headerCall == .bar,
                                       hasRequests: !inThread && pendingRequests != nil, hasActions: actions != nil, inlineActions: actions?.buttons.first?.id == "share",
                                       back: panels.showsBack, hasSearch: search != nil, searchHasTags: chatId == account.store.myId,
                                       hasTranslate: !inThread && panels.translate?() != nil, hasLive: !inThread && panels.live?(chatId) != nil, hasBot: search == nil && botBar != nil,
                                       adHeight: search == nil ? adPanel()?.height : nil, hasFee: feeBar != nil, hasRestart: canRestartTopic,
                                       hasTabs: panels.topics == .tabs, strip: panels.topics == .strip)
    }

    /// ChatHeaderBubblesView.centerContentWidth: padding 4, avatar 32, spacing 8, the wider text line (at least 160),
    /// right padding 14.
    /// Beside the title: SCAM or FAKE, the check, the emoji status or the Premium star. A topic's own title has none.
    func titleMark(_ chat: ChatSummary) -> (name: String, width: Int) {
        let marks = PeerMarks(alku: chat.id, account.store)
        return panels.thread != nil || room != nil || marks.any.isEmpty ? ("", 0) : (marks.any, marks.width)
    }

    /// ChatHeaderBubblesView.positionTitleText in 40 points, on whole pixels: the title is 15 high (TextViewLayout's
    /// floor(ascent + descent) of 13 points), the second line starts 1 below it and takes 14.
    static func titleTop(lines: Int, scale: CGFloat) -> Double {
        Double(floor((40 - (lines == 2 ? 15 + 14 : 15)) / 2 * scale) / scale)
    }

    func titleContentWidth(_ chat: ChatSummary) -> Double {
        if let thread = panels.thread {
            return Double(ceil(4 + 32 + 8 + max(Self.width(thread.title, Self.titleFont), Self.width(thread.status, Self.statusFont), 160) + 14))
        }
        let isSelf = chat.id == account.store.myId
        let title = isSelf ? strings("Peer.SavedMessages") : chat.title
        let status = isSelf ? "" : self.status(chat).0
        let activity = isSelf ? nil : self.activity?(chat)
        let activityWidth = activity.map { Self.width($0.text, Self.activityFont) + ActivityGeometry.size($0.animation).width } ?? 0
        let textWidth = max(Self.width(title, Self.titleFont) + (titleMark(chat).width > 0 ? CGFloat(titleMark(chat).width + 4) : 0) + (chat.type == "chatTypeSecret" ? 14 : 0), Self.width(status, Self.statusFont), activityWidth, 160)
        return Double(ceil(4 + 32 + 8 + textWidth + 14))
    }

    /// The header record's panel fields: "bar" (title width, inline pinned frame), "pinned", "call" and "slots".
    func panelFields() -> [String: Value] {
        guard let layout = panelLayout() else { return [:] }
        var fields: [String: Value] = [
            "pw": .double(layout.titleWidth),
            "px": .double(layout.titleX),
            "ty": .double(Self.titleTop(lines: 2, scale: avatars.scale)), "tyAlone": .double(Self.titleTop(lines: 1, scale: avatars.scale)),
            "slots": .list(layout.slots.map { .string($0) }),
            "slotTops": .list(layout.slotTops.map { .double($0) }),
            "stackH": .double(layout.stackHeight),
            "stackX": .double(layout.stackX), "stackW": .double(layout.stackWidth),
            "inline": layout.inline.map { .record(["kind": .string($0), "x": .double(layout.pinnedX), "w": .double(layout.pinnedWidth)]) } ?? .null,
            "back": .bool(panels.showsBack),
            "cluster": .list((chatId.flatMap { account.store.chats[$0] }.map(headerCluster) ?? []).map { .string($0) }),
            "forum": .string(chatId.flatMap { forumButton?($0) }.map { $0 ? "icon.forumToggleOpen" : "icon.forumToggle" } ?? ""),
        ]
        if let thread = panels.thread {
            fields["title"] = .string(thread.title)
            fields["status"] = .string(thread.status)
            fields["online"] = .bool(false)
            if case .topic(let shown)? = place, let topic = chatId.flatMap({ account.topics.topic($0, shown) }) {
                if topic.peer == .none { fields["topicIcon"] = .string("chatlist-topic:0" + TopicIcons.spec(topic)) }
                else { fields["avatar"] = .string(avatars.name(for: topic, account.store, size: 36)) }
            }
        }
        func shows(_ slot: String) -> Bool { layout.inline == slot || layout.slots.contains(slot) }
        if shows("translate"), let title = panels.translate?() { fields["translate"] = .record(["title": .string(title)]) }
        if layout.slots.contains("live"), let live = chatId.flatMap({ panels.live?($0) }) {
            fields["live"] = .record(["title": .string(live.title), "status": .string(live.status), "stop": .string(live.stop), "resume": live.resume.map { .string($0) } ?? .null])
        }
        if layout.slots.contains("bot"), let bar = botBar { fields["bot"] = record(bar) }
        if layout.slots.contains("ad"), let ad = adPanel() { fields["ad"] = ad.record }
        if shows("actions"), let bar = actionBar { fields["actions"] = bar.record }
        if shows("tabs") { fields["tabs"] = panels.topicTabs?() ?? .null }
        if shows("restart") { fields["restart"] = .string(strings("ChatHeader.RestartTopic", fallback: "Restart Topic")) }
        if shows("fee"), let fee = feeBar { fields["fee"] = .record(["text": .string(fee.text), "remove": .string(strings("Chat.Header.RemoveFee", fallback: "Remove Fee"))]) }
        if let requests = pendingRequests {
            let title = strings.plural("Chat.Header.RequestToJoin", requests.total, separated: true)
            let ids = Array(requests.users.prefix(3))
            fields["requests"] = .record([
                "title": .string(title), "tw": .double(Double(Self.width(title, Self.titleFont))), "count": .int(ids.count),
                // headerPendingData: 30-point avatars 27 apart, the first on top.
                "avatars": .list(ids.enumerated().reversed().map { i, id in
                    .record(["image": .string(avatars.name(forUser: account.store.users[id], id: id, size: 30)), "x": .double(Double(i) * 27), "k": .int(Int(id))])
                }),
            ])
        }
        if let message = panels.pinned, panels.thread == nil, shows("pinned") {
            let count = panels.pinnedCount
            fields["pinned"] = .record([
                "inline": .bool(layout.pinnedInline), "x": .double(layout.pinnedX), "w": .double(layout.pinnedWidth),
                "header": .string(pinnedHeader(count, panels.pinnedIndex)),
                "lines": .list((panels.pinnedLeaving.map { [pinnedLine($0.message, header: $0.header, leaving: $0.up)] } ?? [])
                    + [pinnedLine(message, header: pinnedHeader(count, panels.pinnedIndex), leaving: nil)]),
                "count": .int(count),
                "icon": .string(count > 1 ? "icon.chatHeaderPinnedList" : "icon.chatHeaderDismiss"),
                // One bar, or a dash for each message, the newest at the bottom, the shown one lit.
                "dashes": .list(dashes(count, panels.pinnedIndex)),
            ])
        }
        if headerCall == .bar {
            let count = Int(panels.call?.int("participant_count") ?? 0)
            let start = count == 0 ? panels.call?.int("scheduled_start_date").flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil } : nil
            let title = panels.call?.bool("is_rtmp_stream") == true ? strings("Chat.GroupCall.Live.Title") : strings(start == nil ? "Chat.GroupCall.Title" : "Chat.GroupCall.Scheduled.Title")
            let members = start.map { strings.filled("Chat.GroupCall.Scheduled.Status", [callStart($0)], fallback: "Starts %@") } ?? (count == 0 ? strings("Chat.GroupCall.Members_ZeroValueHolder") : strings.plural("Chat.GroupCall.Members", count, separated: true))
            let join = strings("Chat.GroupCall.Join"), timer = start.map { callTimer($0.timeIntervalSinceNow) } ?? ""
            if start != nil { tickCall() }
            let speakers = (panels.call?.objects("recent_speakers") ?? []).prefix(3).compactMap { speaker -> String? in
                guard let sender = speaker.object("participant_id") else { return nil }
                if let user = sender.int("user_id") { return avatars.name(forUser: account.store.users[user], id: user, size: 30) }
                if let chat = sender.int("chat_id").flatMap({ account.store.chats[$0] }) { return avatars.name(for: chat, size: 30) }
                return nil
            }
            // groupCallAvatars: 30-point avatars 24 apart, the group centred.
            let n = speakers.count
            let groupWidth = Double(n * 30 - max(0, n - 1) * 3)
            let stackWidth = layout.stackWidth
            let x0 = n == 3 ? ((stackWidth - 85) / 2).rounded() : floor((stackWidth - groupWidth) / 2)
            let joinWidth = Double(Self.width(join, Self.joinFont)) + 14
            fields["call"] = .record([
                "title": .string(title), "members": .string(members), "timer": .string(timer), "timerW": .double(ceil(Double(Self.width(timer, Self.joinFont)) * 1.1) + 14), "join": .string(join), "joinW": .double(joinWidth), "joinY": .double(Double(floor(8.5 * avatars.scale) / avatars.scale)),
                "avatars": .list(speakers.enumerated().map { i, name in .record(["image": .string(name), "x": .double(x0 + Double(n - 1 - i) * 24 + 4), "k": .int(i)]) }),
                "avatarsShown": .bool(stackWidth >= 300),
            ])
        }
        return fields
    }

    static let joinFont = LoomShapedFont.systemFont(ofSize: 13, weight: .medium)

    /// ChatPinnedLoomView.header: the newest is "Pinned message", the other of two "Previous message", else its number.
    private func pinnedLine(_ message: TDObject, header: String, leaving: Bool?) -> Value {
        .record([
            "k": .string(String(message.int("id") ?? 0)), "header": .string(header), "leaving": leaving.map(Value.bool) ?? .null,
            "entering": .bool(leaving == nil && panels.pinnedLeaving != nil),
            "text": .list(CustomEmoji.previewSpans(MessagePreview.text(message).replacingOccurrences(of: "\n", with: " "), message)),
            "thumb": .string(panels.thumbnail?(message) ?? ""), "round": .bool(message.object("content")?.type == "messageVideoNote"),
        ])
    }

    func pinnedHeader(_ count: Int, _ index: Int) -> String {
        if index == 0 { return strings("Chat.Header.PinnedMessage") }
        if count == 2 { return strings("Chat.Header.PinnedPrevious", fallback: "Previous message") }
        return strings("Chat.Header.PinnedMessage_Numer", fallback: "Pinned message #%d").replacingFirst("%d", with: String(count - index))
    }

    func dashes(_ count: Int, _ index: Int = 0) -> [Value] {
        Self.dashes(count, index).map { .record(["k": .int($0.index), "y": .double($0.y), "h": .double($0.height), "on": .bool($0.index == index)]) }
    }

    /// ChatPinnedParticlesLayout and PinnedParticles: up to three dashes fill the 30 points; more are 12 high and slide
    /// so that the shown one is in the middle, except at the ends. Only those that can be seen, `y` from the top.
    static func dashes(_ count: Int, _ index: Int) -> [(index: Int, y: Double, height: Double)] {
        let count = max(1, count), gap = 2.0, room = 30.0
        let h = count <= 3 ? floor((room - Double(count - 1) * gap) / Double(count)) : 12
        let list = h * Double(count) + Double(count - 1) * gap
        let own = Double(index) * (h + gap)
        let slide = count > 3 ? min(max(0, own + h - room + (room - h) / 2), list - room) : 0
        return (0..<count).map { ($0, room + slide - Double($0) * (h + gap) - h, h) }.filter { $0.1 < room && $0.1 + h > 0 }
    }

    /// Loads the pinned message, the video chat and (with `openChat`) the online count for the chat just shown.
    func loadPanels() {
        panels.generation += 1
        let generation = panels.generation
        panels.pinned = nil
        panels.pinnedCount = 0
        panels.pinnedIndex = 0
        panels.pinnedLeaving = nil
        panels.call = nil
        // Another chat: out of the thread (history.show leaves it too).
        panels.thread = nil
        guard loadsFromServer else {
            if let chatId, let data = panels.demo?(chatId) { (panels.pinned, panels.pinnedCount, panels.call) = data }
            panels.loadPinned?()
            return
        }
        // openChat tells the server the user is looking at the chat (it marks nothing read; viewMessages would).
        // Headless shots set `marksChatsOpen` false so checks on a real account leave no trace.
        if marksChatsOpen, let old = panels.openedChat, old != chatId { account.client.send(TDObject("closeChat", ["chat_id": old])) }
        panels.openedChat = chatId
        guard let chatId else { return }
        if marksChatsOpen { account.client.send(TDObject("openChat", ["chat_id": chatId])) }
        // A big group's online count comes with its full info (channelFull.online_count); smaller ones count the
        // members TDLib loads on openChat.
        if let type = account.store.chats[chatId]?.raw.object("type"), type.type == "chatTypeSupergroup", type.bool("is_channel") != true {
            account.client.send(TDObject("getSupergroupFullInfo", ["supergroup_id": type.int("supergroup_id") ?? 0]))
        }
        panels.loadPinned?()
        loadCall()
    }

    /// The video chat's participants and recent speakers (`getGroupCall`), after `updateChatVideoChat` too.
    public func loadCall() {
        guard loadsFromServer, let chatId, let id = account.store.videoChats[chatId]?.int("group_call_id"), id != 0 else {
            if loadsFromServer { panels.call = nil }
            return
        }
        let generation = panels.generation
        Task { @MainActor [weak self] in
            guard let self else { return }
            let call = try? await self.account.client.request(TDObject("getGroupCall", ["group_call_id": id]))
            guard generation == self.panels.generation else { return }
            self.panels.call = call?.type == "groupCall" ? call : nil
            self.update()
            self.onLayout?()
        }
    }

    /// The header's width changed: the pinned message may move beside the title or under it.
    public func setHeaderWidth(_ width: Double) {
        guard width != panels.width else { return }
        let before = panelLayout()
        panels.width = width
        update()
        if panelLayout()?.slots != before?.slots { onLayout?() }
    }
}

extension ChatPaneLibrary {
    /// The chat's join requests (`chatJoinRequestsInfo`) unless dismissed for the same users.
    var pendingRequests: (total: Int, users: [Int64])? {
        guard let chatId, let info = account.store.joinRequests[chatId] else { return nil }
        let total = Int(info.int("total_count") ?? 0)
        let users = (info.fields["user_ids"] as? [Any] ?? []).compactMap { TDObject(["v": $0]).int("v") }
        guard total > 0 else { return nil }
        if let dismissed = panels.dismissedRequests[chatId], Set(users).isSubset(of: dismissed) { return nil }
        return (total, users)
    }

    func installPanels(into libraries: LoomLibraries) {
        libraries.implementAction("chatPane.panel") { [weak self] args, call in
            self?.panelAction(args.first?.asString ?? "")
            call.reply()
        }
        libraries.implementAction("chatPane.topic") { [weak self] args, call in
            self?.panels.onTopic?(args.first?.asString ?? "", args.dropFirst().first?.asString ?? "")
            call.reply()
        }
    }

    /// The header panels' controls: back (out of a thread), the join requests bar and its ✕.
    public func panelAction(_ name: String) {
        switch name {
        case "back": panels.onBack?()
        case "done": panels.onDone?()
        case "restart": panels.onRestartTopic?()
        case "fee": if let fee = feeBar { panels.onRemoveFee?(fee) }
        case _ where name.hasPrefix("bar:"): if let chatId { panels.onBar?(String(name.dropFirst(4)), chatId) }
        case "requests":
            if let onRequests = panels.onRequests { onRequests() }
            else { NotHere.tell("join requests list") }
        case _ where name.hasPrefix("live:"): if let chatId { panels.onLive?(String(name.dropFirst(5)), chatId) }
        case "ad", "adDismiss", "adMenu": panels.onAd?(name)
        case "botManage", "botToggle", "botMenu": panels.onBot?(name)
        case "translate", "translateMenu": panels.onTranslate?(name == "translateMenu")
        case "requestsDismiss":
            // Dismissed here only, as the Mac's dismissPendingRequests keeps the peers it hid.
            guard let chatId, let requests = pendingRequests else { return }
            panels.dismissedRequests[chatId, default: []].formUnion(requests.users)
            update()
            onLayout?()
        default: break
        }
    }

    /// Shows a thread's title and status, with the back button (nil: the chat again).
    public func setThread(_ thread: (title: String, status: String)?) {
        if case .topic(.forum)? = place { panels.threadIsTopic = true } else { panels.threadIsTopic = false }
        panels.thread = thread
        update()
        onLayout?()
    }
}

extension ChatPaneLibrary {
    /// When a planned video chat starts: the time alone today, with the day otherwise.
    func callStart(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: strings.language)
        format.setLocalizedDateFormatFromTemplate(Calendar.current.isDateInToday(date) ? "Hm" : "dMMMHm")
        return format.string(from: date)
    }

    /// What is left till a planned video chat starts (after its time, how late it is): days, or h:mm:ss.
    func callTimer(_ seconds: TimeInterval) -> String {
        let left = Int(abs(seconds)), late = seconds < 0 ? "-" : ""
        if left >= 86_400 { return late + strings.plural("Timer.Days", left / 86_400) }
        return late + (left >= 3600 ? "\(left / 3600):" + String(format: "%02d:", left / 60 % 60) : "\(left / 60):") + String(format: "%02d", left % 60)
    }

    /// The planned call's clock goes on, second by second, while its bar is shown.
    func tickCall() {
        guard !panels.callTicks else { return }
        panels.callTicks = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.panels.callTicks = false
            if self?.headerCall == .bar { self?.update() }
        }
    }

    /// TDLib's `supergroup` of a chat.
    public func supergroup(_ chat: Int64) -> TDObject? { account.store.chats[chat].flatMap(supergroupId).flatMap { account.store.supergroups[$0] } }

    /// The open topic is closed and the user may open it again (ChatControllerView: administrators and who made it).
    var canRestartTopic: Bool {
        guard case .topic(let shown)? = place, case .forum = shown, let chatId, let topic = account.topics.topic(chatId, shown), topic.isClosed else { return false }
        return topic.isOutgoing || account.store.chats[chatId].map(isAdmin) == true
    }

    /// Somebody who pays Stars for each message to the user, or to the user's channel (`topic`).
    public struct FeeBar: Equatable {
        public var user: Int64, name: String, text: String
        public var chat: Int64, topic: Int64?
    }

    var feeBar: FeeBar? {
        guard let chatId, let chat = account.store.chats[chatId] else { return nil }
        func words(_ key: String, _ fallback: String, _ name: String, _ stars: Int64) -> String {
            strings(key, fallback: fallback).replacingOccurrences(of: "%1$@", with: name).replacingOccurrences(of: "%2$@", with: "⭐️\(Numbers.separated(Int(stars)))")
        }
        if case .topic(.directMessages(let id))? = place, let topic = account.topics.topic(chatId, .directMessages(id)), !topic.canSendUnpaid,
           let stars = supergroupId(chat).flatMap({ account.store.supergroups[$0] })?.int("paid_message_star_count"), stars > 0,
           case .user(let user) = topic.peer, let name = account.store.users[user]?.name {
            return FeeBar(user: user, name: name, text: words("Chat.Header.RemoveFee.Monoforum.Text", "%1$@ must pay %2$@ for each message to your channel.", name, stars), chat: chatId, topic: id)
        }
        guard panels.thread == nil, chat.type == "chatTypePrivate", let user = chat.userId, let stars = extras.users[user]?.int("incoming_paid_message_star_count"), stars > 0,
              let name = account.store.users[user]?.name else { return nil }
        return FeeBar(user: user, name: name, text: words("Chat.Header.RemoveFee.Text", "%1$@ must pay %2$@ for each message to you.", name, stars), chat: chatId, topic: nil)
    }
}
