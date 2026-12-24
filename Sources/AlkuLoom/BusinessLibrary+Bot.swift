import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The bot that answers for the account (business.chatbot.loom): choosing it, its chats and what it may do.
extension BusinessLibrary {
    /// The page's names of the rights and TDLib's.
    static let botRights = [
        ("reply", "can_reply"), ("mark", "can_read_messages"), ("deleteSent", "can_delete_sent_messages"), ("deleteReceived", "can_delete_all_messages"),
        ("name", "can_edit_name"), ("bio", "can_edit_bio"), ("avatar", "can_edit_profile_photo"), ("username", "can_edit_username"),
        ("view", "can_view_gifts_and_stars"), ("sell", "can_sell_gifts"), ("settings", "can_change_gift_settings"), ("transfer", "can_transfer_and_upgrade_gifts"),
        ("transferStars", "can_transfer_stars"), ("stories", "can_manage_stories"),
    ]

    func installBot(_ libraries: LoomLibraries) {
        once(libraries, "businessChatbot.settings") { me, emit in
            me.whenSaved {
                me.account.client.send(TDObject("getBusinessConnectedBot")) { [weak me] answer in
                    guard let me else { return }
                    // No bot is an error too; anything else is not known, and the page stays closed for changes.
                    guard answer.type == "businessConnectedBotInfo" || answer.int("code") == 404 else {
                        me.modals.toast(me.strings("UnknownError", fallback: "An error occurred, please try again later."))
                        return
                    }
                    let bot = answer.object("bot")
                    me.connectedBot = bot?.int("bot_user_id")
                    Task { @MainActor in
                        if let id = me.connectedBot { await me.account.loadUsers([id]) }
                        emit(me.settings(bot))
                    }
                }
            }
        }
        libraries.implementSource("businessChatbot.findBots") { [weak self] args, _, emit in
            let query = Self.botQuery(Self.text(args, 0))
            guard let self, !query.isEmpty else { emit(.null); return {} }
            emit(Self.found(nil))
            var open = true
            // Not for every letter.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard open, let self else { return }
                Task { @MainActor in
                    let bots = await self.bots(query)
                    if open { emit(Self.found(bots)); LoomTransaction.flush() }
                }
            }
            return { open = false }
        }
        source(libraries, "businessChatbot.chats") { me, args in
            let ids = Self.ids(args.first), people = ids.filter { BusinessRecipients.category($0) == nil }
            return .record(["categories": .list(ids.filter { BusinessRecipients.category($0) != nil }.map(me.recipient)), "peers": Self.packed(people), "contacts": Self.packed(people.filter(me.isContact))])
        }
        source(libraries, "peers.get") { me, args in
            let ids = Self.ids(args.first), unknown = ids.filter { me.account.store.users[$0] == nil && me.askedPeople.insert($0).inserted }
            if !unknown.isEmpty { Task { @MainActor [weak me] in await me?.account.loadUsers(unknown); me?.setNeedsUpdate() } }
            return .list(ids.map(me.recipient))
        }
        libraries.implement("businessChatbot.configuration") { args in
            guard args.count == 5 else { return .null }
            return Self.configuration(bot: args[0].text, access: args[1].text, include: Self.ids(args[2]), exclude: Self.ids(args[3]), rights: Self.texts(args[4]))
        }
        // The page draws the count itself (patches/business.chatbot.patch).
        libraries.implement("businessChatbot.permissionCounter") { _ in .null }
        action(libraries, "businessChatbot.pickChats") { me, args, call in
            guard args.count == 4 else { return }
            let event = args[0].text, include = args[1].text == "include"
            // Kinds of chats can be left out only of all chats.
            let first = include ? "newChats" : args[2].text == "all" ? "existingChats" : ""
            me.pickRecipients(first: first, Self.ids(args[3])) { call.send(event, [Self.packed($0)]) }
        }
        action(libraries, "businessChatbot.save") { me, args, _ in
            guard let configuration = args.first else { return }
            if case .record = configuration, let bot = Self.connectedBot(configuration) {
                me.change(TDObject("setBusinessConnectedBot", ["bot": bot]))
            } else if configuration.isNull, let bot = me.connectedBot {
                me.change(TDObject("deleteBusinessConnectedBot", ["bot_user_id": bot]))
            }
        }
        action(libraries, "navigate.link") { me, args, _ in me.openURL(Self.text(args, 0)) }
    }

    /// A change from the bar over a chat.
    public func send(_ request: TDObject) { change(request) }

    // MARK: Search

    /// A username as it is typed or pasted: "@bot", "https://t.me/bot?start=1".
    static func botQuery(_ text: String) -> String {
        var text = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        for prefix in ["https://", "http://", "www.", "t.me/", "telegram.me/", "@"] where text.lowercased().hasPrefix(prefix) { text = text.dropFirst(prefix.count) }
        return String(text.prefix { $0 != "/" && $0 != "?" })
    }

    /// The first five: those already in the chat list, then all others (TDLib leaves the known out of the public search).
    @MainActor
    private func bots(_ query: String) async -> [Value] {
        let filter = ["@type": "searchChatTypeFilterBot"]
        async let known = try? account.client.request(TDObject("searchChatsOnServer", ["query": query, "type_filter": filter, "limit": 5]))
        async let others = try? account.client.request(TDObject("searchPublicChats", ["query": query, "type_filter": filter]))
        var seen = Set<Int64>()
        let ids = await (known?.ints("chat_ids") ?? []) + (others?.ints("chat_ids") ?? [])
        let users = ids.compactMap { account.store.chats[$0]?.userId }.filter { seen.insert($0).inserted }
        await account.loadUsers(users)
        return users.filter { account.store.users[$0]?.type == "userTypeBot" }.prefix(5).compactMap(bot)
    }

    private static func found(_ bots: [Value]?) -> Value { .record(["loading": .bool(bots == nil), "bots": .list(bots ?? [])]) }

    private func bot(_ id: Int64) -> Value? {
        guard let user = account.store.users[id] else { return nil }
        let name = user.username ?? "", prefix = (account.store.options["t_me_url"] as? String)?.nonEmpty ?? "https://t.me/"
        return .record(["id": .string(String(id)), "title": .string(user.name), "username": .string(name), "link": .string(prefix + name),
                        "avatar": .string(avatars.name(forUser: user, id: id, size: 30)), "business": .bool(user.raw.object("type")?.bool("can_connect_to_business") == true)])
    }

    // MARK: Settings

    private func settings(_ connected: TDObject?) -> Value {
        let id = connected?.int("bot_user_id"), recipients = BusinessRecipients(connected?.object("recipients")), given = connected?.object("rights")
        let access = recipients.excludes ? "all" : "selected"
        let include = recipients.excludes ? [] : recipients.ids
        let exclude = recipients.excludes ? recipients.ids + recipients.never.filter { !recipients.ids.contains($0) } : recipients.never
        let rights = connected == nil ? ["reply", "mark", "deleteSent", "deleteReceived"] : Self.botRights.filter { given?.bool($0.1) == true }.map(\.0)
        return .record(["ready": .bool(true), "bot": id.flatMap(bot) ?? .null, "access": .string(access), "include": Self.packed(include), "exclude": Self.packed(exclude),
                        "rights": .list(rights.map { .string($0) }),
                        "saved": Self.configuration(bot: id.map(String.init) ?? "", access: access, include: include, exclude: exclude, rights: rights)])
    }

    /// The draft in one order, so that two can be compared; nil without a bot. The Mac always grants "mark as read" here,
    /// whatever its box says; this keeps the box.
    static func configuration(bot: String, access: String, include: [Int64], exclude: [Int64], rights: [String]) -> Value {
        guard Int64(bot) != nil else { return .null }
        let all = access != "selected"
        return .record(["bot": .string(bot), "exclude": .bool(all), "chats": packed(Set(all ? exclude : include).sorted()),
                        "never": packed(all ? [] : Set(exclude.filter { BusinessRecipients.category($0) == nil }).sorted()),
                        "rights": .list(botRights.filter { rights.contains($0.0) }.map { .string($0.0) })])
    }

    /// The `businessConnectedBot` of a configuration.
    static func connectedBot(_ configuration: Value) -> [String: Any]? {
        guard case let .record(fields) = configuration, let id = Int64(fields["bot"]?.text ?? "") else { return nil }
        let chosen = Set(texts(fields["rights"]))
        var rights: [String: Any] = ["@type": "businessBotRights"]
        for (key, field) in botRights { rights[field] = chosen.contains(key) }
        return ["@type": "businessConnectedBot", "bot_user_id": id, "rights": rights,
                "recipients": BusinessRecipients(excludes: fields["exclude"]?.isTruthy == true, ids: ids(fields["chats"]), never: ids(fields["never"])).td]
    }
}

/// The bar over a chat that the account's bot manages (`businessBotManageBar`, HeaderBotManager).
public struct BotManagerBar: Equatable {
    public var bot: Int64
    public var url: String
    public var isPaused: Bool
    public var canReply: Bool

    public init?(_ bar: TDObject?) {
        guard let bar, let bot = bar.int("bot_user_id"), bot != 0 else { return nil }
        self.bot = bot
        url = bar.string("manage_url") ?? ""
        isPaused = bar.bool("is_bot_paused")
        canReply = bar.bool("can_bot_reply")
    }
}

extension ChatPaneLibrary {
    /// The open chat's bot bar; not in a thread.
    public var botBar: BotManagerBar? {
        guard let chatId, place == nil, room == nil, chatId != account.store.myId, let chat = account.store.chats[chatId], chat.type == "chatTypePrivate" else { return nil }
        return BotManagerBar(chat.raw.object("business_bot_manage_bar"))
    }

    func record(_ bar: BotManagerBar) -> Value {
        let user = account.store.users[bar.bot]
        let status = bar.isPaused ? strings("Chat.BotManager.Paused", fallback: "bot paused") : bar.canReply ? strings("Chat.BotManager.FullAccess", fallback: "bot manages this chat") : strings("Chat.BotManager.ReadOnly", fallback: "bot reads this chat")
        let stop = bar.isPaused ? strings("Chat.BotManager.Start", fallback: "START") : strings("Chat.BotManager.Stop", fallback: "STOP")
        return .record(["avatar": .string(avatars.name(forUser: user, id: bar.bot, size: 30)), "title": .string(user?.name ?? ""), "status": .string(status), "stop": .string(stop),
                        "showStop": .bool(bar.canReply || bar.isPaused), "stopW": .double(Double(ceil(Self.width(stop, Self.titleFont))) + 8)])
    }
}
