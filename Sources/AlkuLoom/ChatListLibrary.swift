import AlkuCore
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// The `chatList` library `chatlist.list.loom` imports, backed by TDLib's main chat list. Rows carry the fields the
/// Mac's `ChatListLoomRows.record` fills (ChatListRowsLoomLibrary.swift) that a TDLib chat can supply; fields for
/// features TDLib does not tell about are left empty.
public final class ChatListLibrary {
    let account: Account
    let avatars: Avatars
    let strings: Strings
    private var emitters: [UUID: (Value) -> Void] = [:]
    private var scheduled = false
    public var onOpen: ((Int64) -> Void)?
    public var onMenu: ((Int64) -> Void)?
    /// A row's menu was asked for (right click): its key ("c<id>", or `archiveKey`).
    public var onRowMenu: ((String) -> Void)?
    /// A swipe action was picked on a row (`chatListChrome.swipe`): the row's key and the action's id.
    public var onSwipe: ((String, String) -> Void)?
    /// A pinned row was dragged from one index to another among the pinned rows (`chatList.reorder`).
    public var onReorder: ((Int, Int) -> Void)?
    /// The avatar of a row with a story ring was clicked: the chat's id, or nil for the archive's row.
    public var onStory: ((Int64?) -> Void)?
    /// The Archived Chats row was clicked.
    public var onArchive: (() -> Void)?
    /// The swipe actions of a chat row in a list (ChatListActions); none without it.
    public var swipes: ((Int64, ChatListKind) -> (leading: Value, trailing: Value))?
    /// The Archived Chats row is collapsed to its 35-point strip (ChatListRowItem hideStatus .collapsed).
    public var archiveCollapsed = false {
        didSet { if archiveCollapsed != oldValue { setNeedsUpdate() } }
    }
    /// How many new chats a joined shared folder has (the banner over it), its click and close button.
    public var newFolderChats: ((Int64) -> Int)?
    public var onFolderUpdates: ((_ close: Bool) -> Void)?
    /// The small pictures before a message's words.
    public var previews: ChatListPreviews?
    /// "Open" on a bot's row, and its menu.
    public var onMiniApp: ((Int64) -> Void)?
    public var onMiniAppMenu: ((_ chat: Int64, _ caption: String) -> Void)?
    /// A click on a forum row's unread topic.
    public var onTopic: ((Int64, SendOptions.Topic) -> Void)?
    /// Asks for the topics of a forum whose row is shown (TopicStore.preview).
    public var askTopics: ((Int64) -> Void)?
    /// The grey of the unread topic's block.
    public var topicBlockColor = "#8080801a"
    /// A banner above the main list (Birthdays.swift): its row, and its layout for the row width.
    public var banner: (() -> Value?)?
    /// A click on a banner (its key), and on its close button.
    public var onBanner: ((String, _ close: Bool) -> Void)?
    /// The Archived Chats row's swipe actions.
    public var archiveSwipes: (() -> (leading: Value, trailing: Value))?
    /// Rows above everything else in the main list (UnknownLogin's card).
    public var topRows: (() -> [Value])?
    /// The unknown login card's answer (`chatListChrome.sessionAccept` / `sessionRevoke`): true is "it's me".
    public var onLoginAnswer: ((_ id: String, _ mine: Bool) -> Void)?
    /// Row width in points, for the fields the Mac measures against it.
    public var width: Double = 380
    public var now: () -> Date = Date.init
    /// Off for invented data (`--demo`): nothing is asked of TDLib then.
    private var loadingMore = false
    public var loadsFromServer = true
    /// Communities whose chats stand in one row (ChatListCommunities.swift).
    public var communities: CommunityStore?
    /// A click on such a row, and on the small button at a community chat's picture.
    public var onCommunity: ((Int64) -> Void)?
    public var onCommunityView: ((Int64) -> Void)?
    /// The community whose chats are shown in place of the list.
    public var community: Int64? { didSet { if community != oldValue { setNeedsUpdate() } } }
    var pinnedShown: [Int64] = []
    /// The list shown changed (a folder, the archive).
    public var onList: (() -> Void)?
    /// The list shown: the main list, or a folder.
    public var list: ChatListKind = .main {
        didSet {
            guard list != oldValue else { return }
            setNeedsUpdate()
            onList?()
            let kind = list
            guard loadsFromServer else { return }
            Task { @MainActor in await self.account.loadChats(kind, count: 40) }
        }
    }

    public init(account: Account, avatars: Avatars, strings: Strings) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
    }

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("chatList.rows") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.emitters[id] = emit
            emit(self.rows())
            return { [weak self] in self?.emitters.removeValue(forKey: id) }
        }
        libraries.implementSource("chatList.saved") { _, _, emit in
            emit(.null)
            return {}
        }
        libraries.implementAction("chatList.open") { [weak self] args, call in
            if args.first?.text == ChatListLibrary.archiveKey { self?.onArchive?() }
            else if let id = args.first.flatMap(ChatListLibrary.communityId) { self?.onCommunity?(id) }
            else if let id = args.first.flatMap(ChatListLibrary.chatId) { self?.onOpen?(id) }
            call.reply()
        }
        libraries.implementAction("chatList.menu") { [weak self] args, call in
            if let key = args.first?.text { self?.onRowMenu?(key) }
            if let id = args.first.flatMap(ChatListLibrary.chatId) { self?.onMenu?(id) }
            call.reply()
        }
        libraries.implementAction("chatList.openCommunity") { [weak self] args, call in
            if let self, let chat = args.first.flatMap(ChatListLibrary.chatId), let id = self.communities?.community(of: chat) { self.onCommunityView?(id) }
            call.reply()
        }
        libraries.implementAction("chatList.openMiniApp") { [weak self] args, call in
            if let id = args.first.flatMap(ChatListLibrary.chatId) { self?.onMiniApp?(id) }
            call.reply()
        }
        if libraries.function("chatListChrome.miniAppMenu", kind: .action) != nil {
            libraries.implementAction("chatListChrome.miniAppMenu") { [weak self] args, call in
                if args.count == 2, let id = ChatListLibrary.chatId(args[0]) { self?.onMiniAppMenu?(id, args[1].text) }
                call.reply()
            }
        }
        libraries.implementAction("chatList.openStory") { [weak self] args, call in
            if let key = args.first { self?.onStory?(ChatListLibrary.chatId(key)) }
            call.reply()
        }
        libraries.implementAction("chatList.reorder") { [weak self] args, call in
            if args.count == 2, let from = args[0].asDouble, let to = args[1].asDouble { self?.reorder(Int(from), Int(to)) }
            call.reply()
        }
        // The swipes belong to the list's chrome library, which only the list's own view declares.
        if libraries.function("chatListChrome.swipe", kind: .action) != nil {
            libraries.implementAction("chatListChrome.swipe") { [weak self] args, call in
                if args.count == 2 { self?.onSwipe?(args[0].text, args[1].text) }
                call.reply()
            }
        }
        for (name, close) in [("chatListChrome.bannerOpen", false), ("chatListChrome.bannerClose", true)] where libraries.function(name, kind: .action) != nil {
            libraries.implementAction(name) { [weak self] args, call in
                if let key = args.first?.text { key == Self.folderUpdatesKey ? self?.onFolderUpdates?(close) : self?.onBanner?(key, close) }
                call.reply()
            }
        }
        for (name, mine) in [("chatListChrome.sessionAccept", true), ("chatListChrome.sessionRevoke", false)] where libraries.function(name, kind: .action) != nil {
            libraries.implementAction(name) { [weak self] args, call in
                self?.onLoginAnswer?(args.first?.text ?? "", mine)
                call.reply()
            }
        }
        if libraries.function("chatListChrome.emptyLink", kind: .action) != nil {
            libraries.implementAction("chatListChrome.emptyLink") { [weak self] _, call in
                if let self { self.onEmptyLink?(self.list) }
                call.reply()
            }
        }
        libraries.implementAction("chatList.openTopic") { [weak self] args, call in
            if let self, let key = args.first?.text, let place = self.unreadTopic(key) { self.onTopic?(place.chat, place.topic) }
            call.reply()
        }
        libraries.implementAction("chatList.loadMore") { [weak self] _, call in
            // The list asks again on every layout near its end; one page at a time is enough.
            guard let self, self.loadsFromServer, !self.loadingMore else { return call.reply() }
            let kind = self.list
            self.loadingMore = true
            Task { @MainActor in
                await self.loadPage(kind)
                self.loadingMore = false
            }
            call.reply()
        }
    }

    /// Lists TDLib has given to their end, and the one being asked for while nothing of it is known.
    var ended: Set<ChatListKind> = [], asking: ChatListKind?
    /// "Edit Folder" under an empty folder.
    public var onEmptyLink: ((ChatListKind) -> Void)?

    /// The narrow list: the rows are avatars with their badges, without the cards above them.
    public var isCompact = false {
        didSet {
            guard isCompact != oldValue else { return }
            // However long the list takes: the rows of the other width would stand squeezed or stretched until it is made.
            if !ResizePass.takes(self, { [weak self] in self?.scheduled = false; self?.publish() }) { setNeedsUpdate() }
        }
    }

    private var rested = 0.0
    /// How long the last list took to make.
    private var took = 0.0

    /// Re-sends the rows on the next turn of the main loop (several TDLib updates usually arrive together).
    public func setNeedsUpdate() {
        // The rows of a list that changes its width belong to that width; one that takes long to make follows it as it can.
        if took < 0.008, ResizePass.takes(self, { [weak self] in self?.scheduled = false; self?.publish() }) { return }
        guard !scheduled else { return }
        scheduled = true
        // Updates arrive one main-queue block each; waiting a frame lets a burst of them make one list.
        // A long list takes long to make: between two of them pass nine times as long as the last one took, half a second at most.
        let wait = max(0.016, rested - ProcessInfo.processInfo.systemUptime)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.scheduled else { return }
            self.scheduled = false
            self.publish()
        }
    }

    private func publish() {
        let start = ProcessInfo.processInfo.systemUptime
        let rows = rows()
        for emit in emitters.values { emit(rows) }
        let end = ProcessInfo.processInfo.systemUptime
        took = end - start
        rested = end + min(0.5, took * 9)
    }

    public static func key(_ chatId: Int64) -> String { "c\(chatId)" }

    public static func chatId(_ value: Value) -> Int64? {
        let text = value.text
        guard text.hasPrefix("c") else { return nil }
        return Int64(text.dropFirst())
    }

    public func rows() -> Value {
        if let rows = communityRows() { return rows }
        let store = account.store
        var pinned: [Value] = []
        var rest: [Value] = []
        let (ids, folds) = foldedList(store.list(list))
        pinnedShown = ids.filter { store.isPinned($0, in: list) }
        for (index, id) in ids.enumerated() {
            guard let chat = store.chats[id] else { continue }
            let next = index + 1 < ids.count ? ChatListLibrary.key(ids[index + 1]) : ""
            let isPinned = store.isPinned(id, in: list)
            let row = record(chat, pinned: isPinned, next: next)
            if isPinned { pinned.append(row) } else { rest.append(row) }
        }
        place(folds, in: &rest)
        var head: [Value] = list == .main && !isCompact ? topRows?() ?? [] : []
        if list == .main, let archive = archiveRow(next: ids.first.map(ChatListLibrary.key) ?? "") { head.append(archive) }
        if list == .main, !isCompact, let banner = banner?() { head.insert(banner, at: 0) }
        if !isCompact, let row = folderUpdatesRow() { head.insert(row, at: 0) }
        if ids.isEmpty, rest.isEmpty, !head.contains(where: Self.isArchive) { rest.append(stateRow(after: head)) }
        return .record(["head": .list(head), "pinned": .list(pinned), "rest": .list(rest)])
    }

    public static let archiveKey = "archive"

    /// The Archived Chats row at the top of the main list, drawn as a chat row (the Mac's ArchiveRow needs its
    /// archive lottie, which this host cannot play): the archive avatar, the archived chats' titles as the text
    /// (unread ones first, in the text colour) and their unread count in a muted badge.
    func archiveRow(next: String) -> Value? {
        let store = account.store
        let ids = store.list(.archive)
        guard !ids.isEmpty else { return nil }
        let chats = ids.compactMap { store.chats[$0] }
        let unread = chats.filter { $0.unreadCount > 0 || $0.raw.bool("is_marked_as_unread") }
        let rest = chats.filter { !($0.unreadCount > 0 || $0.raw.bool("is_marked_as_unread")) }
        var spans: [Value] = []
        for (index, chat) in (unread + rest).prefix(12).enumerated() {
            let separator = index == 0 ? "" : ", "
            let isUnread = index < unread.count
            spans.append(.record(["text": .string(separator + ColorEmoji.drawn(chat.title)), "color": .string(isUnread ? "text" : "secondary")]))
        }
        let count = store.unreadChats[.archive]?.count ?? unread.count
        let badge = count > 0 ? String(count) : ""
        let title = strings("ChatList.ArchivedChats")
        let swipes = archiveSwipes?() ?? (.list([]), .list([]))
        // One segment for each chat with hidden stories (chatlist.list.loom archiveRing).
        let hidden = account.stories.list(.archive).map(\.ring)
        let archiveRing = hidden.isEmpty ? "" : StoryRingState(total: hidden.count, unseen: hidden.filter { $0.unseen > 0 }.count,
                                                               live: hidden.contains(where: \.live)).rowName()
        if archiveCollapsed {
            // The Mac's ArchiveRow draws the collapsed strip itself (ArchiveCollapsed): its title, 35 points tall.
            return .record([
                "id": .string(ChatListLibrary.archiveKey), "kind": .string("archive"), "next": .string(next), "collapsed": .bool(true),
                "compact": .bool(isCompact), "hidden": .bool(false), "archiveHidden": .bool(false), "height": .double(35),
                "title": .string(title), "badge": .string(badge), "lottie": .string(""), "ring": .string(archiveRing), "stories": .list([]),
                "date": .string(""), "text": .list([]), "unreadCount": .int(count), "storyTap": .bool(false), "animate": .bool(false),
                "swipeLeading": swipes.leading, "swipeTrailing": swipes.trailing,
                "label": .string(badge.isEmpty ? title : "\(title), \(badge)"),
            ])
        }
        let date = chats.compactMap { $0.lastMessage?.int("date") }.max().map { ChatListLibrary.formatDate(Int($0), now: now()) } ?? ""
        return .record([
            "id": .string(ChatListLibrary.archiveKey), "kind": .string("chat"), "next": .string(next), "peerId": .string(""),
            "avatar": .string("icon.chatListArchiveAvatar"), "inset": .double(70), "iconSize": .double(30), "iconY": .double(15),
            "title": .string(title), "titleColor": .string("text"), "pinned": .bool(false), "muted": .bool(false), "badgeMuted": .bool(true),
            "secret": .bool(false), "date": .string(date), "dateContext": .null, "status": .string(""), "statusWidth": .int(16),
            "mark": .string(""), "state": .string(""), "typing": .string(""), "ring": .string(archiveRing), "topic": .string(""),
            "topicIcon": .string(""), "tags": .list([]), "mediaPreviews": .list([]), "swipeLeading": swipes.leading, "swipeTrailing": swipes.trailing,
            "timer": .string(""), "activity": .record([:]), "canDrop": .bool(false), "canMove": .bool(false), "canPreview": .bool(false),
            "online": .bool(false), "badge": .string(badge), "badgeWidth": .double(Self.badgeWidth(badge)),
            "mention": .bool(false), "label": .string(badge.isEmpty ? title : "\(title), \(badge)"),
            "text": .list(spans), "sender": .list([]), "compact": .bool(isCompact),
        ])
    }

    /// What people are doing in a chat right now (ChatActivityText), and the row document's record for it.
    public var activity: ((ChatSummary) -> ChatActivityText?)?
    /// The same in one of a chat's topics (the forum sidebar).
    public var topicActivity: ((TopicSummary) -> ChatActivityText?)?
    /// The picture's and text's colours, plain and on the selected row (grayIcon and listSelectionText).
    public var activityColors: (plain: String, selected: String) = ("grayIcon", "listSelectionText")

    func activityRecord(_ activity: ChatActivityText) -> Value {
        let size = ActivityGeometry.size(activity.animation)
        return .record([
            "text": .string(activity.text), "color": .string(activityColors.plain), "selectedColor": .string(activityColors.selected),
            "kind": .int(activity.animation.rawValue), "width": .num(size.width), "height": .num(size.height),
            "top": .num(ActivityGeometry.top(activity.animation)),
        ])
    }

    /// The coloured names of the folders a chat is in, besides the open one (FolderTags).
    public var folderTags: ((ChatSummary, ChatListKind, Double, FolderTags.Room) -> (tags: Value, layout: Value)?)?

    /// `withoutDraft`: the open chat's row shows its last message instead (the row's `withoutDraft`, which the document takes).
    func record(_ chat: ChatSummary, pinned: Bool, next: String, withoutDraft: Bool = false) -> Value {
        let store = account.store
        let isSelf = chat.id == store.myId
        let message = chat.lastMessage
        let user = chat.userId.flatMap { store.users[$0] }
        let swipes = self.swipes?(chat.id, list) ?? (.list([]), .list([]))
        let draft = ChatDraft(chat.draft)
        let hasDraft = !withoutDraft && !draft.text.isEmpty && canWrite(chat)
        let ring = account.storyRing(chat.id)
        let isLive = ring?.live == true && !isSelf

        var fields: [String: Value] = [
            "id": .string(ChatListLibrary.key(chat.id)),
            "kind": .string("chat"),
            "compact": .bool(isCompact),
            "next": .string(next),
            "peerId": .string(String(chat.id)),
            "avatar": .string(listAvatar(chat)),
            "inset": .double(70),
            "iconSize": .double(30),
            "iconY": .double(15),
            "titleColor": .string(chat.type == "chatTypeSecret" ? "accent" : "text"),
            "pinned": .bool(pinned),
            "muted": .bool(chat.muted),
            "badgeMuted": .bool(chat.muted),
            "secret": .bool(chat.type == "chatTypeSecret"),
            "date": .string(message.map { ChatListLibrary.formatDate(Int($0.int("date") ?? 0), now: now()) } ?? ""),
            "dateContext": hasDraft ? .record(["hasDraft": .bool(true), "psaType": .null, "sponsored": .bool(false)]) : .null,
            "status": .string(""), "statusWidth": .int(16), "mark": .string(""), "state": .string(""),
            "typing": .string(""), "ring": .string(ring?.rowName(forum: isForum(chat)) ?? ""), "topic": .string(""), "topicIcon": .string(""),
            "tags": .list([]), "mediaPreviews": .list([]), "swipeLeading": swipes.leading, "swipeTrailing": swipes.trailing,
            "timer": .string(""), "activity": .record([:]),
            "canDrop": .bool(false), "canMove": .bool(pinned), "canPreview": .bool(false),
            "online": .bool(!isLive && user?.statusType == "userStatusOnline" && !isSelf && user?.type != "userTypeBot"),
            "archived": .bool(list == .archive),
        ]
        fillMarks(&fields, chat, pinned: pinned, live: isLive)

        // ChatListMonoForumCaption: "DIRECT" after the name of a channel's direct messages.
        if let id = chat.raw.object("type")?.int("supergroup_id"), store.supergroups[id]?.bool("is_direct_messages_group") == true {
            let text = strings("ChatList.Monoforum.Holder", fallback: "DIRECT")
            fields["monoforum"] = .record(["text": .string(text), "width": .double(ceil(Double(ChatPaneLibrary.width(text, Self.holderFont))) + 4), "height": .double(17)])
        }

        fields["community"] = .bool(communities?.community(of: chat.id) != nil)
        if isSelf {
            fields["title"] = .null
            fields["myNotes"] = .bool(false)
        } else {
            fields["title"] = .string(ColorEmoji.drawn(chat.title))
        }

        // PremiumStatusControl: an emoji status in place of the verified and Premium marks.
        let marks = PeerMarks(alku: chat.id, store)
        fields["status"] = .string(marks.mark)
        fields["statusWidth"] = .int(marks.width)
        fields["mark"] = .string(marks.badge)
        // titleStatusGap and titleDateGap: 4 for the mark instead of the row's 3, and the date's width again beside a draft.
        // titleStateGap: beside the checks (2 more for both, 4 less for one or the clock).
        let adornment = marks.any.isEmpty ? 0.0 : 1
        if adornment > 0 { fields["titleAdornmentGap"] = .double(adornment) }
        if hasDraft { fields["titleDateGap"] = .double(Double(ChatPaneLibrary.width(fields["date"]?.text ?? "", Self.dateFont))) }
        // ChatListTimerBadge over the avatar's corner.
        if let seconds = chat.raw.int("message_auto_delete_time"), seconds > 0, !isSelf { fields["timer"] = .record(["seconds": .int(Int(seconds))]) }

        let badge = Self.badgeText(unread: chat.unreadCount, mentions: chat.unreadMentionCount, marked: chat.raw.bool("is_marked_as_unread"))
        fields["badge"] = .string(badge)
        fields["badgeWidth"] = .double(Self.badgeWidth(badge))
        fields["mention"] = .bool(chat.unreadMentionCount > 0)
        // Somebody typing or recording takes the preview's place (branch mac6-reading).
        if !isSelf, let activity = activity?(chat) {
            fields["typing"] = .string("a\(activity.animation.rawValue)")
            fields["activity"] = activityRecord(activity)
        }
        fields["reaction"] = .bool(chat.unreadReactionCount > 0)
        fields["label"] = .string(badge.trimmingCharacters(in: .whitespaces).isEmpty ? chat.title : "\(chat.title), \(badge)")

        // Preview text and sender, as the Mac's chatListText: drafts first, then the last message.
        if let words = secretWords(chat), !hasDraft || chat.type == "chatTypeSecret" && account.store.secretState(chat.id) != .ready {
            fields["text"] = .list([.record(["text": .string(words)])])
            fields["sender"] = .list([])
        } else if hasDraft {
            let words = MessagePreview.words([TDObject("message", ["content": ["@type": "messageText", "text": draft.content.td] as [String: Any]])])
            fields["text"] = .list([.record(["text": .string(strings("ChatList.Draft") + " "), "color": .string("red")])] + CustomEmoji.styledSpans(words))
            fields["sender"] = .list([])
        } else if let message {
            let messages = previews?.messages(message) ?? [message]
            fields["text"] = .list(previewText(chat, messages))
            fields["storyReply"] = .bool(message.object("reply_to")?.type == "messageReplyToStory" && !isForum(chat))
            if chat.type != "chatTypeSecret", let previews { fields["mediaPreviews"] = .list(previews.records(messages)) }
            let sender = senderSpans(chat, message)
            fields["sender"] = .list(sender)
            // "Sender › Topic" in a forum (ChatListLoomRows): the topic takes what the sender leaves of the row.
            if !sender.isEmpty, isForum(chat), case .forum(let id)? = SendOptions.Topic(message.object("topic_id")), let topic = account.topics.forumTopic(chat.id, id) {
                let state = outgoingState(chat, message)
                let limits = nameLimits(name: Self.plain(sender), hasAvatar: sender.count > 1, badge: badge, marks: marksCount(chat), state: state)
                fields["topic"] = .string(ColorEmoji.drawn(topic.name))
                fields["senderMax"] = .double(limits.sender)
                fields["topicMax"] = .double(limits.topic)
            }
            let state = outgoingState(chat, message)
            if !state.isEmpty {
                fields["state"] = .string(state)
                fields["titleAdornmentGap"] = .double(adornment + (state == "icon.chatListRead" ? 2 : state == "icon.chatListFailed" ? 0 : -4))
            }
        } else {
            fields["text"] = .list([])
            fields["sender"] = .list([])
        }
        if !isCompact, let folderTags {
            var room = FolderTags.Room()
            room.marks = marksCount(chat)
            room.state = fields["state"]?.asString ?? ""
            room.previews = hasDraft ? 0 : fields["mediaPreviews"]?.asList?.count ?? 0
            room.topic = (fields["topic"]?.asString).map { min(fields["topicMax"]?.asDouble ?? 0, Double(ChatPaneLibrary.width($0, Self.senderFont))) } ?? 0
            if let tags = folderTags(chat, list, width, room) { fields["tags"] = tags.tags; fields["tagLayout"] = tags.layout }
        }
        fillTopics(&fields, chat, pinned: pinned)
        if hasDraft, message != nil { fields["withoutDraft"] = record(chat, pinned: pinned, next: next, withoutDraft: true) }
        return .record(fields)
    }

    /// chatListText for secret chats: waiting and ended ones say so in place of the last message, a new one who made it.
    private func secretWords(_ chat: ChatSummary) -> String? {
        guard let secret = account.store.secretChat(chat.id) else { return nil }
        switch account.store.secretState(chat.id) {
        case .waiting: return strings("ChatList.SecretChat.ExKeys", fallback: "Waiting to come online")
        case .closed: return strings("ChatList.SecretChat.Terminated", fallback: "Secret chat canceled")
        default:
            guard chat.lastMessage == nil else { return nil }
            return secret.bool("is_outbound") ? strings.filled("ChatList.SecretChat.Joined", [chat.title], fallback: "%@ joined your secret chat.")
                : strings.filled("ChatList.SecretChat.Created", [chat.title], fallback: "%@ created a secret chat.")
        }
    }

    static let dateFont = LoomShapedFont.systemFont(ofSize: 12), badgeFont = LoomShapedFont.systemFont(ofSize: 11, weight: .medium)

    /// legacyBadgeWidth: the count and 4 at each side, at least 20.
    static func badgeWidth(_ badge: String) -> Double {
        badge.isEmpty ? 0 : max(20, Double(ChatPaneLibrary.width(badge, badgeFont)) + 8)
    }

    static let holderFont = LoomShapedFont.systemFont(ofSize: 11)
    static let senderFont = LoomShapedFont.systemFont(ofSize: 13)
    /// The list's width.
    public var rowWidth: () -> CGFloat = { 300 }

    func isForum(_ chat: ChatSummary) -> Bool {
        chat.raw.object("type")?.int("supergroup_id").flatMap { account.store.supergroups[$0] }?.bool("is_forum") ?? false
    }

    /// `DateUtils.string(forMessageListDate:)`: time today, weekday within a week, else the short date.
    static func formatDate(_ timestamp: Int, now: Date) -> String {
        guard Thread.isMainThread else { return writtenDate(timestamp, now: now) }
        // Every row asks with every update. What is kept holds for a quarter of an hour: a day begins on one in every time zone.
        let key = "\(Int(now.timeIntervalSince1970 / 900)) \(TimeZone.current.secondsFromGMT(for: now)) \(TimeFormat.twentyFourHours.map { "\($0)" } ?? "") \(Strings.shared.language)"
        if key != datesKey || dates.count >= 4000 { dates.removeAll(keepingCapacity: true); datesKey = key }
        if let known = dates[timestamp] { return known }
        let text = writtenDate(timestamp, now: now)
        dates[timestamp] = text
        return text
    }
    private nonisolated(unsafe) static var dates: [Int: String] = [:]
    private nonisolated(unsafe) static var datesKey = ""

    private static func writtenDate(_ timestamp: Int, now: Date) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) {
            // The short time style in the system's 12 or 24 hours, as the Mac's list shows "11:58 AM".
            return TimeFormat.listTime(timestamp)
        } else if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day, days < 7, days >= 0 {
            let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
            let name = names[(calendar.component(.weekday, from: date) - 1) % 7]
            return Strings.shared("Weekday.Short\(name)", fallback: String(name.prefix(3)))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd.MM.yy"
        return formatter.string(from: date)
    }
}
