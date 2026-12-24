import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// Telegram for macOS's story viewer (packages/StoriesUI, StoryModalController): the window dimmed, one story of 360 ×
/// 640 fitted between them, its progress segments, header, caption and areas (the Mac's stories.viewer.loom,
/// stories.viewer.chrome.loom and stories.viewer.input.loom), and the picture, video, caption text and reply field in
/// two documents of ours (alkugram.story.stage.loom, alkugram.story.over.loom).
///
/// What reaches Telegram: `getStory` and file downloads (reads), and openStory / closeStory only while
/// `marksStoriesOpen` (they tell the author; a headless shot clears it). Replies and reactions are written in full but
/// go out only while `allowsSending`, which shots leave off; in demo mode they stay on this computer.
public final class StoryViewer {
    let account: Account
    let avatars: Avatars
    let strings: Strings
    let texts: HostTexts
    public var loadsFromServer = true
    public var marksStoriesOpen = true
    public var allowsSending = false
    public var scale: CGFloat = 2

    public var onOpen: ((Bool) -> Void)?
    /// Sets a state of the chrome document.
    public var onChrome: ((String, Value) -> Void)?
    public var onInput: ((Value) -> Void)?
    public var onStage: ((Value) -> Void)?
    public var onOver: ((Value) -> Void)?
    /// The story's and the input bar's frames changed.
    public var onLayout: ((Layout) -> Void)?
    public var onClearDraft: (() -> Void)?
    /// The reply field takes or loses the keyboard.
    public var onFocus: ((Bool) -> Void)?
    /// A menu asked for at a point of the window.
    public var onMenu: ((StoryItem, CGPoint) -> Void)?
    /// The music's name was clicked.
    public var onMusic: ((StoryItem, CGPoint) -> Void)?
    /// Something to do with a story: "viewers", "delete", "share", "repost", "attach"… (StoryPosting+Host.swift).
    public var onManage: ((_ what: String, _ item: StoryItem) -> Void)?
    public var isFieldFocused: (() -> Bool)?
    public var isMenuOpen: (() -> Bool)?
    public var onOpenChat: ((Int64, Int64?) -> Void)?
    public var onOpenInfo: ((Int64) -> Void)?
    public var onOpenURL: ((String) -> Void)?
    /// A custom emoji's layer by its id, and its first frame (called again when the file has come).
    public var onCustomEmoji: ((String) -> LoomHostedLayer?)?
    public var customStill: ((Int64, @escaping () -> Void) -> LoomCGImage?)?
    /// A link in the caption (MessageText's target).
    public var onOpenTarget: ((String) -> Void)?
    /// The rings changed (a story was seen).
    public var onSeen: (() -> Void)?

    public struct Layout: Equatable {
        public var story: CGRect
        public var input: CGRect
    }

    public private(set) var isOpen = false
    private var groups: [Int64] = []
    private var group = 0
    private var ids: [Int] = []
    private var index = 0
    public var size = CGSize(width: 900, height: 700) { didSet { if size != oldValue, isOpen { publish() } } }

    // Playback: a photo's own clock, a video's.
    private var elapsed = 0.0
    private var started: Double?
    private var seekCount = 0
    private var video: ViewerVideo?
    private var videoShown = false
    public let videoLayer = ViewerVideoLayer()
    private var pauses = Set<String>()
    private var muted = false
    private var ready = false
    private var generation = 0
    private var opened: (chat: Int64, story: Int)?

    private var captionOpen = false
    private var focused = false
    private var draft = ""
    /// A voice or round message for the author is being recorded: the story waits.
    public var isRecording = false {
        didSet {
            guard isRecording != oldValue else { return }
            animated = true
            pause("recording", isRecording)
            publish()
        }
    }
    /// The button records round messages (FastSettings.recordingState).
    public var recordsVideo = false { didSet { if recordsVideo != oldValue, isOpen { publishInput() } } }
    /// Whether the button at the end of the field records now.
    public var offersRecording: Bool { isOpen && kind == "reply" && !hasDraft && !panel && !captionOpen }
    private var panel = false
    private var toast: String?
    private var toastCount = 0
    private var links: [String] = []
    private var paths: [String: String] = [:]
    private var pictures: [String: LoomCGImage] = [:]
    private var loading = Set<String>()
    private var emitters: [UUID: (Value) -> Void] = [:]
    private var animated = false

    static let titleFont = LoomShapedFont.systemFont(ofSize: 14, weight: .medium)
    static let dateFont = LoomShapedFont.systemFont(ofSize: 11, weight: .medium)
    static let captionFont = LoomShapedFont.systemFont(ofSize: 13)
    static let boldFont = LoomShapedFont.systemFont(ofSize: 13, weight: .bold)
    static let reactions = ["❤", "👍", "👎", "🔥", "🥰", "👏", "😁"]

    public init(account: Account, avatars: Avatars, strings: Strings, texts: HostTexts) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
        self.texts = texts
    }

    // MARK: - Opening

    /// Opens a chat's stories at the first unseen one, or at `story`; `among` are the chats to go on to.
    public func open(_ chatId: Int64, among chats: [Int64]? = nil, story: Int? = nil) {
        if !isOpen, let ask { ask(chatId) { [weak self] in self?.start(chatId, among: chats, story: story) } } else { start(chatId, among: chats, story: story) }
    }

    /// The stories to open are being asked for, or have come: the ring round the photo that was clicked turns.
    public var onLoading: ((Int64, Bool) -> Void)?

    /// Asked before someone's stories open: runs the second argument to open them (AlkuGram's "Watch secretly?").
    public var ask: ((Int64, @escaping () -> Void) -> Void)?

    /// The button that records was pressed by key: it changes between voice and round messages.
    public var onRecordType: (() -> Void)?

    private func start(_ chatId: Int64, among chats: [Int64]?, story: Int?) {
        let list = chats ?? [chatId]
        guard let at = list.firstIndex(of: chatId) else { return }
        if account.stories.active[chatId] == nil, story == nil {
            // In neither list: only its ring's state is known (getChatActiveStories, a read).
            guard loadsFromServer else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onLoading?(chatId, true)
                await self.account.loadStories(chat: chatId)
                self.onLoading?(chatId, false)
                if self.account.stories.active[chatId] != nil { self.start(chatId, among: chats, story: nil) }
            }
            return
        }
        groups = list
        group = at
        isOpen = true
        pauses = []
        animated = false
        onOpen?(true)
        MediaClock.shared.add(self) { [weak self] _ in self?.tick() }
        enterGroup(story: story)
    }

    /// Opens kept stories (the profile's tab), in the order given.
    public func open(_ chatId: Int64, posted: [Int], at story: Int) {
        if !isOpen, let ask { ask(chatId) { [weak self] in self?.start(chatId, posted: posted, at: story) } } else { start(chatId, posted: posted, at: story) }
    }

    private func start(_ chatId: Int64, posted: [Int], at story: Int) {
        guard let place = posted.firstIndex(of: story) else { return }
        groups = [chatId]
        group = 0
        isOpen = true
        pauses = []
        animated = false
        onOpen?(true)
        MediaClock.shared.add(self) { [weak self] _ in self?.tick() }
        ids = posted
        index = place
        show()
    }

    private func enterGroup(story: Int? = nil, last: Bool = false) {
        let chat = groups[group]
        let entry = account.stories.active[chat]
        ids = entry?.stories.map(\.id) ?? story.map { [$0] } ?? []
        guard !ids.isEmpty else { close(); return }
        index = story.flatMap { ids.firstIndex(of: $0) } ?? (last ? ids.count - 1 : entry?.startIndex ?? 0)
        show()
    }

    public func close() {
        guard isOpen else { return }
        isOpen = false
        generation += 1
        stopVideo()
        tellClosed()
        MediaClock.shared.remove(self)
        if focused { onFocus?(false) }
        focused = false
        draft = ""
        onClearDraft?()
        toast = nil
        panel = false
        onOpen?(false)
    }

    public var chatId: Int64 { groups.indices.contains(group) ? groups[group] : 0 }
    var storyId: Int { ids.indices.contains(index) ? ids[index] : 0 }
    public var current: StoryItem? { account.stories.story(chatId, storyId).flatMap(StoryItem.init) }
    var isMine: Bool { chatId == account.store.myId }

    var isChannel: Bool { account.store.chats[chatId]?.raw.object("type")?.bool("is_channel") ?? false }

    // MARK: - Moving

    /// The next story, the next chat's, or the end (StoryListView.next).
    public func next() {
        guard isOpen else { return }
        if index + 1 < ids.count { index += 1; show() } else { nextGroup() }
    }

    /// The previous story, the previous chat's last one, or the first again.
    public func previous() {
        guard isOpen else { return }
        if index > 0 { index -= 1; show() }
        else if group > 0 { group -= 1; enterGroup() }
        else { show() }
    }

    public func nextGroup() {
        guard group + 1 < groups.count else { close(); return }
        group += 1
        enterGroup()
    }

    public func previousGroup() {
        guard group > 0 else { return }
        group -= 1
        enterGroup()
    }

    private func show() {
        generation += 1
        let mine = generation
        stopVideo()
        elapsed = 0
        started = nil
        ready = false
        captionOpen = false
        panel = false
        toast = nil
        pauses.subtract(["caption", "panel", "hold", "seek", "menu"])
        load(chatId, storyId) { [weak self] item in
            guard let self, self.isOpen, self.generation == mine else { return }
            self.tellOpened()
            self.loadMedia(item, shown: true)
            self.publish()
        }
        publish()
        // The one after it, so that it is there when its turn comes.
        if index + 1 < ids.count { load(chatId, ids[index + 1]) { [weak self] in self?.loadMedia($0, shown: false) } }
        else if group + 1 < groups.count, let entry = account.stories.active[groups[group + 1]] {
            load(entry.chatId, entry.stories[entry.startIndex].id) { [weak self] in self?.loadMedia($0, shown: false); self?.publishViewer() }
        }
    }

    // MARK: - Loading (reads)

    private func load(_ chat: Int64, _ id: Int, _ done: @escaping (StoryItem) -> Void) {
        if let item = account.stories.story(chat, id).flatMap(StoryItem.init) { done(item); return }
        guard loadsFromServer else { return }
        account.client.send(TDObject("getStory", ["story_poster_chat_id": chat, "story_id": id, "only_local": false])) { [weak self] object in
            guard let self, object.type == "story" else { return }
            self.account.stories.insert(object)
            if let item = StoryItem(object) { done(item) }
        }
    }

    static func key(_ item: StoryItem) -> String { "\(item.chatId):\(item.id)" }

    private func loadMedia(_ item: StoryItem, shown: Bool) {
        let key = Self.key(item)
        if case .other = item.media { if shown { begin(item) }; return }
        if paths[key] != nil { if shown { begin(item) }; return }
        guard let file = item.file else { return }
        if let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty {
            paths[key] = path
            if shown { begin(item) }
            return
        }
        guard loadsFromServer, let id = file.int("id") else { return }
        let mine = generation
        account.client.send(TDObject("downloadFile", ["file_id": id, "priority": shown ? 32 : 16, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
            guard let self, let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path") else { return }
            self.paths[key] = path
            // Shown by now, whether it was asked for as the current one or ahead of time.
            guard self.isOpen, self.chatId == item.chatId, self.storyId == item.id, !self.ready, mine <= self.generation else { return }
            self.begin(item)
        }
    }

    /// The story's picture or video is here: its time starts.
    private func begin(_ item: StoryItem) {
        guard !ready else { return }
        ready = true
        if case let .video(_, _, _, _, silent) = item.media, let path = paths[Self.key(item)],
           let player = ViewerVideo(path: path, loop: false, layer: videoLayer) {
            video = player
            videoShown = true
            if silent || muted { player.volume = 0 }
            player.pixelSize = { [weak self] in
                guard let self else { return .zero }
                let frame = self.mediaFrame(item)
                return CGSize(width: frame.width * self.scale, height: frame.height * self.scale)
            }
        }
        resume()
        publish()
    }

    private func stopVideo() {
        video?.stop()
        video = nil
        videoShown = false
    }

    /// Tells TDLib that the story is on screen: its author learns of it. Never in a headless shot; in demo mode the
    /// story is marked as seen here only.
    private func tellOpened() {
        let chat = chatId, id = storyId
        if !loadsFromServer {
            account.stories.markSeen(chat, id)
            onSeen?()
            return
        }
        // Spy Mode: seen on this device only, as the Mac keeps it (AlkuGramStorySpy).
        if AlkuGramSwitch.spyMode.isOn, chat != account.store.myId {
            account.stories.markSeen(chat, id)
            onSeen?()
            return
        }
        guard marksStoriesOpen, opened.map({ $0 != (chat, id) }) ?? true else { return }
        tellClosed()
        opened = (chat, id)
        account.client.send(TDObject("openStory", ["story_poster_chat_id": chat, "story_id": id]))
    }

    private func tellClosed() {
        guard let opened else { return }
        self.opened = nil
        guard marksStoriesOpen, loadsFromServer else { return }
        account.client.send(TDObject("closeStory", ["story_poster_chat_id": opened.chat, "story_id": opened.story]))
    }

    // MARK: - Time

    var duration: Double { video.map { $0.duration > 0 ? $0.duration : 7 } ?? 7 }

    var position: Double {
        if let video { return video.position }
        return elapsed + (started.map { LoomCACurrentMediaTime() - $0 } ?? 0)
    }

    var isRunning: Bool { ready && pauses.isEmpty }

    private func resume() {
        // The stealth mode's countdown.
        if isOpen, placeholder != shownPlaceholder { publishOver() }
        guard isRunning else { return }
        if let video { if !video.playing { video.play() } } else if started == nil { started = LoomCACurrentMediaTime() }
    }

    private func suspend() {
        if let video { if video.playing { video.pause() } }
        else if let started { elapsed += LoomCACurrentMediaTime() - started; self.started = nil }
    }

    public func pause(_ reason: String, _ on: Bool) {
        let was = isRunning
        if on { pauses.insert(reason) } else { pauses.remove(reason) }
        guard was != isRunning else { return }
        isRunning ? resume() : suspend()
        publishProgress()
    }

    public func togglePause() { pause("space", !pauses.contains("space")) }

    /// Moves within the story (the video's segment is a slider).
    public func seek(_ fraction: Double) {
        let to = max(0, min(1, fraction)) * duration
        seekCount += 1
        if let video { video.seek(to) } else { elapsed = to; if started != nil { started = LoomCACurrentMediaTime() } }
        publishProgress()
    }

    private func tick() {
        // Menus do not say when they close.
        if pauses.contains("menu"), isMenuOpen?() == false { pause("menu", false) }
        // Loom reports a search field's focus only, so the reply field is asked.
        if let on = isFieldFocused?(), on != focused { setFocused(on) }
        guard isRunning else { return }
        if let video { if !video.playing || position >= duration { next() } }
        else if position >= duration { next() }
    }

    // MARK: - Keys

    /// The key's name for stories.viewer.loom, whose `key` handler decides what it does; nil for the others.
    public func keyName(_ code: Int) -> String? {
        switch code {
        case 123: return "left"
        case 124: return "right"
        case 125: return "down"
        case 126: return "up"
        case 49: return "space"
        case 51: return "delete"
        default: return nil
        }
    }

    public var isFocused: Bool { focused }
    /// Nothing over the story: no reply being written, no reactions, no caption opened.
    public var isPlain: Bool { !focused && !panel && !captionOpen }

    // MARK: - Events of the documents

    public func stageEvent(_ args: [Value]) {
        switch args.first?.asString {
        case "prev", "next":
            // While something is open over the story a click closes it (StoryModalController).
            if focused { onFocus?(false); setFocused(false); return }
            if panel { setPanel(false); return }
            if captionOpen { toggleCaption(); return }
            args.first?.asString == "prev" ? previous() : next()
        case "area": if args.count > 1, let at = args[1].asInt { openArea(at) }
        default: break
        }
    }

    public func chromeEvent(_ name: String, _ args: [Value]) {
        switch name {
        case "seekStart": pause("seek", true)
        case "seek": if let value = args.first?.asDouble { seek(value) }
        case "seekFinish": pause("seek", false)
        case "author", "date":
            guard let item = current else { return }
            let peer = name == "date" ? item.repostChatId ?? item.chatId : item.chatId
            close()
            onOpenInfo?(peer)
        case "mute":
            guard let video else { return }
            muted.toggle()
            video.volume = muted ? 0 : 0.8
            publishChrome()
        case "more", "rightDown":
            guard let item = current else { return }
            let frame = layout.story
            onMenu?(item, CGPoint(x: frame.maxX - 30, y: frame.minY + 48))
        case "privacy": showPrivacy()
        case "area": if let at = args.first?.asInt { openArea(at) }
        case "music":
            guard let item = current else { return }
            onMusic?(item, CGPoint(x: layout.story.minX + 12, y: layout.story.minY + musicBottom(item) - 24))
        case "captionToggle": toggleCaption()
        case "pauseOverlay": if focused { onFocus?(false); setFocused(false) }
        default: break
        }
    }

    public func inputEvent(_ name: String) {
        switch name {
        case "focus": onFocus?(true)
        case "like": react(current?.chosen == nil ? "❤" : nil)
        case "likePanel": setPanel(!panel)
        case "actionTap": if hasDraft { send(draft) } else { onRecordType?() }
        case "more":
            guard let item = current else { return }
            onMenu?(item, CGPoint(x: layout.input.maxX - 60, y: layout.input.minY - 40))
        case "views", "viewers", "viewsMenu", "delete":
            if let item = current { onManage?(name == "delete" ? "delete" : "viewers", item) }
        case "share", "repost", "attach": if let item = current { onManage?(name, item) }
        default: break
        }
    }

    public func overEvent(_ args: [Value]) {
        let value = args.count > 1 ? args[1] : .null
        switch args.first?.asString {
        case "caption": toggleCaption()
        case "link": if let at = value.asInt, links.indices.contains(at) { openTarget(links[at]) }
        case "draft":
            let had = hasDraft
            draft = value.asString ?? ""
            if had != hasDraft { publishInput() }
        case "send": send(value.asString ?? draft)
        case "react": if let emoji = value.asString { react(emoji) }
        case "reactionsClose": setPanel(false)
        case "toastClose": toast = nil; publishOver()
        default: break
        }
    }

    private var hasDraft: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public func setFocused(_ on: Bool) {
        guard focused != on, isOpen else { return }
        focused = on
        animated = true
        pause("focus", on)
        publish()
    }

    func setPanel(_ on: Bool) {
        guard panel != on else { return }
        panel = on
        pause("panel", on)
        publishViewer()
        publishOver()
    }

    public func toggleCaption() {
        captionOpen.toggle()
        animated = true
        pause("caption", captionOpen)
        publish()
    }

    private func openTarget(_ target: String) {
        if target == "spoiler" { return }
        close()
        // MessageText's targets: "url:<address>", "mention:<name>"…
        onOpenTarget?(target)
    }

    private func openArea(_ at: Int) {
        guard let item = current, item.areas.indices.contains(at) else { return }
        switch item.areas[at].kind {
        case let .reaction(emoji, _, _, _): react(emoji)
        case let .link(url): pause("menu", true); onOpenURL?(url); pause("menu", false)
        case let .location(latitude, longitude, _):
            onOpenURL?("https://maps.google.com/maps?q=\(latitude),\(longitude)")
        case let .message(chat, message): close(); onOpenChat?(chat, message)
        case let .gift(name): close(); onOpenURL?("https://t.me/nft/\(name)")
        case .weather, .other: break
        }
    }

    // MARK: - Reply and reaction

    /// Replies privately with a text (sendMessage with inputMessageReplyToStory).
    public func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let item = current, item.canReply else { return }
        guard mayAct("reply") else { return }
        if loadsFromServer {
            account.client.send(TDObject("sendMessage", [
                "chat_id": item.chatId,
                "reply_to": ["@type": "inputMessageReplyToStory", "story_poster_chat_id": item.chatId, "story_id": item.id],
                "input_message_content": ["@type": "inputMessageText", "text": ["@type": "formattedText", "text": text]],
            ]))
        }
        print("alkugram: story: replied to \(item.chatId):\(item.id)")
        draft = ""
        onClearDraft?()
        onFocus?(false)
        setFocused(false)
        showToast(strings("Story.Tooltip.MessageSent"))
    }

    /// Reacts with an emoji, or takes the reaction back (setStoryReaction).
    public func react(_ emoji: String?) {
        guard let item = current else { return }
        setPanel(false)
        guard mayAct("reaction") else { return }
        if loadsFromServer {
            var request: [String: Any] = ["story_poster_chat_id": item.chatId, "story_id": item.id, "update_recent_reactions": true]
            if let emoji { request["reaction_type"] = MessageReactions.type(emoji) }
            account.client.send(TDObject("setStoryReaction", request))
        }
        // Shown at once; TDLib's updateStory follows.
        if let story = account.stories.story(item.chatId, item.id) {
            var fields = story.fields
            fields["chosen_reaction_type"] = emoji.map { MessageReactions.type($0) }
            account.stories.insert(TDObject(fields))
        }
        print("alkugram: story: \(emoji == nil ? "took back the reaction to" : "reacted to") \(item.chatId):\(item.id)")
        publish()
    }

    /// Whether something may go to the author from here.
    public var mayReply: Bool { !loadsFromServer || allowsSending }

    private func mayAct(_ what: String) -> Bool {
        if mayReply { return true }
        print("alkugram: story: a \(what) is not sent from a shot")
        return false
    }

    // MARK: - Notices

    /// A notice over the story.
    public func showToast(_ text: String) {
        toast = text
        toastCount += 1
        let count = toastCount
        publishOver()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            guard let self, self.toastCount == count, self.toast != nil else { return }
            self.toast = nil
            self.publishOver()
        }
    }

    /// Yours was changed (updateStory): shows it as it is now.
    public func storyChanged(_ chat: Int64, _ id: Int) { if isOpen, chat == chatId, id == storyId { publish() } }

    /// A story is gone: the next one shows, or the viewer closes.
    public func storyDeleted(_ chat: Int64, _ id: Int) {
        guard isOpen, chat == chatId, let at = ids.firstIndex(of: id) else { return }
        ids.remove(at: at)
        if at < index { index -= 1; publish(); return }
        guard at == index else { publish(); return }
        if ids.isEmpty { group + 1 < groups.count ? nextGroup() : close(); return }
        index = min(index, ids.count - 1)
        show()
    }

    /// Where a story's file is, once it is loaded.
    public func path(_ item: StoryItem) -> String? { paths[Self.key(item)] }

    public func showPrivacy() {
        guard let item = current else { return }
        if item.canSetPrivacy { onManage?("privacy", item); return }
        let key: String
        switch item.privacy {
        case .closeFriends: key = "Story.Tooltip.CloseFriends"
        case .contacts: key = "Story.Tooltip.Contacts"
        case .selectedContacts: key = "Story.Tooltip.SelectedContacts"
        case .everyone: return
        }
        let name = account.store.chats[item.chatId].map { StoryStrip.shortTitle($0, account.store) } ?? ""
        showToast(strings(key).replacingOccurrences(of: "%@", with: name).replacingOccurrences(of: "%1$@", with: name).replacingOccurrences(of: "\\n", with: "\n"))
    }

    // MARK: - Pictures

    /// "storyViewer:…": the viewer's buttons and the stories' pictures (`pic:<full|mini>:<chat>:<story>`).
    public func image(_ name: String, icons: IconStore) -> LoomCGImage? {
        if let icon = Self.icons[name] { return icons.image(icon) }
        if name == "storyViewer:prev" {
            if let image = pictures[name] { return image }
            guard let (pixels, w, h) = icons.pixels("icon.story.next") else { return nil }
            var out = pixels
            for y in 0..<h { for x in 0..<w { for c in 0..<4 { out[(y * w + x) * 4 + c] = pixels[(y * w + w - 1 - x) * 4 + c] } } }
            let image = LoomCGImage.bgra(out, width: w, height: h)
            pictures[name] = image
            return image
        }
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count == 5, parts[1] == "pic", let chat = Int64(parts[3]), let id = Int(parts[4]) else { return nil }
        if let image = pictures[name] { return image }
        var image: LoomCGImage?
        if parts[2] == "mini" {
            if let mini = account.stories.story(chat, id).flatMap(StoryItem.init)?.mini, let data = Data(base64Encoded: mini) {
                image = ChatHistoryLibrary.decodePicture([UInt8](data))
            }
        } else if let path = paths["\(chat):\(id)"] {
            if path.hasPrefix("demo:story:") { image = DemoStories.picture(path) }
            else if let data = FileManager.default.contents(atPath: path) { image = ChatHistoryLibrary.decodePicture([UInt8](data)) }
        }
        if pictures.count > 16 { pictures.removeAll() }
        pictures[name] = image
        return image
    }

    /// The Mac documents' image names (StoryViewerLoomLibrary, StoryChromeImages, StoryInputIcon) and our icons.
    static let icons: [String: String] = [
        "storyViewer:next": "icon.story.next", "storyViewer:close": "icon.story.close", "storyViewer:closeHover": "icon.story.closeHover",
        "storyChrome:more": "icon.story.more", "storyChrome:music": "icon.story.music", "storyChrome:muted": "icon.story.muted", "storyChrome:unmuted": "icon.story.unmuted",
        "storyChrome:privacy.closeFriends": "icon.story.closeFriends", "storyChrome:privacy.selectedContacts": "icon.story.selectedContacts",
        "storyChrome:privacy.contacts": "icon.story.contacts", "storyChrome:repost": "icon.story.repostFrom",
        "storyChrome:areaCover.light": "icon.story.areaLight", "storyChrome:areaCover.dark": "icon.story.areaDark",
        "storyChrome:areaShadow": "icon.story.areaShadow",
        "storyInput:icon:viewers": "icon.story.viewers", "storyInput:icon:share": "icon.story.share", "storyInput:icon:repost": "icon.story.repost",
        "storyInput:icon:like": "icon.story.like", "storyInput:icon:more": "icon.story.more", "storyInput:icon:delete": "icon.story.delete",
        "storyInput:icon:likeCount": "icon.story.likeCount", "storyInput:icon:attach": "icon.story.attach",
        "storyInput:icon:voice": "icon.story.voice", "storyInput:icon:video": "icon.story.video", "storyInput:icon:send": "icon.story.send",
    ]

    private func picture(_ item: StoryItem) -> String {
        if case .photo = item.media, paths[Self.key(item)] != nil { return "storyViewer:pic:full:\(Self.key(item))" }
        return item.mini == nil ? "" : "storyViewer:pic:mini:\(Self.key(item))"
    }

    /// `Media` slots drawn here: the video, the reaction on the like button, the areas' emoji and counts.
    public func hostedLayer(_ element: Element) -> LoomHostedLayer? {
        let name = element.style.image
        if name == "story:video" { return videoLayer }
        if name.hasPrefix("storyChrome:custom.") { return onCustomEmoji?(String(name.dropFirst(19))) }
        if name == "storyInput:like" || name.hasPrefix("storyChrome:emoji.") || name.hasPrefix("storyChrome:counter.") {
            let layer = StoryTextHostedLayer { [weak self] in self?.text(name) }
            // The like button's slot stays the same from story to story: it is asked again with every input record.
            if name == "storyInput:like" { likes.append(Weak(value: layer)) }
            return layer
        }
        return nil
    }

    private struct Weak { weak var value: StoryTextHostedLayer? }
    private var likes: [Weak] = []

    private func text(_ name: String) -> StoryTextHostedLayer.Text? {
        guard let item = current else { return nil }
        if name == "storyInput:like", let id = item.chosen.flatMap({ MessageReactions.customId($0) }) {
            return .init(text: "", size: 22, y: 0.5, picture: customStill?(id) { [weak self] in for like in self?.likes ?? [] { like.value?.refresh() } })
        }
        if name == "storyInput:like" { return item.chosen.map { .init(text: Self.emoji($0), size: 22, y: 0.5) } }
        guard let at = name.split(separator: ".").last.flatMap({ Int($0) }), item.areas.indices.contains(at),
              case let .reaction(emoji, count, dark, _) = item.areas[at].kind else { return nil }
        if name.hasPrefix("storyChrome:emoji.") { return .init(text: Self.emoji(emoji), size: 0, y: 0.5) }
        // StoryChromeCounter: under the reaction, 17 points on a 140-point area.
        let width = item.areas[at].width / 100 * Double(layout.story.width)
        return .init(text: count >= 1000 ? Numbers.short(count) : String(count), size: 17 * max(0.01, min(1.8, width / 140)), y: 0.765, bold: true,
                     white: dark)
    }

    /// "❤" drawn as an emoji, not as a text heart.
    static func emoji(_ text: String) -> String { text == "❤" ? "❤\u{fe0f}" : text }

    // MARK: - Geometry

    /// StoryModalController / StoryListView: 360 × 640 fitted into the window less 100 across and 110 down, 20 from the
    /// top; the input bar 50 high, 10 under it, 60 wider while the field has the keyboard.
    public var layout: Layout {
        let f = max(0.1, min((size.width - 100) / 360, (size.height - 110) / 640))
        let w = floor(360 * f), h = floor(640 * f)
        let story = CGRect(x: floor((size.width - w) / 2), y: 20, width: w, height: h)
        let bar = focused || isRecording ? min(w + 60, size.width - 20) : w
        return Layout(story: story, input: CGRect(x: floor((size.width - bar) / 2), y: story.maxY + 10, width: bar, height: 50))
    }

    /// The media in the story: portrait media fill it, others fit in it.
    private func fills(_ w: Double, _ h: Double) -> Bool { w > 0 && h > 0 && w / h < 0.65 }

    func mediaFrame(_ item: StoryItem) -> CGRect {
        let box = layout.story.size
        guard case let .video(_, w, h, _, _) = item.media, w > 0, h > 0 else { return CGRect(origin: .zero, size: box) }
        let fx = box.width / CGFloat(w), fy = box.height / CGFloat(h)
        let f = fills(w, h) ? max(fx, fy) : min(fx, fy)
        let fw = CGFloat(w) * f, fh = CGFloat(h) * f
        return CGRect(x: floor((box.width - fw) / 2), y: floor((box.height - fh) / 2), width: fw, height: fh)
    }

    // MARK: - Records

    public func publish() {
        guard isOpen else { return }
        onLayout?(layout)
        publishViewer()
        publishStage()
        publishChrome()
        publishInput()
        publishOver()
        animated = false
    }

    private func num(_ value: CGFloat) -> Value { .double(Double(value)) }

    private func preview(_ at: Int) -> Value {
        guard groups.indices.contains(at), let chat = account.store.chats[groups[at]], let entry = account.stories.active[groups[at]] else { return .null }
        let story = entry.stories[entry.startIndex].id
        let item = account.stories.story(entry.chatId, story).flatMap(StoryItem.init)
        if let item, paths[Self.key(item)] == nil, let path = item.file?.object("local"), path.bool("is_downloading_completed") { paths[Self.key(item)] = path.string("path") }
        return .record(["peerId": .string(String(entry.chatId)), "title": .string(chat.title), "avatar": .string(avatars.name(for: chat, size: 40)),
                        "mediaKey": .string(item.map(picture) ?? "")])
    }

    /// `storyViewer.state()` of stories.viewer.loom.
    func viewerState() -> Value {
        let layout = self.layout
        return .record([
            "ready": .bool(isOpen), "viewportWidth": num(size.width), "viewportHeight": num(size.height),
            "contentX": num(layout.story.minX), "contentY": num(layout.story.minY), "contentWidth": num(layout.story.width),
            "contentHeight": num(layout.story.height), "storyBottom": num(layout.story.maxY),
            "hasNextGroup": .bool(group + 1 < groups.count), "hasPrevGroup": .bool(group > 0),
            "hasNextSlice": .bool(index + 1 < ids.count), "hasPrevSlice": .bool(index > 0),
            "hasOverlay": .bool(focused || panel), "inTransition": .bool(false), "isNotMainScreen": .bool(false),
            "hasModal": .bool(false), "hasOverlayModal": .bool(false),
            // The quick reactions are drawn over the story (alkugram.story.over.loom); 0 × 0 keeps the document's own away.
            "hasReactions": .bool(panel), "reactionsWidth": .double(0), "reactionsHeight": .double(0),
            "hasLikePanel": .bool(false), "likesWidth": .double(0), "likesHeight": .double(0),
            "isInputFocused": .bool(focused), "isTextEmpty": .bool(!hasDraft), "isReadingText": .bool(captionOpen), "isRecording": .bool(isRecording),
            "isPaused": .bool(!pauses.isEmpty), "isOwnStory": .bool(isMine), "hasInput": .bool(current?.canReply ?? false),
            "isLiveStream": .bool(false), "prevPreview": preview(group - 1), "nextPreview": preview(group + 1),
            "tooltip": .null, "tooltipDismissal": .null, "pendingDelete": .null,
        ])
    }

    func publishViewer() {
        let state = viewerState()
        for emit in emitters.values { emit(state) }
    }

    func publishStage() {
        let story = layout.story.size
        guard let item = current else {
            onStage?(.record(["w": num(story.width), "h": num(story.height), "img": .string(""), "fill": .bool(true), "video": .bool(false), "vx": .double(0),
                              "vy": .double(0), "vw": .double(0), "vh": .double(0), "loading": .bool(true), "note": .string(""), "areas": .list([])]))
            return
        }
        var fill = true
        var unknown = false
        switch item.media {
        case let .photo(_, w, h): fill = fills(w, h)
        case let .video(_, w, h, _, _): fill = fills(w, h)
        case .other: unknown = true
        }
        let frame = mediaFrame(item)
        // Reactions and the weather are the chrome's; the others take clicks here.
        let areas = item.areas.enumerated().compactMap { index, area -> Value? in
            let label: String
            switch area.kind {
            case let .location(_, _, title): label = title ?? strings("StoryView.MediaArea.ViewLocation")
            case let .link(url): label = url
            case .message: label = strings("Chat.Context.ShowMessage", fallback: "Show Message")
            case .gift: label = strings("Story.Widget.OpenGift", fallback: "View Gift")
            default: return nil
            }
            let r = area.rect(width: Double(story.width), height: Double(story.height))
            return .record(["i": .int(index), "x": .double(r.x), "y": .double(r.y), "w": .double(r.width), "h": .double(r.height), "label": .string(label)])
        }
        onStage?(.record([
            "w": num(story.width), "h": num(story.height), "img": .string(videoShown ? "" : picture(item)), "fill": .bool(fill), "video": .bool(videoShown),
            "vx": num(frame.minX), "vy": num(frame.minY), "vw": num(frame.width), "vh": num(frame.height), "loading": .bool(!ready),
            "note": .string(unknown ? strings("Chat.UnsupportedMessage", fallback: "This story is not supported yet.") : ""), "areas": .list(areas),
        ]))
    }

    /// The segments and the running one's clock (StoryChromeProgress).
    func publishProgress() {
        let running = isRunning
        let now = LoomCACurrentMediaTime()
        let fraction = duration > 0 ? min(1, max(0, position / duration)) : 0
        onChrome?("bar", .record(["count": .int(ids.count), "selected": .int(index), "seekable": .bool(video != nil), "value": .double(ready ? fraction : 0)]))
        onChrome?("clock", running ? .record(["duration": .double(duration), "begin": .double(now), "offset": .double(position), "speed": .double(1),
                                              "seek": .int(seekCount)]) : .null)
        publishViewer()
    }

    private func span(_ text: String, _ font: LoomShapedFont, alpha: Double = 1) -> Value {
        HostTexts.span(TextPiece(text, font, RGBA(1, 1, 1, alpha)))
    }

    static func height(_ font: LoomShapedFont) -> CGFloat { ceil(font.ascent + font.descent) }

    /// Cuts a line to a width with "…".
    static func fit(_ text: String, _ font: LoomShapedFont, _ width: CGFloat) -> String {
        guard StoryStrip.measure(text, font) > width else { return text }
        var cut = text
        while !cut.isEmpty, StoryStrip.measure(cut + "…", font) > width { cut.removeLast() }
        return cut + "…"
    }

    public func relativeDate(_ date: Int, now: Int = Int(Date().timeIntervalSince1970)) -> String {
        let past = max(0, now - date)
        func ago(_ key: String, _ count: Int) -> String { strings(key).replacingOccurrences(of: "{date}", with: String(count)) }
        if past < 60 { return strings("Time.justnow") }
        if past < 3600 { return ago(past < 120 ? "Time.agoMinute" : "Time.agoMinutes", past / 60) }
        if past < 86400 { return ago(past < 7200 ? "Time.agoHour" : "Time.agoHours", past / 3600) }
        // stringForFullDate, for a kept story.
        let formatter = DateFormatter()
        formatter.locale = TimeFormat.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(date)))
    }

    func publishChrome() {
        publishProgress()
        let story = layout.story.size
        onChrome?("ui", .record(["hidden": .bool(pauses.contains("hold")), "animated": .bool(true)]))
        onChrome?("pause", .record(["shown": .bool(focused || panel || isRecording), "label": .string(strings("VoiceOver.Common.Close")), "animated": .bool(true)]))
        onChrome?("mute", .record(["image": .string(muted ? "storyChrome:muted" : "storyChrome:unmuted"),
                                   "label": .string(strings(muted ? "VoiceOver.Common.Unmute" : "VoiceOver.Common.Mute"))]))
        guard let item = current else {
            onChrome?("head", .record(["visible": .bool(false)]))
            onChrome?("areas", .record(["animated": .bool(false), "items": .list([])]))
            onChrome?("cap", .record(["on": .bool(false)]))
            onChrome?("music", .record(["on": .bool(false)]))
            return
        }
        onChrome?("music", music(item))
        onChrome?("head", header(item, width: story.width))
        onChrome?("areas", .record(["animated": .bool(false), "items": .list(areaRecords(item))]))
        if let caption = caption(item) {
            onChrome?("cap", .record([
                "on": .bool(true), "revealed": .bool(captionOpen), "animated": .bool(animated), "h": num(caption.height), "y": num(story.height - caption.height),
                "shade": .string(captionOpen ? "#000000E6" : "#00000000"), "media": .string("storyChrome:caption"), "repost": .record(["on": .bool(false)]),
            ]))
        } else {
            onChrome?("cap", .record(["on": .bool(false)]))
        }
    }

    /// Over the caption, or at the story's end.
    private func musicBottom(_ item: StoryItem) -> CGFloat { layout.story.height - (caption(item)?.height ?? 0) - (item.caption.isEmpty ? 12 : 4) }

    /// StoryChromeMusicLayout: 24 high, 280 wide at most.
    private func music(_ item: StoryItem) -> Value {
        guard let music = item.music else { return .record(["on": .bool(false)]) }
        let medium = LoomShapedFont.systemFont(ofSize: 12, weight: .medium), plain = LoomShapedFont.systemFont(ofSize: 12)
        let title = Self.fit(music.title, medium, 150), artist = Self.fit(music.performer, plain, 100)
        let titleX = 8 + 16 + 4.0, dotX = titleX + Double(ceil(StoryStrip.measure(title, medium))), artistX = dotX + Double(ceil(StoryStrip.measure(" · ", plain)))
        let end = artist.isEmpty ? dotX : artistX + Double(ceil(StoryStrip.measure(artist, plain))), y = Double((24 - Self.height(plain)) / 2)
        return .record([
            "on": .bool(true), "x": .double(12), "y": num(musicBottom(item) - 24), "w": .double(min(280, end + 8)), "h": .double(24), "label": .string(artist.isEmpty ? music.title : music.title + ", " + music.performer),
            "iconX": .double(8), "iconY": .double(4), "iconW": .double(16), "iconH": .double(16),
            "titleX": .double(titleX), "titleY": .double(y), "titleSpans": .list([span(title, medium)]), "artist": .bool(!artist.isEmpty),
            "dotX": .double(dotX), "dotY": .double(y), "dotSpans": .list([span(" · ", plain, alpha: 0.7)]), "artistX": .double(artistX), "artistY": .double(y), "artistSpans": .list([span(artist, plain, alpha: 0.7)]),
        ])
    }

    private func areaRecords(_ item: StoryItem) -> [Value] {
        let story = layout.story.size
        return item.areas.enumerated().compactMap { index, area -> Value? in
            let r = area.rect(width: Double(story.width), height: Double(story.height))
            let w = r.width, h = r.height
            var fields: [String: Value] = [
                "index": .int(index), "id": .string("area\(Self.key(item)).\(index)"), "x": .double(r.x), "y": .double(r.y), "w": .double(w), "h": .double(h),
                "rotation": .double(area.rotation),
            ]
            switch area.kind {
            case let .reaction(emoji, count, dark, flipped):
                // StoryChromeAreaGeometry.cover and .sticker.
                let side = floor(min(w, h) * 0.65)
                fields["kind"] = .string("reaction")
                fields["flip"] = .double(flipped ? -1 : 1)
                fields["cover"] = .string(dark ? "storyChrome:areaCover.dark" : "storyChrome:areaCover.light")
                fields["bx"] = .double(w * -0.05); fields["by"] = .double(h * -0.08)
                fields["bw"] = .double(w * 1.07); fields["bh"] = .double(h * 1.09)
                fields["sticker"] = .string(MessageReactions.customId(emoji).map { "storyChrome:custom.\($0)" } ?? "storyChrome:emoji.\(index)")
                fields["sx"] = .double(w * 0.49 - side / 2); fields["sy"] = .double(h * (count > 0 ? 0.42 : 0.47) - side / 2)
                fields["ss"] = .double(side)
                fields["stickerScale"] = .double(count > 0 ? 0.8 : 1)
                fields["counter"] = .string(count > 0 ? "storyChrome:counter.\(index)" : "")
                fields["count"] = .int(count)
            case let .weather(temperature, emoji, color):
                let side = floor(h * 0.71)
                let font = LoomShapedFont.systemFont(ofSize: max(8, h * 0.69), weight: .semibold)
                let label = "\(Int(temperature.rounded()))°C"
                fields["kind"] = .string("weather")
                fields["color"] = .string(RGBA(Double(color >> 16 & 255) / 255, Double(color >> 8 & 255) / 255, Double(color & 255) / 255, Double(color >> 24 & 255) / 255).hex)
                fields["radius"] = .double(min(h / 2, area.radius > 0 ? area.radius * w / 100 : h * 0.17))
                let light = (0.299 * Double(color >> 16 & 255) + 0.587 * Double(color >> 8 & 255) + 0.114 * Double(color & 255)) / 255 > 0.705
                let text = texts.shape("story:weather.\(index)", [TextPiece(label, font, light ? RGBA(0, 0, 0) : RGBA(1, 1, 1))], maxWidth: 1000)
                fields["spans"] = text.spans
                fields["tx"] = .double(w - Double(text.size.width) - h * 0.2)
                fields["ty"] = .double(((h - Double(text.size.height)) / 2).rounded(.down))
                fields["sticker"] = .string(""); fields["emoji"] = .string(emoji)
                fields["ex"] = .double(h * 0.558 - side / 2); fields["ey"] = .double(floor((h - side) / 2))
                fields["es"] = .double(side); fields["efont"] = .double(side * 0.9)
            default: return nil
            }
            return .record(fields)
        }
    }

    /// StoryChromeHeaderRecord.
    private func header(_ item: StoryItem, width: CGFloat) -> Value {
        let chat = account.store.chats[item.chatId]
        let user = isMine ? account.store.users[item.chatId] : nil
        // Yours has its menu below.
        let hasMore = !isMine
        let hasMuted = video?.sound != nil
        let hasPrivacy = item.privacy != .everyone
        let repost = item.repostName ?? item.repostChatId.flatMap { account.store.chats[$0]?.title }
        var room = width - 24 - 32 - 20
        for on in [hasMore, hasMuted, hasPrivacy] where on { room -= 20 }
        let title = Self.fit(isMine ? strings("Story.Controls.YourStory") : chat?.title ?? "", Self.titleFont, room)
        var date: [(String, Double)] = []
        if let repost, !repost.isEmpty { date += [(Self.fit(repost, Self.dateFont, 100), 1), (" • ", 0.8)] }
        date.append((relativeDate(item.date), 0.8))
        if item.edited { date += [(" • ", 0.8), (strings("Story.Controls.Edited"), 0.8)] }
        let dateText = date.map(\.0).joined()
        // A little more than measured: the document's texts wrap at the box's edge.
        let dateWidth = StoryStrip.measure(dateText, Self.dateFont) + 12, titleWidth = StoryStrip.measure(title, Self.titleFont) + 6
        let dateHeight = Self.height(Self.dateFont)
        let reposted = repost?.isEmpty == false
        let repostWidth: CGFloat = reposted ? 12 : 0
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ extra: [String: Value]) -> Value {
            .record(["x": num(x), "y": num(y), "w": num(w), "h": num(h)].merging(extra) { $1 })
        }
        var edge = width
        func button(_ on: Bool, _ extra: [String: Value]) -> Value {
            if on { edge -= 29 }
            return box(edge, 20, 24, 24, ["on": .bool(on)].merging(extra) { $1 })
        }
        let more = button(hasMore, ["label": .string(strings("VoiceOver.Common.More"))])
        let value: String
        switch item.privacy {
        case .closeFriends: value = strings("StoryPrivacy.CloseFriends")
        case .contacts: value = strings("StoryPrivacy.Contacts")
        case .selectedContacts: value = strings("StoryPrivacy.SelectUsers")
        case .everyone: value = ""
        }
        let privacy = button(hasPrivacy, ["image": .string("storyChrome:privacy.\(item.privacy.rawValue)"), "label": .string(strings("StoryPrivacy.Title.Privacy")),
                                          "value": .string(value)])
        let mutedButton = button(hasMuted, [:])
        let none = box(0, 0, 0, 0, ["on": .bool(false)])
        return .record([
            "visible": .bool(true), "animated": .bool(false),
            "avatar": .string(isMine ? avatars.name(forUser: user, id: item.chatId, size: 32) : chat.map { avatars.name(for: $0, size: 32) } ?? ""), "ring": .string(""),
            "author": box(12, 16, max(titleWidth, dateWidth + repostWidth) + 42, 32, ["label": .string(title), "value": .string(dateText), "dateLabel": .string(repost ?? "")]),
            "title": .record(["x": .double(42), "y": .double(0), "spans": .list([span(title, Self.titleFont)])]),
            "date": box(42, 32 - dateHeight, dateWidth + (reposted ? repostWidth + 3 : 0), dateHeight, [
                "on": .bool(true), "press": .bool(item.repostChatId != nil), "swallow": .bool(reposted && item.repostChatId == nil),
                "tx": num(reposted ? repostWidth + 3 : 0), "ty": .double(0), "spans": .list(date.map { span($0.0, Self.dateFont, alpha: $0.1) }),
            ]),
            "live": none,
            "repost": box(0, floor((dateHeight - 16) / 2), repostWidth, 16, ["on": .bool(reposted), "iconX": .double(0), "iconY": .double(2), "iconW": .double(12),
                                                                             "iconH": .double(12), "avatar": .string(""), "avatarX": .double(0), "avatarY": .double(0)]),
            "byline": box(0, 0, 0, 0, ["on": .bool(false), "avatar": .string(""), "avatarX": .double(0), "avatarY": .double(0), "nameX": .double(0),
                                       "nameY": .double(0), "spans": .list([])]),
            "more": more, "privacy": privacy, "muted": mutedButton,
        ])
    }

    private struct Caption {
        var shaped: HostTexts.Shaped
        var line: CGFloat
        /// The block's height: the visible text and 20.
        var height: CGFloat
        var visible: CGFloat
        var overflows: Bool
        var moreWidth: CGFloat
    }

    /// StoryCaptionHostView: two lines until opened, then up to 208 points.
    private func caption(_ item: StoryItem) -> Caption? {
        guard !item.caption.isEmpty else { return nil }
        let width = layout.story.width - 20
        var style = MessageText(palette: Palette.builtIn("dark")!, incoming: true, font: Self.captionFont, copyLabel: "")
        let white = RGBA(1, 1, 1)
        style.text = white; style.link = white; style.code = white; style.pre = white; style.block = white
        let full = style.pieces(item.caption, entities: item.entities)
        let more = StoryStrip.measure(strings("StoryItem.Text.ShowMore"), Self.boldFont)
        let shaped = texts.shape("story:caption", full, maxWidth: width)
        let overflows = shaped.lines > 2
        let line = floor(Self.captionFont.ascent + Self.captionFont.descent)
        let two = 2 * (line + floor(line * 0.12))
        guard overflows, !captionOpen else {
            let visible = min(208, shaped.size.height)
            return Caption(shaped: shaped, line: line, height: visible + 20, visible: visible, overflows: overflows, moreWidth: more)
        }
        // The second line ends short of "Show More": the longest beginning that takes two lines beside it.
        let plain = Array(item.caption.replacingOccurrences(of: "\n", with: " "))
        var low = 0, high = plain.count
        var best = shaped
        while low < high {
            let mid = (low + high + 1) / 2
            let candidate = String(plain[0..<mid]).trimmingCharacters(in: .whitespaces) + "…"
            let trial = texts.shape("story:caption:short", [TextPiece(candidate, Self.captionFont, white)], maxWidth: width)
            if trial.lines < 2 || (trial.lines == 2 && trial.lastLine <= width - more - 10) { low = mid; best = trial } else { high = mid - 1 }
        }
        // Registered again: the last trial may not be the best one.
        best = texts.shape("story:caption:short", [TextPiece(String(plain[0..<low]).trimmingCharacters(in: .whitespaces) + "…", Self.captionFont, white)], maxWidth: width)
        return Caption(shaped: best, line: line, height: two + 20, visible: two, overflows: true, moreWidth: more)
    }

    func publishOver() {
        guard isOpen else { return }
        shownPlaceholder = placeholder
        let layout = self.layout
        let story = layout.story
        var cap: Value = .record(["on": .bool(false)])
        links = []
        if let item = current, let caption = caption(item) {
            links = caption.shaped.links.map(\.target)
            cap = .record([
                "on": .bool(true), "spans": caption.shaped.spans, "tw": num(story.width - 20), "th": num(caption.shaped.size.height), "h": num(caption.height),
                "vh": num(caption.visible), "more": .bool(caption.overflows && !captionOpen), "moreW": num(caption.moreWidth), "open": .bool(captionOpen),
                "moreY": num(caption.visible / 2),
                "links": .list(caption.shaped.links.enumerated().map { index, link in
                    .record(["i": .int(index), "x": num(link.rect.minX), "y": num(link.rect.minY), "w": num(link.rect.width), "h": num(link.rect.height)])
                }),
            ])
        }
        let bar = layout.input
        onOver?(.record([
            "w": num(size.width), "h": num(size.height), "x": num(story.minX), "y": num(story.minY), "sw": num(story.width), "sh": num(story.height), "cap": cap,
            "field": .record(["on": .bool(kind == "reply"), "x": num(bar.minX + 50), "y": num(bar.minY), "w": num(bar.width - 150), "h": num(bar.height), "ph": .string(placeholder)]),
            "reactions": panel ? .list(Self.reactions.map { .string(Self.emoji($0)) }) : .null,
            "toast": toast.map { .record(["text": .string($0)]) } ?? .null,
        ]))
    }

    /// In the stealth mode the field counts its time down.
    private var placeholder: String {
        let left = account.stories.stealth.left()
        return left > 0 ? strings("Story.StealthMode.Placeholder").replacingOccurrences(of: "%@", with: StoryStealth.text(left)) : strings("Story.Input.Placeholder")
    }
    private var shownPlaceholder = ""

    /// StoryInputFactory: which bar the story has.
    private var kind: String {
        guard let item = current else { return "" }
        return isMine ? "mine" : isChannel ? "channel" : item.canReply ? "reply" : "unavailable"
    }

    func publishInput() {
        let item = current
        let bar = layout.input
        func icon(_ name: String, _ side: Double) -> Value { .record(["name": .string(name.isEmpty ? "" : "storyInput:icon:" + name), "w": .double(side), "h": .double(side)]) }
        let none = icon("", 0)
        var reactionIcons: [String: Value] = [:]
        for name in ["like", "likePressed", "emoji", "emojiPressed", "stickers", "stickersPressed"] { reactionIcons[name] = icon("like", 30) }
        let sends = hasDraft, voice = recordsVideo ? "video" : "voice"
        let action: Value = .record([
            "x": num(bar.width - 50), "y": .double(0), "w": .double(50), "h": .double(50), "key": .string(sends ? "text" : recordsVideo ? "empty.video" : "empty.voice"), "glass": .bool(false),
            "tint": .string(""), "label": .string(strings(sends ? "VoiceOver.Chat.Send" : recordsVideo ? "VoiceOver.Chat.RecordModeVideoMessage" : "VoiceOver.Chat.RecordModeVoiceMessage")), "tooltip": .string(""),
            "icon": sends ? icon("send", 25) : icon(voice, 30), "press": sends ? icon("send", 25) : icon(voice, 30), "dyn": none,
            "paid": .record(["on": .bool(false), "w": .double(0), "price": .string(""), "bg": .string(""), "fg": .string(""), "star": none]),
        ])
        let own = item?.chosen != nil
        likes.removeAll { $0.value == nil }
        for like in likes { like.value?.refresh() }
        onInput?(.record([
            "kind": .string(kind), "ready": .bool(item != nil), "reactionIcons": .record(reactionIcons), "notice": .record(["w": .double(0), "h": .double(0)]),
            "live": .null,
            "mine": .record([
                "hasStory": .bool(item != nil), "seenCount": .int(item?.views ?? 0), "reactedCount": .int(item?.reactions ?? 0), "avatars": .string(""),
                "avatarsW": .double(0), "more": icon("more", 24), "delete": icon("delete", 24), "likeIcon": icon("likeCount", 14),
            ]),
            "channel": .record([
                "hasStory": .bool(item != nil), "seenCount": .int(item?.views ?? 0), "reactedCount": .int((item?.reactions ?? 0) + (own ? 1 : 0)),
                "forwardCount": .int(item?.forwards ?? 0), "decimalSeparator": .string(TimeFormat.locale.decimalSeparator ?? "."),
                "sharable": .bool(item?.canForward ?? false), "hasOwnReaction": .bool(own), "hasReaction": .bool(own), "wideInput": .bool(false),
                "emojiState": .int(0), "viewsIcon": icon("viewers", 24), "share": icon("share", 30), "repost": icon("repost", 30),
            ]),
            "reply": .record([
                "w": num(bar.width), "h": num(bar.height), "barH": num(bar.height), "top": .double(0), "bg": .string("#00000099"),
                "attach": .record(["x": .double(0), "y": .double(0), "icon": icon("attach", 30), "press": icon("attach", 30)]),
                "field": .record(["x": .double(50), "y": .double(0), "w": num(bar.width - 150), "h": num(bar.height)]),
                "like": .record(["x": num(bar.width - 100), "y": .double(0), "hasReaction": .bool(own), "wideInput": .bool(false), "emojiState": .int(0)]),
                "action": action,
            ]),
        ]))
    }

    // MARK: - storyViewer (stories.viewer.loom)

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("storyViewer.state") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.emitters[id] = emit
            emit(self.viewerState())
            return { [weak self] in self?.emitters[id] = nil }
        }
        func action(_ name: String, _ body: @escaping (StoryViewer, [Value]) -> Void) {
            libraries.implementAction("storyViewer." + name) { [weak self] args, call in
                if let self { body(self, args) }
                call.reply()
            }
        }
        action("previous") { viewer, _ in viewer.panel ? viewer.setPanel(false) : viewer.previous() }
        action("next") { viewer, _ in viewer.panel ? viewer.setPanel(false) : viewer.next() }
        action("prevGroup") { viewer, _ in viewer.previousGroup() }
        action("nextGroup") { viewer, _ in viewer.nextGroup() }
        action("resetInput") { viewer, _ in viewer.onFocus?(false); viewer.setFocused(false) }
        action("closeReactions") { viewer, _ in viewer.setPanel(false) }
        action("stopReadingText") { viewer, _ in if viewer.captionOpen { viewer.toggleCaption() } }
        // `isLongRelease` comes with the key going up, which Linux does not report here: a press toggles.
        action("toggleSpacePause") { viewer, args in if args.first?.isTruthy != true { viewer.togglePause() } }
        action("prepareClose") { viewer, _ in DispatchQueue.main.async { viewer.close() } }
        for name in ["closeLikePanel", "closeTooltip", "releaseTooltip", "openTooltipChat", "openTooltipLink", "stopRecording", "requestDelete",
                     "showDeleteConfirmation", "confirmDelete", "showViewers", "startRecordingShortcut", "zoom", "formatInput"] {
            action(name) { _, _ in }
        }
    }
}

/// The viewer's views, bottom to top: the window's own document, the story, its chrome, the input bar and what lies over
/// them.
public final class StoryViewerHost: LoomCoreView {
    let viewer: LoomCoreView, stage: LoomCoreView, chrome: LoomCoreView, input: LoomCoreView, over: LoomCoreView
    public var onSize: ((CGSize) -> Void)?
    public var layout: StoryViewer.Layout? { didSet { if layout != oldValue { layoutViews() } } }

    public init(viewer: LoomCoreView, stage: LoomCoreView, chrome: LoomCoreView, input: LoomCoreView, over: LoomCoreView) {
        (self.viewer, self.stage, self.chrome, self.input, self.over) = (viewer, stage, chrome, input, over)
        super.init(frame: .zero)
        for view in [viewer, stage, chrome, input, over] { addSubview(view) }
        // The header's and the caption's shades end with the story's rounded corners.
        chrome.layer?.cornerRadius = 10
        chrome.layer?.masksToBounds = true
    }

    public required init?(coder: NSCoder) { nil }

    public override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        layoutViews()
        onSize?(newSize)
    }

    func layoutViews() {
        viewer.frame = bounds
        over.frame = bounds
        guard let layout else { return }
        stage.frame = layout.story
        chrome.frame = layout.story
        input.frame = layout.input
    }
}

/// A line of text (an emoji mostly) centred in a `Media` slot.
final class StoryTextHostedLayer: LoomHostedLayer {
    struct Text: Equatable {
        var text: String
        /// 0: as large as the slot.
        var size: Double
        /// Where its middle is, as a part of the slot's height.
        var y: Double
        var bold = false
        var white = true
        /// Instead of the text: a custom emoji.
        var picture: LoomCGImage?

        static func == (a: Text, b: Text) -> Bool {
            a.text == b.text && a.size == b.size && a.y == b.y && a.bold == b.bold && a.white == b.white && a.picture === b.picture
        }
    }

    private let drawn = StoryTextLayer()
    private let text: () -> Text?
    var layer: LoomCALayer { drawn }

    init(_ text: @escaping () -> Text?) { self.text = text }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        drawn.contentsScale = scale
        refresh()
    }

    func refresh() {
        let next = text()
        if next != drawn.text { drawn.text = next; drawn.setNeedsDisplay() }
    }
}

final class StoryTextLayer: LoomCALayer {
    var text: StoryTextHostedLayer.Text?

    override init() {
        super.init()
        needsDisplayOnBoundsChange = true
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { nil }

    override func action(forKey event: String) -> LoomCAAction? { NSNull() }

    override func draw(in ctx: LoomCGContext) {
        guard let text else { return }
        // Glyphs stand up in a context whose y grows upwards.
        if contentsAreFlipped() {
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        let size = text.size > 0 ? CGFloat(text.size) : bounds.height * 0.8
        if let picture = text.picture {
            ctx.draw(picture, in: CGRect(x: (bounds.width - size) / 2, y: bounds.height * CGFloat(1 - text.y) - size / 2, width: size, height: size))
            return
        }
        let font = LoomShapedFont.systemFont(ofSize: size, weight: text.bold ? .bold : .regular)
        let ink: RGBA = text.white ? RGBA(1, 1, 1) : RGBA(0, 0, 0)
        let line = LoomTextLine(text.text, style: LoomTextStyle(font: font, ink: .color(ink.loom)))
        let middle = bounds.height * CGFloat(1 - text.y)
        ctx.textPosition = CGPoint(x: (bounds.width - line.trimmedWidth) / 2, y: middle - (font.ascent - font.descent) / 2)
        line.draw(in: ctx)
    }
}
