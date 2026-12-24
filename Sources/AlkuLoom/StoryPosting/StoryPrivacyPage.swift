import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Who can see a story and as whom it is posted: the Mac's stories.privacy.loom run as it is, over its `storyPrivacy`
/// library (StoryPrivacyLoomLibrary). For a new story (`draft`) or for one already posted (`story`).
public final class StoryPrivacyPage {
    private let account: Account
    private let avatars: Avatars
    private let strings: Strings
    private let modals: ModalHost
    private let pickers: PeerPicker
    private let poster: StoryPoster
    private let settings: LocalSettings
    public private(set) weak var modal: Modal?

    /// Opens a menu of the chats a story can be posted as; answers with the picked one.
    public var pickSender: (_ chats: [Int64], _ selected: Int64, _ done: @escaping (Int64) -> Void) -> Void = { _, _, _ in }
    public var onPremium: () -> Void = {}
    /// The caption's field for a repost, and its emoji button.
    public var makeCaption: () -> (view: LoomView, field: ComposerField)? = { nil }
    public var onEmoji: (ComposerField, LoomView) -> Void = { _, _ in }
    private var caption: (view: LoomView, field: ComposerField)?
    private var captionControl: EmbeddedView?
    public var onBoost: (Int64) -> Void = { _ in }

    public init(account: Account, avatars: Avatars, strings: Strings, modals: ModalHost, pickers: PeerPicker, poster: StoryPoster, settings: LocalSettings = .shared) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
        self.modals = modals
        self.pickers = pickers
        self.poster = poster
        self.settings = settings
    }

    private var me: Int64 { account.store.myId ?? 0 }
    private var senders: [Int64] = []
    private var friends: [Int64] = [], blocked: [Int64] = []
    private var emitters: [UUID: (Value) -> Void] = [:]

    // MARK: Opening

    /// For a new story; `done(true)` once it is on its way.
    @discardableResult
    public func open(_ draft: StoryDraft, done: @escaping (Bool) -> Void) -> Modal? {
        show(["mode": .string("create"), "period": .int(draft.period), "caption": .string(draft.caption.text)], stored: nil, submit: { page, values, answer in
            page.post(draft, values, answer)
        }, done: done)
    }

    /// For a repost of someone's story (`draft`, from `StoryItem.repost`), with a caption of your own; `picture` is the
    /// original's image name.
    @discardableResult
    public func open(repost draft: StoryDraft, of story: StoryItem, picture: String, done: @escaping () -> Void) -> Modal? {
        let chat = account.store.chats[story.chatId]
        caption = makeCaption()
        captionControl = caption.map { EmbeddedView($0.view) }
        defer {
            modal?.view.media = { [weak self] element, _ in element.style.image == "storyPrivacy:caption" ? self?.captionControl : nil }
            modal?.view.updateNow()
        }
        return show(["mode": .string("share"), "period": .int(draft.period), "previewImage": .string(picture), "repostIcon": .string("icon.story.repostGray"), "emojiIcon": .string("icon.chatEntertainment"),
                     "previewAuthor": .record(["title": .string(chat?.title ?? ""), "avatar": .string(chat.map { avatars.name(for: $0, size: 16) } ?? "")])], stored: nil, submit: { page, values, answer in
            var draft = draft
            draft.caption = (page.caption?.field.content ?? FormattedText()).trimmed
            page.post(draft, values, answer)
        }, done: { _ in done() })
    }

    /// Who can see a posted story of yours (setStoryPrivacySettings).
    @discardableResult
    public func open(story id: Int, audience: StoryAudience, done: @escaping (Bool) -> Void = { _ in }) -> Modal? {
        show(["mode": .string("settings")], stored: audience, submit: { page, values, answer in
            page.change(TDObject("setStoryPrivacySettings", ["story_id": id, "privacy_settings": values.audience.td])) { answer($0 ? "ok" : "error", nil) }
        }, done: done)
    }

    private typealias Submit = (StoryPrivacyPage, Choice, @escaping (String, Int?) -> Void) -> Void
    struct Choice {
        var sender: Int64
        var audience: StoryAudience
        var screenshots, pin: Bool
        var albums: [Int]
    }

    private func show(_ state: [String: Value], stored: StoryAudience?, submit: @escaping Submit, done: @escaping (Bool) -> Void) -> Modal? {
        senders = [me]
        let creating = stored == nil
        let modal = modals.open("stories.privacy", state: state, libraries: ["storyPrivacy", "navigate"], implement: { self.install(into: $0, stored: stored, creating: creating, submit: submit) }) { [self] value in
            emitters = [:]
            done(value?.isTruthy == true)
        }
        self.modal = modal
        Task { @MainActor [weak self] in await self?.load(creating) }
        return modal
    }

    @MainActor private func load(_ creating: Bool) async {
        let client = account.client
        if creating, let chats = try? await client.request(TDObject("getChatsToPostStories")) { senders = [me] + chats.ints("chat_ids").filter { $0 != me } }
        friends = (try? await client.request(TDObject("getCloseFriends")))?.ints("user_ids") ?? []
        publish()
        blocked = await blockList() ?? []
        publish()
    }

    /// Everyone kept from your stories; nil when it could not be read whole.
    @MainActor private func blockList() async -> [Int64]? {
        var found: [Int64] = []
        while true {
            guard let page = try? await account.client.request(TDObject("getBlockedMessageSenders", ["block_list": ["@type": "blockListStories"], "offset": found.count, "limit": 100])) else { return nil }
            let ids = page.objects("senders").compactMap { $0.int("user_id") ?? $0.int("chat_id") }
            found += ids
            if ids.isEmpty || found.count >= Int(page.int("total_count") ?? 0) { return found }
        }
    }

    // MARK: Its records

    private func name(_ id: Int64) -> String? { account.store.users[id].map { $0.firstName.isEmpty ? $0.lastName : $0.firstName } ?? account.store.chats[id]?.title }

    func record() -> Value {
        .record([
            "self": .string(String(me)),
            "senders": .list(senders.compactMap { id in
                if id == me {
                    let user = account.store.users[me], title = [user?.firstName, user?.lastName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                    return .record(["id": .string(String(me)), "title": .string(title), "avatar": .string(avatars.name(forUser: user, id: me, size: 36))])
                }
                return account.store.chats[id].map { .record(["id": .string(String(id)), "title": .string($0.title), "avatar": .string(avatars.name(for: $0, size: 36))]) }
            }),
            "friends": .list(friends.map { .record(["id": .string(String($0)), "name": name($0).map { .string($0) } ?? .null]) }),
            "hidden": .record([:]), "blocked": .list(blocked.map { .string(String($0)) }), "captionLimit": .int(poster.captionLimit),
        ])
    }

    private func publish() { let value = record(); for emit in emitters.values { emit(value) } }

    private static func ids(_ value: Value?) -> [Int64] { (value?.asList ?? []).compactMap { Int64($0.text) } }
    static let key = "stories.posting"

    /// The choices of the last story, for the next one.
    private func savedPreferences() -> Value {
        guard let saved = settings.value(Self.key) as? [String: Any] else { return .null }
        let audiences = saved["audiences"] as? [String: [String]] ?? [:]
        return .record([
            "sendAs": .string(saved["sendAs"] as? String ?? ""), "selected": .string(saved["selected"] as? String ?? "everyone"),
            "audiences": .record(LoomRecord(Dictionary(uniqueKeysWithValues: StoryAudience.Base.allCases.map { ($0.rawValue, .list((audiences[$0.rawValue] ?? []).map { .string($0) })) }))),
            "forwardingDisabled": .bool(saved["forwardingDisabled"] as? Bool ?? false), "pin": .bool(saved["pin"] as? Bool ?? true),
        ])
    }

    private func save(_ value: Value?) {
        guard case let .record(r)? = value else { return }
        var audiences: [String: [String]] = [:]
        if case let .record(lists)? = r["audiences"] { for base in StoryAudience.Base.allCases { audiences[base.rawValue] = Self.ids(lists[base.rawValue]).map(String.init) } }
        settings.set(Self.key, ["sendAs": r["sendAs"]?.text ?? "", "selected": r["selected"]?.text ?? "everyone", "audiences": audiences,
                                "forwardingDisabled": r["screenshots"]?.isTruthy == false, "pin": r["pin"]?.isTruthy != false] as [String: Any])
    }

    // MARK: Sending

    private func change(_ request: TDObject, _ done: @escaping (Bool) -> Void) {
        guard poster.mayPost else { done(false); return }
        account.client.send(request) { done($0.type != "error") }
    }

    private func post(_ draft: StoryDraft, _ choice: Choice, _ answer: @escaping (String, Int?) -> Void) {
        // Other periods are for Premium.
        if draft.period != 24, account.store.users[me]?.isPremium != true { answer("premium", nil); return }
        var draft = draft
        draft.chatId = choice.sender
        guard draft.caption.length <= poster.captionLimit else { answer("caption", nil); return }
        draft.caption = poster.allowed(draft.caption)
        // A channel's stories are for everyone.
        draft.audience = choice.sender == me ? choice.audience : StoryAudience(.everyone)
        draft.allowsScreenshots = choice.screenshots
        draft.toProfile = choice.pin
        draft.albums = choice.albums
        Task { @MainActor [poster] in
            let permission = await poster.check(draft.chatId)
            guard permission == .ok, poster.mayPost else { answer(permission == .ok ? "error" : permission.rawValue, nil); LoomTransaction.flush(); return }
            poster.post(draft)
            answer("ok", nil)
            LoomTransaction.flush()
        }
    }

    // MARK: The library

    private var actions: [String: ([Value]) -> Void] = [:]
    /// Runs one of the library's actions, as the document does.
    func perform(_ name: String, _ args: [Value] = []) { actions[name]?(args) }

    private func install(into libraries: LoomLibraries, stored: StoryAudience?, creating: Bool, submit: @escaping Submit) {
        libraries.implementAction("navigate.premium") { [weak self] _, call in self?.onPremium(); call.reply() }
        libraries.implementSource("storyPrivacy.saved") { [weak self] _, _, emit in
            guard let self else { return {} }
            emit(.record([
                "preferences": self.savedPreferences(),
                "storyAudience": stored.map { .record(["base": .string($0.base.rawValue), "peers": .list($0.people.map { .string(String($0)) })]) } ?? .null,
            ]))
            return {}
        }
        libraries.implementSource("storyPrivacy.account") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.emitters[id] = emit
            emit(self.record())
            return { [weak self] in self?.emitters.removeValue(forKey: id) }
        }
        libraries.implementSource("storyPrivacy.names") { [weak self] args, _, emit in
            guard let self, case let .record(lists)? = args.first else { emit(.record([:])); return {} }
            var names: [String: Value] = [:]
            for base in StoryAudience.Base.allCases { for id in Self.ids(lists[base.rawValue]) { if let name = self.name(id) { names[String(id)] = .string(name) } } }
            emit(.record(LoomRecord(names)))
            return {}
        }
        libraries.implementSource("storyPrivacy.albums") { [weak self] args, _, emit in
            guard let self, let peer = args.first?.text, let id = Int64(peer) else { emit(.record([:])); return {} }
            self.account.client.send(TDObject("getChatStoryAlbums", ["chat_id": id])) { result in
                emit(.record(["peer": .string(peer), "items": .list(result.objects("albums").map { .record(["id": .string(String($0.int("id") ?? 0)), "title": .string($0.string("name") ?? "")]) })]))
                LoomTransaction.flush()
            }
            return {}
        }
        func action(_ name: String, _ body: @escaping (StoryPrivacyPage, [Value], @escaping (String, [Value]) -> Void) -> Void) {
            actions[name] = { [weak self] args in
                if let self { body(self, args) { [weak self] event, values in self?.modal?.view.handle(event, values); LoomTransaction.flush() } }
            }
            libraries.implementAction("storyPrivacy." + name) { [weak self] args, call in
                self?.perform(name, args)
                call.reply()
            }
        }
        action("persist") { page, args, _ in page.save(args.first) }
        action("chooseSender") { page, args, send in
            guard args.count > 1, page.senders.count > 1 else { return }
            page.pickSender(page.senders, Int64(args[1].text) ?? page.me) { send(args[0].text, [.string(String($0))]) }
        }
        action("checkSender") { page, args, send in
            guard args.count > 1, let id = Int64(args[1].text) else { return }
            Task { @MainActor in
                let result = await page.poster.check(id)
                if result != .ok, result != .boost { page.explain(result) }
                send(args[0].text, [.string(args[1].text), .string(result == .ok ? "available" : result == .boost ? "boost" : "unavailable")])
            }
        }
        action("openBoost") { page, args, _ in if let id = args.first.flatMap({ Int64($0.text) }) { page.onBoost(id) } }
        action("pick") { page, args, send in
            guard args.count > 2 else { return }
            var request = PeerPickerRequest(title: args[1].text, source: .contacts, kinds: .users, limit: 0)
            request.selected = Self.ids(args[2])
            Task { @MainActor in
                let picked = await page.pickers.pick(request)
                send(args[0].text, [picked.map { .list($0.map { .string(String($0)) }) } ?? .null])
            }
        }
        action("loadBlocked") { page, args, send in
            guard let event = args.first?.text else { return }
            Task { @MainActor in
                let list = await page.blockList()
                if let list { page.blocked = list }
                send(event, [list.map { .list($0.map { .string(String($0)) }) } ?? .null, .bool(list == nil)])
            }
        }
        action("saveList") { page, args, send in
            guard args.count > 2 else { return }
            let ids = Self.ids(args[2]), event = args[0].text
            if args[1].text == "friends" {
                page.change(TDObject("setCloseFriends", ["user_ids": ids])) { ok in
                    if ok { page.friends = ids; page.publish() }
                    send(event, [.string(ok ? "ok" : "failed")])
                }
                return
            }
            // The block list has no "replace": who came and who left, one by one.
            let requests = ids.filter { !page.blocked.contains($0) }.map { ($0, true) } + page.blocked.filter { !ids.contains($0) }.map { ($0, false) }
            var left = requests.count, failed = false
            guard left > 0 else { send(event, [.string("ok")]); return }
            for (id, on) in requests {
                var request: [String: Any] = ["sender_id": ["@type": "messageSenderUser", "user_id": id]]
                if on { request["block_list"] = ["@type": "blockListStories"] }
                page.change(TDObject("setMessageSenderBlockList", request)) { ok in
                    if ok { if on { page.blocked.append(id) } else { page.blocked.removeAll { $0 == id } } } else { failed = true }
                    left -= 1
                    if left == 0 { page.publish(); send(event, [.string(failed ? "failed" : "ok")]) }
                }
            }
        }
        action("submit") { page, args, send in
            guard args.count > 5, case let .record(r) = args[1] else { return }
            let base = StoryAudience.Base(rawValue: r["selected"]?.text ?? "") ?? .everyone
            var people: [Int64] = []
            if case let .record(lists)? = r["audiences"] { people = Self.ids(lists[base.rawValue]) }
            let sender = r["sendAs"].flatMap { Int64($0.text) } ?? page.me
            let choice = Choice(sender: sender, audience: StoryAudience(base, base == .friends ? [] : people), screenshots: r["screenshots"]?.isTruthy != false,
                                pin: r["pin"]?.isTruthy != false, albums: (args[5].asList ?? []).compactMap { Int($0.text) })
            submit(page, choice) { result, count in send(args[0].text, [.string(result)] + (count.map { [.int($0)] } ?? [])) }
        }
        action("emoji") { page, _, _ in if let field = page.caption?.field, let view = page.modal?.view { page.onEmoji(field, view) } }
        action("cancel") { _, _, _ in }
    }

    /// Why a chat cannot post now.
    public func explain(_ result: StoryPermission) {
        switch result {
        case .active: modals.info(text: strings("Story.PrivacyModalController.ActiveLimitReached"))
        case .weekly: modals.info(text: strings("Story.PrivacyModalController.WeeklyLimitReached"))
        case .monthly: modals.info(text: strings("Story.PrivacyModalController.MonthlyLimitReached"))
        case .premium: onPremium()
        default: modals.info(text: strings("UnknownError"))
        }
    }
}
