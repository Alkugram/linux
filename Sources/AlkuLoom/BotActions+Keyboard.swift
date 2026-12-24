import AlkuCore
import Foundation
import TDClient

/// What the keys of a bot's keyboard do. Text is sent as typed; everything that tells the bot something about the user
/// (their phone, a place, a chat, other people) is asked about first, naming the bot and what it gets.
extension BotActions {
    /// Presses a key; true when it was used (a one-time keyboard then goes away).
    @discardableResult
    public func pressKey(_ button: ReplyMarkup.Button, message: Int64, chat: Int64) async -> Bool {
        guard active else { log("bot keyboard: not pressed"); return false }
        let store = account.store
        // A group's bot recognises the answer by the reply.
        let reply: SendOptions.Reply? = store.chats[chat]?.type == "chatTypePrivate" ? nil : .message(message)
        let bot = store.chats[chat]?.raw.object("reply_markup_message").flatMap { $0.object("sender_id")?.int("user_id") } ?? store.chats[chat]?.userId ?? 0
        let name = store.users[bot]?.name ?? store.chats[chat]?.title ?? ""
        // The user may have gone to another chat or topic behind a dialog: nothing goes there.
        let destination = pickers.pane.destination
        func send(_ content: [String: Any]) -> Bool { destination.chat == chat && pickers.pane.destination == destination && sendContent(content, reply) }
        let source: [String: Any] = ["@type": "keyboardButtonSourceMessage", "chat_id": chat, "message_id": message]

        switch button.action {
        case .text:
            return send(["@type": "inputMessageText", "text": ["@type": "formattedText", "text": button.text, "entities": [Any]()] as [String: Any]])
        case .requestPhone:
            guard let me = store.myId.flatMap({ store.users[$0]?.raw }), let phone = me.string("phone_number"), !phone.isEmpty else { unsupported(); return false }
            guard await modals.confirm(title: strings("Confirm.Header.PermissionInlineBotContact", fallback: "Share Your Phone Number?"),
                                       text: name + "\n\n" + strings("Confirm.Desc.PermissionInlineBotContact", fallback: "The bot will know your phone number."),
                                       ok: strings("AlkuGram.Bot.Share", fallback: "Share")) else { return false }
            return send(["@type": "inputMessageContact", "contact": ["@type": "contact", "phone_number": phone, "first_name": me.string("first_name") ?? "",
                                                                     "last_name": me.string("last_name") ?? "", "vcard": "", "user_id": store.myId ?? 0] as [String: Any]])
        case .requestLocation:
            guard let place = await askLocation(name) else { return false }
            // The point alone, also when a named place was picked: the key asks where the user is.
            return send(["@type": "inputMessageLocation", "location": place.location])
        case let .requestPoll(regular, quiz):
            // The poll's form sends it, when the user is done with it.
            openPoll?(quiz ? true : regular ? false : nil)
            return openPoll != nil
        case .requestUsers, .requestChat, .createBot:
            return await answerRequest(button.action, source: source, bot: bot, name: name) ?? false
        case let .webApp(url):
            webApp(WebAppRequest(bot: bot, chat: chat, url: url, title: button.text, source: .keyboardButton))
            return false
        default:
            unsupported()
            return false
        }
    }

    /// A key or a mini app's button that asks for people, a chat or a new bot; nil when it is another one.
    func answerRequest(_ action: ReplyMarkup.Action, source: [String: Any], bot: Int64, name: String) async -> Bool? {
        switch action {
        case let .requestUsers(request):
            guard let users = await askUsers(request, bot: name) else { return false }
            return await share(TDObject("shareUsersWithBot", ["source": source, "button_id": request.id, "shared_user_ids": users, "only_check": false]))
        case let .requestChat(request):
            guard let shared = await askChat(request, bot: name) else { return false }
            return await share(TDObject("shareChatWithBot", ["source": source, "button_id": request.id, "shared_chat_id": shared, "only_check": false]))
        case let .createBot(id, suggested, username):
            guard bot != 0, let made = await createBot(manager: bot, name: suggested, username: username) else { return false }
            return await share(TDObject("shareUsersWithBot", ["source": source, "button_id": id, "shared_user_ids": [made], "only_check": false]))
        default: return nil
        }
    }

    private func share(_ request: TDObject) async -> Bool {
        if await self.request(request) != nil { return true }
        modals.toast(strings("UnknownError", fallback: "An error occurred, please try again later."))
        return false
    }

    // MARK: Location

    /// There is no location service here, so the user picks a place on the map (`openPlace`, the composer's picker), then
    /// confirms that this bot gets it.
    func askLocation(_ bot: String) async -> PickedPlace? {
        guard let openPlace else { unsupported(); return nil }
        guard let place = await withCheckedContinuation({ (next: CheckedContinuation<PickedPlace?, Never>) in openPlace { next.resume(returning: $0) } }) else { return nil }
        let name = place.venue?.string("title") ?? String(format: "%.5f, %.5f", place.latitude, place.longitude)
        return await confirmSharing(strings.filled("AlkuGram.Bot.ShareLocation", [name, bot], fallback: "Share the place “%1$@” with %2$@?")) ? place : nil
    }

    // MARK: People and chats

    private func askUsers(_ request: ReplyMarkup.UserRequest, bot: String) async -> [Int64]? {
        let store = account.store, many = request.limit > 1
        let title: String
        switch (request.bot, many) {
        case (true?, false): title = strings("ChoosePeer.Title.Bot", fallback: "Choose a Bot")
        case (true?, true): title = strings("ChoosePeer.Title.Bot.Multiple", fallback: "Choose Bots")
        case (_, false): title = strings("ChoosePeer.Title.User", fallback: "Choose a User")
        case (_, true): title = strings("ChoosePeer.Title.User.Multiple", fallback: "Choose Users")
        }
        var pick = PeerPickerRequest(title: title, source: .contactsAndChats, kinds: request.bot == true ? .bots : request.bot == false ? .users : [.users, .bots], limit: request.limit)
        pick.allows = { id in
            guard let user = store.users[id], user.type == "userTypeRegular" || user.type == "userTypeBot" else { return false }
            return request.premium.map { $0 == user.isPremium } ?? true
        }
        guard let users = await pickers.pick(pick), !users.isEmpty else { return nil }
        let names = users.map { store.users[$0]?.name ?? "" }.joined(separator: ", ")
        return await confirmSharing(strings.filled("AlkuGram.Bot.ShareUsers", [names, bot], fallback: "Share %1$@ with %2$@? The bot will get their names, usernames and photos.")) ? users : nil
    }

    private func askChat(_ request: ReplyMarkup.ChatRequest, bot: String) async -> Int64? {
        var pick = PeerPickerRequest(title: request.channel ? strings("ChoosePeer.Title.Channel", fallback: "Choose a Channel") : strings("ChoosePeer.Title.Group", fallback: "Choose a Group"),
                                     source: .chats, kinds: request.channel ? .channels : .groups)
        let pane = pickers.pane, store = account.store
        pick.allows = { id in store.chats[id].map { Self.suits($0, request, pane) } ?? false }
        var makesNew = false
        pick.actions = [.init(title: createTitle(request.channel), icon: request.channel ? "icon.sidebar.Channel" : "icon.sidebar.Group") { makesNew = true }]
        let picked = await pickers.pickOne(pick)
        if makesNew { return await createChat(request, bot: bot) }
        guard let chat = picked, let title = store.chats[chat]?.title else { return nil }
        let text = strings.filled("AlkuGram.Bot.ShareChat", [title, bot], fallback: "Share “%1$@” with %2$@? The bot will get its name, username and photo.") + botPart(request)
        return await confirmSharing(text) ? chat : nil
    }

    private func confirmSharing(_ text: String) async -> Bool {
        await modals.confirm(text: text, ok: strings("AlkuGram.Bot.Share", fallback: "Share"))
    }

    /// SelectChatComplicated.filterPeer: whether a chat meets what the button asks for.
    nonisolated static func suits(_ chat: ChatSummary, _ request: ReplyMarkup.ChatRequest, _ pane: ChatPaneLibrary) -> Bool {
        let status = pane.memberStatus(chat), creator = status?.type == "chatMemberStatusCreator"
        guard let status, !["chatMemberStatusLeft", "chatMemberStatusBanned"].contains(status.type), !request.created || creator else { return false }
        let group = pane.supergroupId(chat).flatMap { pane.account.store.supergroups[$0] }
        if let username = request.username, username == (group?.object("usernames")?.fields["active_usernames"] as? [Any] ?? []).isEmpty { return false }
        if let forum = request.forum, forum != (group?.bool("is_forum") == true) { return false }
        if creator { return true }
        let rights = status.object("rights")
        if !request.userRights.allSatisfy({ rights?.bool($0) == true }) { return false }
        // To promote a bot one must be able to promote; to add it, to invite.
        if !request.botRights.isEmpty { return rights?.bool("can_promote_members") == true }
        guard request.botIsMember else { return true }
        return rights?.bool("can_invite_users") == true || chat.raw.object("permissions")?.bool("can_invite_users") == true
    }

    /// The administrator rights by TDLib's names, in the Mac's words.
    static let rightNames: [String: String] = [
        "can_change_info": "Channel.EditAdmin.Permission.ChangeInfo", "can_post_messages": "Channel.EditAdmin.Permission.PostMessages",
        "can_edit_messages": "Channel.EditAdmin.Permission.EditMessages", "can_delete_messages": "Channel.EditAdmin.Permission.DeleteMessages",
        "can_invite_users": "Channel.EditAdmin.PermissionInviteMembers", "can_restrict_members": "Channel.EditAdmin.Permission.BanUsers",
        "can_pin_messages": "Channel.EditAdmin.Permission.PinMessages", "can_manage_topics": "Channel.EditAdmin.ManageTopics",
        "can_promote_members": "Channel.EditAdmin.Permission.AddNewAdmins", "can_manage_video_chats": "Channel.EditAdmin.ManageCalls",
        "can_post_stories": "Channel.EditAdmin.PostStories", "can_edit_stories": "Channel.EditAdmin.EditStories", "can_delete_stories": "Channel.EditAdmin.DeleteStories",
        "can_manage_direct_messages": "Channel.EditAdmin.Permission.ManageDirect", "is_anonymous": "Channel.EditAdmin.PermissionAnonymous",
    ]
}
