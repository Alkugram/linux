import Foundation
import TDClient

/// The two story lists TDLib keeps: the one above the main chat list and the archive's (hidden stories).
public enum StoryListKind: Hashable {
    case main
    case archive

    public init?(_ list: TDObject?) {
        switch list?.type {
        case "storyListMain": self = .main
        case "storyListArchive": self = .archive
        default: return nil
        }
    }

    public var td: [String: Any] { ["@type": self == .main ? "storyListMain" : "storyListArchive"] }
}

/// A `storyInfo`: one of a chat's active stories, before its content is loaded.
public struct StoryBrief: Equatable {
    public var id: Int
    public var date: Int
    public var closeFriends: Bool
    public var live: Bool

    public init(id: Int, date: Int, closeFriends: Bool = false, live: Bool = false) {
        self.id = id
        self.date = date
        self.closeFriends = closeFriends
        self.live = live
    }
}

/// `chatActiveStories`: the stories a chat posted that have not expired, oldest first.
public struct ActiveStories: Equatable {
    public var chatId: Int64
    /// The list it shows in; nil when it is in none (someone who is not a contact, say).
    public var list: StoryListKind?
    public var order: Int64
    public var maxRead: Int
    public var stories: [StoryBrief]

    public init(chatId: Int64, list: StoryListKind?, order: Int64, maxRead: Int, stories: [StoryBrief]) {
        self.chatId = chatId
        self.list = list
        self.order = order
        self.maxRead = maxRead
        self.stories = stories
    }

    public init?(_ object: TDObject) {
        guard let chatId = object.int("chat_id") else { return nil }
        self.init(chatId: chatId, list: StoryListKind(object.object("list")), order: object.int("order") ?? 0,
                  maxRead: Int(object.int("max_read_story_id") ?? 0),
                  stories: object.objects("stories").map {
                      StoryBrief(id: Int($0.int("story_id") ?? 0), date: Int($0.int("date") ?? 0),
                                 closeFriends: $0.bool("is_for_close_friends"), live: $0.bool("is_live"))
                  })
    }

    public var unseen: Int { stories.filter { $0.id > maxRead }.count }

    public var ring: StoryRingState {
        StoryRingState(total: stories.count, unseen: unseen, closeFriends: stories.contains { $0.id > maxRead && $0.closeFriends },
                       live: stories.contains(where: \.live))
    }

    /// Where the viewer starts: the first unseen story, or the first when all were seen.
    public var startIndex: Int { stories.firstIndex { $0.id > maxRead } ?? 0 }
}

/// What the ring around an avatar shows.
public struct StoryRingState: Equatable {
    public var total: Int
    public var unseen: Int
    public var closeFriends: Bool
    public var live: Bool

    public init(total: Int, unseen: Int, closeFriends: Bool = false, live: Bool = false) {
        self.total = total
        self.unseen = unseen
        self.closeFriends = closeFriends
        self.live = live
    }

    /// The Mac's ring image name for a chat list row (PeersListController: `chatlist-ring:total:unseen:close[f][l]`).
    public func rowName(forum: Bool = false) -> String {
        "chatlist-ring:\(total):\(unseen):\(closeFriends ? 1 : 0)\(forum ? "f" : "")\(live ? "l" : "")"
    }
}

/// What TDLib said about stories: each chat's active ones (`updateChatActiveStories`) and the contents loaded so far
/// (`getStory`, `updateStory`). Reading only: nothing here tells an author that a story was seen.
public final class StoryStore {
    private var all: [Int64: ActiveStories] = [:]
    /// Without those of hidden chats; in an open hidden space only its own.
    public var active: [Int64: ActiveStories] {
        if let space = veil.space { return all.filter { space.contains($0.key) } }
        let hidden = veil.hiddenNow
        return hidden.isEmpty ? all : all.filter { !hidden.contains($0.key) }
    }
    /// Which chats are hidden now; the client's own.
    public var veil = TDVeil()
    private var contents: [String: TDObject] = [:]
    public private(set) var stealth = StoryStealth()

    public init() {}

    static func key(_ chatId: Int64, _ storyId: Int) -> String { "\(chatId):\(storyId)" }

    /// Whether the update was about stories.
    @discardableResult
    public func apply(_ update: TDObject) -> Bool {
        switch update.type {
        case "updateChatActiveStories":
            if let object = update.object("active_stories") { setActive(object) }
        case "updateStory":
            if let story = update.object("story") { insert(story) }
        case "updateStoryStealthMode":
            stealth = StoryStealth(activeUntil: Int(update.int("active_until_date") ?? 0), cooldownUntil: Int(update.int("cooldown_until_date") ?? 0))
        case "updateStoryPostSucceeded":
            guard let story = update.object("story") else { return true }
            insert(story)
            if let chatId = story.int("poster_chat_id"), let old = update.int("old_story_id") { remove(chatId, Int(old)) }
        case "updateStoryPostFailed":
            if let story = update.object("story"), let chatId = story.int("poster_chat_id"), let id = story.int("id") { remove(chatId, Int(id)) }
        case "updateStoryDeleted":
            guard let chatId = update.int("story_poster_chat_id"), let id = update.int("story_id") else { return true }
            remove(chatId, Int(id))
        default:
            return false
        }
        return true
    }

    private func remove(_ chatId: Int64, _ id: Int) {
        contents.removeValue(forKey: Self.key(chatId, id))
        if var entry = all[chatId] {
            entry.stories.removeAll { $0.id == id }
            all[chatId] = entry.stories.isEmpty ? nil : entry
        }
    }

    /// A `chatActiveStories` (from the update, or `getChatActiveStories`' answer).
    public func setActive(_ object: TDObject) {
        guard let entry = ActiveStories(object) else { return }
        all[entry.chatId] = entry.stories.isEmpty ? nil : entry
    }

    public func insert(_ story: TDObject) {
        guard story.type == "story", let chatId = story.int("poster_chat_id"), let id = story.int("id") else { return }
        contents[Self.key(chatId, Int(id))] = story
    }

    public func story(_ chatId: Int64, _ id: Int) -> TDObject? { contents[Self.key(chatId, id)] }

    /// The chats of a list, as TDLib documents the order: by (order, chat id), larger first.
    public func list(_ kind: StoryListKind) -> [ActiveStories] {
        active.values.filter { $0.list == kind && $0.order != 0 && !$0.stories.isEmpty }
            .sorted { ($0.order, $0.chatId) > ($1.order, $1.chatId) }
    }

    /// Marks a chat's stories up to `id` as seen here only (demo mode; TDLib does it with openStory otherwise).
    public func markSeen(_ chatId: Int64, _ id: Int) {
        guard var entry = all[chatId], entry.maxRead < id else { return }
        entry.maxRead = id
        all[chatId] = entry
    }
}

extension Account {
    /// The ring around a chat's avatar: from its active stories, or, for a chat in neither list, from the user's or the
    /// channel's `active_story_state` (no counts there: one segment). Nil without stories and for your own chat.
    public func storyRing(_ chatId: Int64) -> StoryRingState? {
        if chatId == store.myId { return nil }
        if let entry = stories.active[chatId] { return entry.ring }
        guard let type = store.chats[chatId]?.raw.object("type") else { return storyRing(state: store.users[chatId]?.raw) }
        if let user = type.int("user_id") {
            return type.type == "chatTypePrivate" ? storyRing(state: store.users[user]?.raw) : nil
        }
        return storyRing(state: type.int("supergroup_id").flatMap { store.supergroups[$0] })
    }

    private func storyRing(state peer: TDObject?) -> StoryRingState? {
        switch peer?.object("active_story_state")?.type {
        case "activeStoryStateLive": return StoryRingState(total: 1, unseen: 1, live: true)
        case "activeStoryStateUnread": return StoryRingState(total: 1, unseen: 1)
        case "activeStoryStateRead": return StoryRingState(total: 1, unseen: 0)
        default: return nil
        }
    }

    /// Asks TDLib for a whole story list (`loadActiveStories` until it answers 404). A read.
    @MainActor public func loadStories(_ kind: StoryListKind) async {
        for _ in 0 ..< 20 {
            guard (try? await client.request(TDObject("loadActiveStories", ["story_list": kind.td]))) != nil else { return }
        }
    }

    /// A chat's active stories (`getChatActiveStories`, a read); the ring's counts for a chat in neither list.
    @MainActor public func loadStories(chat chatId: Int64) async {
        guard let result = try? await client.request(TDObject("getChatActiveStories", ["chat_id": chatId])),
              result.type == "chatActiveStories" else { return }
        stories.setActive(result)
    }
}
