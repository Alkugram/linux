import AlkuCore
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// `chatPane`: the open chat's header (title, status, avatar), the composer's send action and reply bar, the in-chat
/// search and the chat info panel, for AlkuGram for Linux's own `alkugram.chat.header.loom`,
/// `alkugram.chat.input.loom` and `alkugram.chat.info.loom`.
public final class ChatPaneLibrary {
    let account: Account
    let avatars: Avatars
    let strings: Strings
    private var emitters: [UUID: (Value) -> Void] = [:]
    var replyEmitters: [UUID: (Value) -> Void] = [:]
    var searchEmitters: [UUID: (Value) -> Void] = [:]
    var infoEmitters: [UUID: (Value) -> Void] = [:]
    var composerEmitters: [UUID: (Value) -> Void] = [:]
    public private(set) var chatId: Int64?
    /// Called for the attach button; there is no picker yet.
    public var onAttach: (() -> Void)?
    /// Called for the header's ⋯ button (the host opens the chat menu under it).
    public var onMore: (() -> Void)?
    /// Recent Actions' Filters.
    public var onFilters: (() -> Void)?
    public var onLogSearch: (() -> Void)?
    /// The header's call button.
    public var onCall: (() -> Void)?
    /// The header bar's Join (GroupCall+Host.swift).
    public var onJoinCall: ((Int64) -> Void)?
    /// The header's avatar was clicked while its chat has stories (it wears a ring then).
    public var onStory: ((Int64) -> Void)?
    /// Called when the reply bar shows or hides, or the info panel opens or closes, so the host can lay out again.
    public var onLayout: (() -> Void)?
    /// The composer's Join button.
    public var onJoin: ((Int64) -> Void)?
    /// A state bar that opens something: "premium", "boost", "news", "open:<chat>", or the circle at its "left" or "right".
    public var onState: ((String) -> Void)?
    /// Called when a search result is picked: the host scrolls the history to it.
    public var onReveal: ((Int64) -> Void)?
    /// Whether the search and the info panel ask TDLib (off in demo mode, which has no server).
    public var loadsFromServer = true
    /// Whether opening a chat sends TDLib's openChat/closeChat (off for headless shots).
    public var marksChatsOpen = true

    /// The message the composer replies to.
    public internal(set) var replyTo: Int64?
    /// The replied message's chat when it is another one than the open chat, and the quoted part of it.
    public internal(set) var replyChat: Int64?
    public internal(set) var replyQuote: SendOptions.Quote?
    /// What the open chat's messages are sent with besides the reply: its topic, Send Without Sound, Send As, a
    /// schedule, … Features set it; a chat switch clears it. Its topic is always the shown place's (`setPlace`).
    public var sendDefaults = SendOptions() {
        didSet { let placed = placed(sendDefaults); if placed != sendDefaults { sendDefaults = placed } }
    }
    /// The text field: its text and entities (ComposerField.swift).
    public let field = ComposerField()
    /// The field's glass, 40 points for one line; the document reports it as the text grows.
    /// A bot's keyboard under the field: its height with the gap under it, and the placeholder it asks for (BotKeyboard.swift).
    public var keyboardHeight: CGFloat = 0
    public var botPlaceholder = ""
    public internal(set) var fieldHeight: CGFloat = 40
    /// Where the composer writes when that is not simply the open chat (ChatPanePlace.swift).
    public internal(set) var place: Place?
    /// The comments or topic whose scheduled messages are shown while `place` is `.scheduled`; nil: the chat's.
    var scheduledIn: Place?
    /// Told after the place changed inside the open chat (a chat switch tells `onSwitch`).
    public var onPlace: ((Place?) -> Void)?
    /// Told when a chat switch cleared the place (TopicNavigator).
    var onReset: (() -> Void)?
    public let extras = ComposerExtras()
    /// Tells the user something short: why a message was not sent, a refused change.
    public var onNotice: ((String) -> Void)?
    /// Edits a message that is not text in a form of its own; false: it is edited in the field.
    public var editForm: ((HistoryMessage) -> Bool)?
    /// "Delete and Leave" under a chat the user is no longer in.
    public var onDeleteChat: ((Int64) -> Void)?
    /// Asks for a date; nil: given up.
    public var pickSchedule: ((@escaping (SendOptions.Schedule?) -> Void) -> Void)?
    /// Asked before every send, with the options but the reply: false refuses it (and tells the user why).
    public var mayWrite: ((SendOptions, [Batch]) -> Bool)?
    /// AlkuGram: asks what to do with a text over the limit (its length, the number of parts), and the answer.
    public var onLongText: ((_ length: Int, _ parts: Int, _ answer: @escaping (LongText) -> Void) -> Void)?
    var longText: LongText?
    /// Sees what was typed before it goes (plugins): the text, its chat and the message it answers. False: nobody wants it and it
    /// goes at once; true: the completion is called later, once. Not asked for edits, rooms and secret chats.
    /// Whether texts typed in this chat are to be hidden (AlkuGram's hidden messages): they go through `onOutgoingText` or not at all.
    public var hidesText: (Int64) -> Bool = { _ in false }
    var isHidden: Bool { room == nil && writeChatId.map(hidesText) == true }
    public var onOutgoingText: ((_ text: String, _ chat: Int64, _ reply: Int64?, _ done: @escaping (OutgoingText) -> Void) -> Bool)?
    /// A text that was not sent and has no field to go back to: the host copies it.
    public var onTextLeft: ((FormattedText) -> Void)?
    /// Rewrites texts before they go, in the chats where the user asked for it (AIRewriter.swift).
    public var rewriter: AIRewriter?
    /// Called after a send with its options.
    /// A text is about to go: the field still shows it (SendFlight).
    public var onLeaving: (() -> Void)?
    public var onSent: ((SendOptions) -> Void)?
    /// A draft's reply whose message is not in the loaded history (ChatDrafts fetches it).
    var replyFallback: HistoryMessage?
    /// The message the composer edits (the Mac's edit state: the edit panel over the field, the text in it).
    public internal(set) var editing: Int64?
    /// Saves an edit (chat, message, new text): TDLib by default; demo mode changes the history locally.
    public var editor: ((Int64, Int64, MessageEdit) -> Void)?
    /// The file that takes the edited message's place (replacing its photo, or adding one to a text).
    public internal(set) var editMedia: OutgoingFile?
    var editMediaAsFile = false
    /// The edited message's text is over its photo or video.
    public internal(set) var editCaptionAbove = false
    /// The preview of the text's link.
    public let link: ComposerLink
    /// Called with the text to put in the composer when editing starts, and with nil when it ends without sending.
    public var onEditDraft: ((FormattedText?) -> Void)?
    /// The in-chat search, nil when its row is closed (ChatFind.swift).
    public internal(set) var search: ChatFind?
    var searchGeneration = 0
    /// The chat to search and the topic in it: a post's comments live in another chat. The open chat when nil.
    public var searchPlace: (() -> (chat: Int64, topic: [String: Any]?)?)?
    /// Puts a text in the search field.
    public var searchField: ((String) -> Void)?
    /// The search row opened, by whichever way: its field takes the typing.
    public var onSearchOpen: (() -> Void)?
    /// The search row's calendar button.
    public var onSearchCalendar: (() -> Void)?
    /// The chat's search takes a tag of Saved Messages, or lets it go: the history shows that tag's messages.
    public var onSearchTag: ((ChatFind.Tag?) -> Void)?
    /// Whether the chat info panel shows, and what TDLib told about the chat.
    public internal(set) var infoShown = false
    var fullInfo: TDObject?
    var extraInfo: TDObject?
    /// The pinned message and the video chat beside and under the title (ChatHeaderPanels.swift).
    public let panels = ChatHeaderPanels()

    public init(account: Account, avatars: Avatars, strings: Strings) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
        link = ComposerLink(account: account)
        link.onChange = { [weak self] in self?.accessoryChanged() }
        link.onAnswer = { [weak self] in self?.updateLink() }
        field.onChange { [weak self] _ in self?.updateLink() }
    }

    public func updateLink() {
        let caption = editing.flatMap { id in shownMessages().first { $0.id == id } }.map(Self.isCaption) == true || editMedia != nil
        link.update(field.content, secret: isSecret, allowed: writeChatId != nil && !caption && takesLinkPreviews && !isHidden)
    }

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("chatPane.header") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.emitters[id] = emit
            emit(self.header())
            return { [weak self] in self?.emitters.removeValue(forKey: id) }
        }
        libraries.implementAction("chatPane.send") { [weak self] _, call in
            self?.submit()
            call.reply()
        }
        libraries.implementAction("chatPane.attach") { [weak self] _, call in
            self?.onAttach?()
            call.reply()
        }
        installActions(into: libraries)
        installPanels(into: libraries)
    }

    /// Called around a switch to another chat: while the old chat's reply and edit are still set, and after the new
    /// one's took their place (drafts, reading, typing: branch mac6-reading).
    public var onWillSwitch: (() -> Void)?
    public var onSwitch: ((Int64?) -> Void)?
    /// A bot's start parameter waiting for the click on Start (prepareStart).
    var pendingStart: (chat: Int64, parameter: String)?

    public func show(_ chatId: Int64?) {
        // Opening the chat whose topic is shown leaves the topic: the history shows the whole chat then.
        let changed = chatId != self.chatId || place != nil
        if changed { onWillSwitch?() }
        self.chatId = chatId
        if changed { pendingStart = nil; resetForChat(); onSwitch?(chatId); loadPanels(); loadState() }
        update()
    }

    public func update() {
        let value = header()
        for emit in emitters.values { emit(value) }
        publishComposer()
    }

    func header() -> Value {
        guard let chatId, let chat = account.store.chats[chatId] else { return .record(["open": .bool(false)]) }
        let isSelf = chatId == account.store.myId
        let (status, online) = isSelf ? ("", false) : self.status(chat)
        let title = isSelf ? strings("Peer.SavedMessages") : chat.title
        var fields: [String: Value] = [
            "open": .bool(true),
            "pw": .double(titleContentWidth(chat)),
            "title": .string(title),
            "status": .string(status),
            "online": .bool(online),
            "avatar": .string(room == nil ? avatars.name(for: chat, size: 36) : ownAvatar(36)),
            "emoji": .string(titleMark(chat).name), "emojiW": .int(titleMark(chat).width),
            "ring": StoryRings.record(account.storyRing(chatId)),
            "canSend": .bool(canSend(chat)),
            "secret": .bool(chat.type == "chatTypeSecret"), "facts": .bool(showsSecretFacts(chat)),
            // ChatHeaderBubblesView shows .call for a private chat with a person (not a bot, not yourself).
            "room": .bool(room != nil), "canCall": .bool(!isSelf && room == nil && chat.userId.map { account.store.users[$0]?.type != "userTypeBot" } ?? false),
        ]
        fields["act"] = isSelf ? ChatTitleActivityRecord.off : activityValue(chat)
        // The title's width, the pinned message and the video chat (ChatHeaderPanels.swift).
        fields.merge(panelFields()) { _, panel in panel }
        return .record(fields)
    }

    /// Whether the open chat's topics are shown at its right; nil: it has none, and no button for them.
    public var forumButton: ((Int64) -> Bool?)?
    public var onForumButton: (() -> Void)?

    /// What people are doing in a chat right now, shown in place of the status (branch mac6-reading).
    public var activity: ((ChatSummary) -> ChatActivityText?)?
    /// The accent colour, as "#rrggbbaa".
    public var activityColor: () -> String = { "#ffffffff" }
    static let activityFont = LoomShapedFont.systemFont(ofSize: 13)

    func activityValue(_ chat: ChatSummary) -> Value {
        guard let activity = activity?(chat) else { return ChatTitleActivityRecord.off }
        return ChatTitleActivityRecord.value(activity, color: activityColor(), textWidth: Self.width(activity.text, Self.activityFont))
    }

    static let titleFont = LoomShapedFont.systemFont(ofSize: 13, weight: .medium)
    static let statusFont = LoomShapedFont.systemFont(ofSize: 11)

    /// One line's width, as the header's `Text` will draw it.
    static func width(_ text: String, _ font: LoomShapedFont) -> CGFloat {
        let length = text.utf16.count
        guard length > 0 else { return 0 }
        // Folder names, buttons and titles are asked for again with every update of a list.
        let key = WidthKey(text: text, font: font), keeps = length <= 64 && Thread.isMainThread
        if keeps, let known = widths[key] { return known }
        let width = shapedWidth(text, length, font)
        if keeps {
            if widths.count >= 2000 { widths.removeAll(keepingCapacity: true) }
            widths[key] = width
        }
        return width
    }
    private struct WidthKey: Hashable { let text: String, font: LoomShapedFont }
    private nonisolated(unsafe) static var widths: [WidthKey: CGFloat] = [:]

    private static func shapedWidth(_ text: String, _ length: Int, _ font: LoomShapedFont) -> CGFloat {
        let shaper = LoomTextShaper(runs: [LoomTextRun(text: text, style: LoomTextStyle(font: font, ink: .color(LoomCGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))))])
        return ceil(shaper.line(from: 0, count: length).trimmedWidth)
    }

    /// Whether the user can post here: a channel's administrators with that right, and members a group lets send something.
    func canSend(_ chat: ChatSummary) -> Bool {
        if isBroadcast(chat) {
            let status = memberStatus(chat)
            return status?.type == "chatMemberStatusCreator" || status?.object("rights")?.bool("can_post_messages") == true
        }
        return !["chatTypeBasicGroup", "chatTypeSupergroup"].contains(chat.type) || permissions(chat).canSendSomething
    }

    /// The status line under the title, as the Mac's chat header words it (PeerStatus.swift).
    func status(_ chat: ChatSummary) -> (String, Bool) {
        let type = chat.raw.object("type")
        switch type?.type {
        case "chatTypePrivate", "chatTypeSecret":
            let userId = type?.int("user_id") ?? chat.userId ?? 0
            if account.store.users[userId]?.type == "userTypeBot" { return (strings("Presence.bot"), false) }
            return PeerStatus.presence(account.store.statuses[userId], strings: strings)
        case "chatTypeBasicGroup":
            let count = account.store.memberCounts["b\(type?.int("basic_group_id") ?? 0)"] ?? 0
            return (PeerStatus.members(count, online: account.store.onlineCounts[chat.id] ?? 0, channel: false, strings: strings), false)
        case "chatTypeSupergroup":
            let count = account.store.memberCounts["s\(type?.int("supergroup_id") ?? 0)"] ?? 0
            let channel = type?.bool("is_channel") == true
            return (PeerStatus.members(count, online: account.store.onlineCounts[chat.id] ?? 0, channel: channel, strings: strings), false)
        default:
            return ("", false)
        }
    }
}

extension String {
    public func replacingFirst(_ token: String, with value: String) -> String {
        guard let range = range(of: token) else { return self }
        return replacingCharacters(in: range, with: value)
    }
}
