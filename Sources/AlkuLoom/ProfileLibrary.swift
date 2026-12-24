import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// A person's, group's or channel's profile in the column at the chat's right: what TDLib says about it, page by page.
/// The page is the Mac's own peer.info.page.loom (its records: ProfileRows.swift), the shared media under it the Mac's
/// peermedia.photos, peermedia.list, peerinfo.groupmembers, profile.groupsincommon, channel.similar and
/// peerinfo.similarbots (ProfileMedia.swift), put together by ProfileColumnView. Everything asked here is a read; what
/// changes the server goes to the host (`onAction`).
public final class ProfileLibrary {
    let account: Account
    let avatars: Avatars
    let strings: Strings
    let history: ChatHistoryLibrary
    /// The page's texts, laid out here as the Mac does (its rows need their sizes).
    public let texts = HostTexts()
    /// The theme's colours; the page's own are `palette()` (ProfileLook.swift).
    let appPalette: () -> Palette
    /// The colours of a coloured profile.
    var look: ProfileLook?
    var sources: [String: [UUID: (Value) -> Void]] = [:]
    /// The column that shows the profile; told when something changed.
    public weak var column: ProfileColumnView?

    /// The column's width (the grid's columns and the buttons' row follow it).
    public var width: Double = 380 { didSet { if width != oldValue { publish() } } }

    /// The column's height, the photo opened to the column's width, and how far it is open (0…1) while that moves.
    var viewport = 0.0
    var isPhotoOpen = false
    var photoOpening = 0.0

    /// A button: (id, chat id). For a person the chat id is their private chat's (TDLib gives it the user's id).
    public var onAction: ((String, Int64) -> Void)?
    public var onClose: (() -> Void)?
    /// Who holds an anonymous number (docs/market.md).
    public var market: MarketDesk?
    public var onCopy: ((String) -> Void)?
    /// A username bought on Fragment was clicked: its window, or the last argument when there is nothing to show.
    public var onCollectible: ((_ username: String, _ owner: Int64, _ otherwise: @escaping () -> Void) -> Void)?
    /// The same for a +888 number.
    public var onCollectibleNumber: ((_ digits: String, _ owner: Int64, _ otherwise: @escaping () -> Void) -> Void)?
    /// A shared-media item: show its message in the chat.
    public var onOpenMessage: ((Int64, Int64) -> Void)?
    public var onOpenLink: ((String) -> Void)?
    /// A photo, video or GIF of the Media tab: the media viewer.
    public var onOpenMedia: ((HistoryMessage) -> Void)?
    /// A song or voice message: plays or pauses it.
    public var onPlay: ((HistoryMessage) -> Void)?
    /// Something of a message's menu: "forward", "select", "delete", "save", "finder", "preview" or "fetch".
    public var onMessage: ((String, HistoryMessage) -> Void)?
    /// A story of the Posts tab: (chat, the tab's stories in order, the one clicked).
    public var onOpenStory: ((Int64, [Int], Int) -> Void)?
    /// The photo in the header was clicked: the photo viewer.
    public var onPhoto: ((Int64) -> Void)?
    /// The Edit button (nil: the profile cannot be edited, no button). Groups and channels are P12's.
    public var editKind: ((ProfileLibrary) -> Bool)?
    /// What plays now, for the rows' marks: (chat, message, playing).
    public var playing: () -> (chatId: Int64, messageId: Int64, on: Bool)? = { nil }

    /// One profile on the stack: the peer (a user id, or a chat id for groups and channels) and whether it was opened
    /// from that chat's own header.
    public struct Entry: Equatable {
        public var peer: Int64
        public var fromChat: Bool
    }
    public private(set) var stack: [Entry] = []
    public var isOpen: Bool { !stack.isEmpty }
    public var current: Entry? { stack.last }

    struct Member: Equatable {
        var id: Int64
        var role: String
        var rank: String
        var joined: Int64 = 0
        var invitedBy: Int64 = 0
    }
    /// Messages of one tab, a page at a time.
    struct Messages {
        var list: [HistoryMessage] = []
        /// `from_message_id` of the next page (0: from the newest).
        var next: Int64 = 0
        var done = false
        var loading = false
        var loaded = false
        var total = 0
    }

    // What TDLib said about the profile on top.
    var user: TDObject?
    public internal(set) var fullInfo: TDObject?
    var group: TDObject?
    var members: [Member] = []
    var membersDone = false
    var membersLoading = false
    var found: [Member] = []
    var foundDone = false
    var counts: [String: Int] = [:]
    public internal(set) var tab = ""
    var items: [String: Messages] = [:]
    var results: [String: Messages] = [:]
    /// The stories kept on the page (getChatPostedToChatPageStories), newest first; the pinned ones lead.
    var stories: [StoryItem] = []
    var commonGroups: [Int64] = []
    var commonDone = false
    var commonLoading = false
    var similar: [Int64] = []
    var similarTotal = 0
    /// What circles the photo (GiftOrbit).
    var pinnedGifts: [TDObject] = []
    /// The stickers of the first gifts, after the Gifts tab\'s title.
    var tabGifts: [TDObject] = []
    /// A sticker's `Media` name, and a gift's window.
    public var stickerName: ((TDObject) -> String)?
    /// A sticker file's path; nil while it is downloaded, and then the closure is called.
    var stickerFile: ((TDObject?, @escaping () -> Void) -> String?)?
    /// Set while gifts can be sent (Stars+Host).
    public var onGift: ((Int64) -> Void)?
    public var onOpenGift: ((_ received: TDObject, _ owner: Int64) -> Void)?
    /// The own wallet's nanograms, when there is one to show; whether a person's profile songs play.
    public var ownBalance: (() -> Int64?)?
    public var isPlayingProfile: (Int64) -> Bool = { _ in false }
    /// The Gifts tab is ProfileGifts' (its page, its menu).
    public var onGifts: (() -> Void)?
    public var onGiftsMenu: (() -> Void)?
    /// Bots' widgets (ProfileWidget.swift), and whether the bot's own page is shown instead of its one.
    weak var widgets: BotWidgets?
    public internal(set) var showsBotInfo = false
    /// The "..." of the Posts tab.
    public var onStoriesMenu: (() -> Void)?
    /// The stories round the photo are being fetched: after 0.2 s the ring turns (PeerInfoHeadRingLoading).
    private(set) var isRingLoading = false
    private var ringRound = 0
    public func setRingLoading(_ chat: Int64, _ loading: Bool) {
        guard chat == mediaChatId ?? userId else { return }
        ringRound += 1
        let round = ringRound
        if !loading {
            if isRingLoading { isRingLoading = false; publishNow() }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.ringRound == round else { return }
            self.isRingLoading = true
            self.publishNow()
        }
    }
    /// Stories of a channel you manage that are only in its archive: the Posts tab leads to them.
    var hasArchivedStories = false
    var loading = false
    public var isLoading: Bool { loading }
    /// The tab picked before the profile was read.
    private var wantedTab = ""
    var searching = false
    public internal(set) var query = ""
    /// Rows open in full: "about", "bio", "note", "hours"; "zone": the hours in the business's own time.
    var expanded: Set<String> = []
    var generation = 0
    var searchGeneration = 0
    var pictures: [Int64: String] = [:]
    var requested = Set<Int64>()
    var tiles: [String: String] = [:]
    var fetching = Set<Int64>()
    private var scheduled = false

    static let page = 100

    public init(account: Account, avatars: Avatars, strings: Strings, history: ChatHistoryLibrary, palette: @escaping () -> Palette) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
        self.history = history
        self.appPalette = palette
    }

    // MARK: - Opening

    /// Shows a profile, replacing the stack: the open chat's (`fromChat`) or a person's.
    public func show(_ peer: Int64, fromChat: Bool) {
        stack = []
        kept = []
        show([Entry(peer: peer, fromChat: fromChat)])
    }

    /// Opens another profile on top (a member of the group shown); Back returns.
    public func push(_ peer: Int64, fromChat: Bool) {
        guard stack.last?.peer != peer else { return }
        show(stack + [Entry(peer: peer, fromChat: fromChat)])
    }

    /// The profiles open one over another, the shown one last. One that was open before comes back as it was left:
    /// its tab, how far it was scrolled, what was loaded.
    public func show(_ entries: [Entry]) {
        guard entries != stack else { return }
        guard !entries.isEmpty else { close(); return }
        var common = 0
        while common < min(entries.count, stack.count), entries[common] == stack[common] { common += 1 }
        if common == entries.count {
            let back = kept[common - 1]
            kept.removeSubrange((common - 1)...)
            stack = entries
            if let back { restore(back) } else { load() }
            return
        }
        if common < stack.count { kept.removeSubrange(common...) } else if common > 0 { kept.append(keep()) }
        kept += Array(repeating: nil, count: entries.count - common - 1)
        stack = entries
        load()
    }

    /// Takes Back itself (true): the app's navigation does (PaneNavigator).
    public var onBack: (() -> Bool)?
    /// Opens a profile from this one, where the app does it.
    public var onProfile: ((Int64) -> Void)?
    func open(_ peer: Int64) { if let onProfile { onProfile(peer) } else { push(peer, fromChat: false) } }

    public func back() {
        guard stack.count > 1 else { close(); return }
        show(Array(stack.dropLast()))
    }

    /// Ends the search in the shared media; false when there was none.
    public func endSearch() -> Bool {
        guard isOpen, searching else { return false }
        setSearching(false)
        return true
    }

    public func close() {
        stack = []
        kept = []
        generation += 1
        publishNow()
        onClose?()
    }

    /// A profile under another one: the Mac keeps its whole controller.
    struct Kept {
        var user, fullInfo, group: TDObject?
        var members: [Member], membersDone: Bool, memberOffset: Int, roles: [Int64: Member], found: [Member], foundDone: Bool
        var counts: [String: Int], tab: String, items: [String: Messages], results: [String: Messages]
        var stories: [StoryItem], hasArchivedStories: Bool, commonGroups: [Int64], commonDone: Bool, similar: [Int64], similarTotal: Int
        var pinnedGifts, tabGifts: [TDObject]
        var showsBotInfo, searching: Bool, query: String, expanded: Set<String>
        var scroll: (page: Double, content: Double)
    }
    /// One for each profile that has another over it.
    private var kept: [Kept?] = []

    /// nil while it still loads: it is read again then.
    private func keep() -> Kept? {
        guard !loading else { return nil }
        func settled(_ all: [String: Messages]) -> [String: Messages] { all.mapValues { var state = $0; state.loading = false; return state } }
        return Kept(user: user, fullInfo: fullInfo, group: group, members: members, membersDone: membersDone, memberOffset: memberOffset, roles: roles, found: found, foundDone: foundDone,
                    counts: counts, tab: tab, items: settled(items), results: settled(results), stories: stories, hasArchivedStories: hasArchivedStories,
                    commonGroups: commonGroups, commonDone: commonDone, similar: similar, similarTotal: similarTotal, pinnedGifts: pinnedGifts, tabGifts: tabGifts,
                    showsBotInfo: showsBotInfo, searching: searching, query: query, expanded: expanded, scroll: column?.scrollState ?? (0, 0))
    }

    private func restore(_ kept: Kept) {
        generation += 1
        searchGeneration += 1
        user = kept.user; fullInfo = kept.fullInfo; group = kept.group; showsBotInfo = kept.showsBotInfo; pinnedGifts = kept.pinnedGifts; tabGifts = kept.tabGifts
        members = kept.members; membersDone = kept.membersDone; membersLoading = false; memberOffset = kept.memberOffset; roles = kept.roles; found = kept.found; foundDone = kept.foundDone
        counts = kept.counts; items = kept.items; results = kept.results; stories = kept.stories; hasArchivedStories = kept.hasArchivedStories
        commonGroups = kept.commonGroups; commonDone = kept.commonDone; commonLoading = false
        similar = kept.similar; similarTotal = kept.similarTotal
        tab = kept.tab; query = kept.query; searching = kept.searching; expanded = kept.expanded
        loading = false; wantedTab = ""
        column?.reset()
        column?.wantedScroll = kept.scroll
        publishNow()
        if shownMessages == nil || tab == ProfileModel.giftsTab.id { loadMore() }
        reloadInfo() // what changed while it was covered
    }

    /// Picks a shared-media tab (or Members).
    public func select(tab id: String) {
        if loading { wantedTab = id; return }
        guard availableTabs.contains(where: { $0.id == id }) else { return }
        // The tab shown already: its list goes to the top (peerMediaProfileReselect).
        guard id != tab else { column?.scrollContentToTop(animated: true); return }
        tab = id
        if !query.isEmpty { search(query) }
        publishNow()
        loadMore()
    }

    // MARK: - Who

    /// The chat behind the profile, when TDLib knows one (a person's private chat has their id).
    var chat: ChatSummary? { current.flatMap { account.store.chats[$0.peer] } }
    public var userId: Int64? {
        guard let peer = current?.peer else { return nil }
        if let chat = account.store.chats[peer] {
            let type = chat.raw.object("type")
            guard type?.type == "chatTypePrivate" || type?.type == "chatTypeSecret" else { return nil }
            return type?.int("user_id") ?? chat.userId ?? peer
        }
        return peer > 0 ? peer : nil
    }
    /// A right click on a tab that may become the main one.
    public var onTabMenu: ((String) -> Void)?
    /// The chat whose messages the tabs search.
    public var mediaChatId: Int64? { chat?.id }
    public var isSecretChat: Bool { chat?.type == "chatTypeSecret" }
    var secretKey: SecretChatKey? { chat.flatMap { account.store.secretKey($0.id) } }
    /// What is done to a secret chat itself; everything else on its page is about the person.
    static let chatActions: Set<String> = ["message", "mute", "unmute", "more", "secretKey", "deleteSecret"]
    /// The user as the store has them now (contact, premium, emoji status).
    var userRaw: TDObject? { Larp.shown(userId.flatMap { account.store.users[$0]?.raw } ?? user, me: account.store.myId) }
    public var isContact: Bool { userRaw?.bool("is_contact") == true }
    public var isBlocked: Bool { Account.isBlocked(fullInfo) }

    public var kind: ProfileModel.Kind {
        if let userId {
            if userId == account.store.myId { return .saved }
            return userRaw?.object("type")?.type == "userTypeBot" ? .bot : .user
        }
        return chat?.raw.object("type")?.bool("is_channel") == true ? .channel : .group
    }

    // MARK: - Loading

    func load() {
        generation += 1
        let generation = self.generation
        user = nil; fullInfo = nil; group = nil; showsBotInfo = false; pinnedGifts = []; tabGifts = []
        members = []; membersDone = false; membersLoading = false; memberOffset = 0; roles = [:]; found = []; foundDone = false
        counts = [:]; items = [:]; results = [:]; stories = []; hasArchivedStories = false
        commonGroups = []; commonDone = false; commonLoading = false
        similar = []; similarTotal = 0
        tab = ""; query = ""; searching = false; expanded = []
        loading = true
        column?.reset()
        publishNow()
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.loadInfo(generation)
            guard generation == self.generation else { return }
            self.publish()
            Task { @MainActor [weak self] in await self?.loadPinnedGifts(generation) }
            await self.loadCounts(generation)
            guard generation == self.generation else { return }
            self.loading = false
            if self.tab.isEmpty { self.tab = (self.availableTabs.first { $0.id == self.wantedTab } ?? self.availableTabs.first)?.id ?? "" }
            self.wantedTab = ""
            self.publish()
            self.loadMore()
        }
    }

    /// Asks for the full info again (after blocking, editing a contact, …).
    public func reloadInfo() {
        let generation = self.generation
        Task { @MainActor [weak self] in
            guard let self, self.isOpen else { return }
            await self.loadInfo(generation, membersToo: false)
            if generation == self.generation { self.publish() }
        }
    }

    @MainActor func ask(_ type: String, _ fields: [String: Any]) async -> TDObject? { try? await account.client.request(TDObject(type, fields)) }

    @MainActor func loadInfo(_ generation: Int, membersToo: Bool = true) async {
        if let userId {
            await account.loadUsers([userId])
            let full = await ask("getUserFullInfo", ["user_id": userId])
            guard generation == self.generation else { return }
            user = account.store.users[userId]?.raw
            if let full { fullInfo = full }
            if let channel = full?.int("personal_chat_id"), channel != 0 { await account.loadChats([channel]) }
            return
        }
        guard let type = chat?.raw.object("type") else { return }
        if type.type == "chatTypeSupergroup" {
            let id = type.int("supergroup_id") ?? 0
            let group = await ask("getSupergroup", ["supergroup_id": id])
            let full = await ask("getSupergroupFullInfo", ["supergroup_id": id])
            guard generation == self.generation else { return }
            self.group = group ?? account.store.supergroups[id]
            if let full { fullInfo = full }
        } else if type.type == "chatTypeBasicGroup" {
            let id = type.int("basic_group_id") ?? 0
            let group = await ask("getBasicGroup", ["basic_group_id": id])
            let full = await ask("getBasicGroupFullInfo", ["basic_group_id": id])
            guard generation == self.generation else { return }
            self.group = group
            if let full { fullInfo = full }
        }
        if membersToo { await loadMembers() }
    }

    var supergroupId: Int64? {
        let type = chat?.raw.object("type")
        return type?.type == "chatTypeSupergroup" ? type?.int("supergroup_id") : nil
    }

    /// The next page of members: getSupergroupMembers (100 at a time) with the administrators' roles first; a basic
    /// group has them all in its full info.
    @MainActor func loadMembers() async {
        guard !membersDone, !membersLoading, userId == nil else { return }
        guard let id = supergroupId else {
            members = (fullInfo?.objects("members") ?? []).compactMap(Self.member)
            membersDone = true
            await account.loadUsers(members.map(\.id))
            return
        }
        guard fullInfo?.bool("can_get_members") ?? (kind == .group), kind == .group || isAdmin else { membersDone = true; return }
        let generation = self.generation
        membersLoading = true
        if members.isEmpty, let admins = await ask("getSupergroupMembers", [
            "supergroup_id": id, "filter": ["@type": "supergroupMembersFilterAdministrators"], "offset": 0, "limit": 200,
        ]) {
            roles = Dictionary(admins.objects("members").compactMap(Self.member).map { ($0.id, $0) }) { a, _ in a }
        }
        let page = await ask("getSupergroupMembers", [
            "supergroup_id": id, "filter": ["@type": "supergroupMembersFilterRecent"], "offset": memberOffset, "limit": Self.page,
        ])
        guard generation == self.generation else { return }
        membersLoading = false
        let raw = page?.objects("members") ?? []
        memberOffset += raw.count
        let known = Set(members.map(\.id))
        let new = raw.compactMap(Self.member).filter { !known.contains($0.id) }.map { roles[$0.id] ?? $0 }
        await account.loadUsers(new.map(\.id))
        guard generation == self.generation else { return }
        members += new
        membersDone = raw.count < Self.page || memberOffset >= Int(page?.int("total_count") ?? 0)
    }
    private var roles: [Int64: Member] = [:]
    private var memberOffset = 0

    /// A chatMember: (user id, "owner" / "admin" / "member", the tag).
    static func member(_ member: TDObject) -> Member? {
        guard let sender = member.object("member_id"), sender.type == "messageSenderUser", let id = sender.int("user_id") else { return nil }
        let role: String
        switch member.object("status")?.type {
        case "chatMemberStatusCreator": role = "owner"
        case "chatMemberStatusAdministrator": role = "admin"
        case "chatMemberStatusLeft", "chatMemberStatusBanned": return nil
        default: role = "member"
        }
        return Member(id: id, role: role, rank: member.string("tag") ?? "", joined: member.int("joined_chat_date") ?? 0, invitedBy: member.int("inviter_user_id") ?? 0)
    }

    var isAdmin: Bool {
        let status = memberStatus
        return status == "chatMemberStatusCreator" || status == "chatMemberStatusAdministrator"
    }
    var memberStatus: String? {
        group?.object("status")?.type ?? supergroupId.flatMap { account.store.supergroups[$0]?.object("status")?.type }
    }

    @MainActor func loadCounts(_ generation: Int) async {
        if kind == .user, (fullInfo?.int("group_in_common_count") ?? 0) > 0 { await loadCommonGroups() }
        if let id = mediaChatId, kind == .channel, let chats = await ask("getChatSimilarChats", ["chat_id": id]) {
            guard generation == self.generation else { return }
            await account.loadChats(chats.ids("chat_ids"))
            similar = chats.ids("chat_ids")
            similarTotal = Int(chats.int("total_count") ?? 0)
        }
        if let userId, kind == .bot, let bots = await ask("getBotSimilarBots", ["bot_user_id": userId]) {
            guard generation == self.generation else { return }
            await account.loadUsers(bots.ids("user_ids"))
            similar = bots.ids("user_ids")
            similarTotal = Int(bots.int("total_count") ?? 0)
        }
        guard generation == self.generation, let chatId = mediaChatId else { return }
        // Reads: the ring's counts for a chat in neither story list, and the stories kept on the page.
        if account.storyRing(chatId) != nil, account.stories.active[chatId] == nil { await account.loadStories(chat: chatId) }
        if kind == .user || kind == .channel || kind == .saved,
           let kept = await ask("getChatPostedToChatPageStories", ["chat_id": chatId, "from_story_id": 0, "limit": 60]),
           generation == self.generation {
            keepStories(kept.objects("stories"), pinned: kept.ids("pinned_story_ids").map(Int.init))
            if stories.isEmpty, kind == .channel, StoryListPage.canManage(chatId, account.store),
               let old = await ask("getChatArchivedStories", ["chat_id": chatId, "from_story_id": 0, "limit": 1]), generation == self.generation {
                hasArchivedStories = !old.objects("stories").isEmpty
            }
        }
        for tab in ProfileModel.tabs {
            let result = await ask("getChatMessageCount", ["chat_id": chatId, "filter": ["@type": tab.filter], "return_local": false])
            guard generation == self.generation else { return }
            counts[tab.id] = Int(result?.int("count") ?? 0)
        }
    }

    private func keepStories(_ list: [TDObject], pinned: [Int] = []) {
        for story in list { account.stories.insert(story) }
        let all = list.compactMap(StoryItem.init)
        stories = pinned.compactMap { id in all.first { $0.id == id } } + all.filter { !pinned.contains($0.id) }
    }

    @MainActor func loadCommonGroups() async {
        guard let userId, !commonDone, !commonLoading else { return }
        let generation = self.generation
        commonLoading = true
        let page = await ask("getGroupsInCommon", ["user_id": userId, "offset_chat_id": commonGroups.last ?? 0, "limit": Self.page])
        let ids = page?.ids("chat_ids") ?? []
        await account.loadChats(ids)
        guard generation == self.generation else { return }
        commonLoading = false
        commonGroups += ids.filter { !commonGroups.contains($0) }
        commonDone = ids.isEmpty || commonGroups.count >= Int(page?.int("total_count") ?? 0)
    }

    /// The next page of what the selected tab shows (its first one when it has none yet).
    public func loadMore() {
        let generation = self.generation
        switch tab {
        case ProfileModel.membersTab.id:
            if !query.isEmpty { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.loadMembers()
                if generation == self.generation { self.publish() }
            }
        case ProfileModel.commonTab.id:
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.loadCommonGroups()
                if generation == self.generation { self.publish() }
            }
        case ProfileModel.giftsTab.id:
            onGifts?()
        default:
            loadMessages()
        }
    }

    var shownMessages: Messages? { query.isEmpty ? items[tab] : results[tab] }

    private func loadMessages() {
        guard let chatId = mediaChatId, let entry = ProfileModel.tabs.first(where: { $0.id == tab }) else { return }
        let tab = self.tab, query = self.query, generation = self.generation, round = searchGeneration
        var state = shownMessages ?? Messages()
        guard !state.loading, !state.done else { return }
        state.loading = true
        store(state, tab, query)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.ask("searchChatMessages", [
                "chat_id": chatId, "query": query, "from_message_id": state.next, "offset": 0, "limit": Self.page, "filter": ["@type": entry.filter],
            ])
            guard generation == self.generation, query.isEmpty || round == self.searchGeneration else { return }
            var state = (query.isEmpty ? self.items[tab] : self.results[tab]) ?? Messages()
            state.loading = false
            state.loaded = true
            let known = Set(state.list.map(\.id))
            state.list += (result?.objects("messages") ?? []).map(HistoryMessage.init).filter { !known.contains($0.id) }
            state.total = Int(result?.int("total_count") ?? 0)
            state.next = result?.int("next_from_message_id") ?? 0
            state.done = state.next == 0
            self.store(state, tab, query)
            self.publish()
        }
        publish()
    }

    private func store(_ state: Messages, _ tab: String, _ query: String) {
        if query.isEmpty { items[tab] = state } else { results[tab] = state }
    }

    /// A message was deleted from the profile (or anywhere): its row goes.
    public func removeMessages(_ ids: Set<Int64>) {
        for key in items.keys { items[key]?.list.removeAll { ids.contains($0.id) } }
        for key in results.keys { results[key]?.list.removeAll { ids.contains($0.id) } }
        publish()
    }

    // MARK: - Search

    /// Opens or closes the search field over the shared media.
    public func setSearching(_ on: Bool) {
        searching = on
        if !on { search("") }
        publishNow()
    }

    /// Searches the selected tab: messages by searchChatMessages, members by supergroupMembersFilterSearch (a basic
    /// group's among those known).
    public func search(_ text: String) {
        query = text
        results = [:]
        found = []
        foundDone = false
        searchGeneration += 1
        let round = searchGeneration
        publish()
        guard !text.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, round == self.searchGeneration else { return }
            guard self.tab == ProfileModel.membersTab.id else { self.loadMore(); return }
            guard let id = self.supergroupId else {
                self.found = self.members.filter { (self.account.store.users[$0.id]?.name ?? "").localizedCaseInsensitiveContains(text) }
                self.foundDone = true
                self.publish()
                return
            }
            Task { @MainActor in
                let page = await self.ask("getSupergroupMembers", [
                    "supergroup_id": id, "filter": ["@type": "supergroupMembersFilterSearch", "query": text], "offset": 0, "limit": 200,
                ])
                let list = (page?.objects("members") ?? []).compactMap(Self.member)
                await self.account.loadUsers(list.map(\.id))
                guard round == self.searchGeneration else { return }
                self.found = list
                self.foundDone = true
                self.publish()
            }
        }
    }

    var canSearch: Bool { tab == ProfileModel.membersTab.id || ProfileModel.tabs.contains { $0.id == tab && $0.id != "voice" } }

    var availableTabs: [ProfileModel.Tab] {
        var tabs: [ProfileModel.Tab] = []
        // The Mac's order (PeerMediaTabs.swift): posts, gifts, archived posts, members, the shared media, groups in common, similar.
        if !stories.isEmpty { tabs.append(ProfileModel.storiesTab) }
        if (fullInfo?.int("gift_count") ?? 0) > 0 { tabs.append(ProfileModel.giftsTab) }
        if stories.isEmpty, hasArchivedStories { tabs.append(ProfileModel.storiesTab) }
        if userId == nil, !members.isEmpty { tabs.append(ProfileModel.membersTab) }
        tabs += ProfileModel.tabs.filter { (counts[$0.id] ?? 0) > 0 }
        if !commonGroups.isEmpty { tabs.append(ProfileModel.commonTab) }
        if !similar.isEmpty { tabs.append(kind == .bot ? ProfileModel.similarBotsTab : ProfileModel.similarTab) }
        // PeerMediaTabs: the main tab its owner chose stands first.
        if let main = mainTab, let i = tabs.firstIndex(where: { $0.id == main }) { tabs.insert(tabs.remove(at: i), at: 0) }
        return tabs
    }

    // MARK: - Actions

    func perform(_ id: String) {
        guard let peer = current?.peer else { return }
        if isSecretChat, !Self.chatActions.contains(id), let userId { onAction?(id, userId); return }
        onAction?(id, mediaChatId ?? userId ?? peer)
    }

    /// What Share sends (ChannelInfoArguments.share, botShare): the public link, else the invite link, else t.me/c/….
    public func shareLink() -> String? {
        if let userId {
            return (Self.username(account.store.users[userId]?.raw) ?? account.store.users[userId]?.username ?? Self.username(user))
                .flatMap { $0.isEmpty ? nil : "https://t.me/" + $0 }
        }
        if let name = Self.username(group) { return "https://t.me/" + name }
        if let link = fullInfo?.object("invite_link")?.string("invite_link"), !link.isEmpty { return link }
        return supergroupId.map { "https://t.me/c/\($0)" }
    }

    static func username(_ raw: TDObject?) -> String? {
        ((raw?.object("usernames")?["active_usernames"] as? [Any])?.first as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: - Publishing

    public func update() { publish() }

    /// Once per turn of the run loop, however many updates came.
    func publish() {
        if ResizePass.takes(self, { [weak self] in self?.publishNow() }) { return }
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.scheduled else { return }
            self.publishNow()
        }
    }

    func publishNow() {
        scheduled = false
        for (name, emitters) in sources where !emitters.isEmpty {
            let value = record(name)
            for emit in emitters.values { emit(value) }
        }
        column?.apply()
        LoomTransaction.flush()
        if column?.placeWantedScroll() == true { LoomTransaction.flush() }
    }

    func string(_ key: String, _ fallback: String) -> String { strings(key, fallback: fallback) }
    var russian: Bool { strings.language.hasPrefix("ru") }

    // MARK: - Pictures

    /// A TDLib file's picture once it is on disk ("media:visual:f:<path>", drawn by the history's image source); asks
    /// TDLib for it otherwise (a read) and draws the profile again when it arrives.
    func picture(_ file: TDObject?) -> String? {
        guard let file, let id = file.int("id") else { return nil }
        if let path = Self.localPath(file) ?? pictures[id], path.hasPrefix("/") || path.hasPrefix("demo:") { return "media:visual:f:" + path }
        guard requested.insert(id).inserted else { return nil }
        account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 1, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
            guard let self, let path = Self.localPath(file) else { return }
            self.pictures[id] = path
            self.publish()
        }
        return nil
    }

    static func localPath(_ file: TDObject?) -> String? {
        guard let local = file?.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty else { return nil }
        return path
    }

    func minithumbnail(_ media: TDObject?, key: String) -> String? {
        guard let media else { return nil }
        return history.visualThumbnail(media, key: key)
    }
}
