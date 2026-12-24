import AlkuCore
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// What the composer shows where the chat cannot be written to, as Telegram for macOS's chat input state words it
/// (ChatInputStateLoom.action / restricted): a channel's Mute / Unmute bar, Join for a channel or group the user is
/// not in, "Reply to message in topics" in a forum, and the restriction text where sending is not allowed.
extension ChatPaneLibrary {
    enum ComposerMode: String {
        case none = "", filters, send, mute, unmute, join, topics, answer, closed, restricted, start, restart, unblock, back, delete, pinned, leave,
             news, premium, openChat = "chat", boost
    }

    /// ChatPresentationInterfaceState.state, as far as TDLib's data goes.
    func composerMode() -> ComposerMode {
        if place == .log { return .filters }
        if panels.pinnedList != nil { return .pinned }
        guard let id = writeChatId, let chat = account.store.chats[id] else { return .none }
        if case .tag? = room { return .leave }
        if room != nil { return isRoomFull ? .restricted : .send }
        switch chat.type {
        case "chatTypePrivate":
            let isBot = chat.userId.map { account.store.users[$0]?.type == "userTypeBot" } ?? false
            if chat.raw.object("block_list")?.type == "blockListMain" { return isBot ? .restart : .unblock }
            // In Saved Messages one writes to the whole chat or to My Notes.
            if case .topic(.savedMessages(let topic))? = place, let topic = account.topics.topic(id, .savedMessages(topic)), topic.peer != .myNotes {
                return [.none, .hiddenAuthor].contains(topic.peer) ? .none : .openChat
            }
            if let user = chat.userId, extras.premiumOnly.contains(user) { return .premium }
            // The chat with replies from everywhere: nobody to write to.
            if id == (account.store.options["replies_bot_chat_id"] as? NSNumber)?.int64Value ?? Self.repliesChat { return chat.muted ? .unmute : .mute }
            return place == nil && (isUnstartedBot(chat) || pendingStart?.chat == id) ? .start : .send
        case "chatTypeSecret":
            switch chat.raw.object("type")?.int("secret_chat_id").flatMap({ account.store.secretChats[$0]?.object("state")?.type }) {
            case "secretChatStatePending": return .restricted
            case "secretChatStateClosed": return .delete
            default: return .send
            }
        case "chatTypeBasicGroup":
            let status = memberStatus(chat)
            if status?.type == "chatMemberStatusLeft" { return .back }
            if status?.type == "chatMemberStatusBanned" { return .delete }
            return canSend(chat) ? .send : .restricted
        default: break
        }
        let group = supergroupId(chat).flatMap { account.store.supergroups[$0] }, status = memberStatus(chat)
        let isMember = status?.type != "chatMemberStatusRestricted" || status?.bool("is_member") != false
        // A group of hundreds of thousands, where only administrators write.
        if group?.bool("is_broadcast_group") == true {
            if status?.type == "chatMemberStatusLeft" { return .join }
            if !isAdmin(chat) { return chat.muted ? .unmute : .mute }
        }
        if status?.type == "chatMemberStatusBanned" { return isBroadcast(chat) || place == nil ? .delete : .restricted }
        if status?.type == "chatMemberStatusLeft" || !isMember {
            if isBroadcast(chat), place == nil { return .news }
            // A channel's direct messages are open to whoever is not in them.
            if group?.bool("is_direct_messages_group") == true { return .send }
            // Comments and replies are open to everyone unless the group wants members.
            guard case .thread? = place?.topic, group?.bool("join_to_send_messages") != true else { return .join }
        }
        if isBroadcast(chat) { return canSend(chat) ? .send : .news }
        if group?.bool("is_forum") == true {
            // Seen as one list, a forum takes only replies: a message must have a topic. TDLib tells `view_as_topics` for forums
            // whose topics are listed; one with tabs or a pane of topics has them always.
            let hasTopics = group?.bool("has_forum_tabs") == true || group?.bool("has_forum_sidebar") == true || chat.raw.bool("view_as_topics")
            if place?.topic == nil, replyTo == nil, editing == nil, hasTopics { return .topics }
            if case .topic(let topic)? = place, !TopicRights(account.store, id).canWrite(account.topics.topic(id, topic)) { return .closed }
        }
        // The channel answers people one by one.
        if group?.bool("is_administered_direct_messages_group") == true, place?.topic == nil, replyTo == nil { return .answer }
        if canSend(chat) { return .send }
        // Boosts lift what the group allows nobody, not what was forbidden to the user alone.
        let full = supergroupId(chat).flatMap { extras.supergroups[$0] }, needed = full?.int("unrestrict_boost_count") ?? 0
        return needed > (full?.int("my_boost_count") ?? 0) && permissions(chat).denial(.text) == .everyone ? .boost : .restricted
    }

    static let repliesChat: Int64 = 1_271_266_957

    /// Whether the open chat shows a field to write in.
    public var canWrite: Bool { composerMode() == .send }

    func composerRecord() -> Value {
        let mode = composerMode()
        let title: String
        switch mode {
        case .none, .send: title = ""
        case .filters: title = strings("Channel.EventFilter.Filters", fallback: "Filters")
        case .pinned: title = panels.pinnedList ?? ""
        case .mute: title = strings("Chat.Input.Mute", fallback: "Mute")
        case .unmute: title = strings("Chat.Input.Unmute", fallback: "Unmute")
        case .join: title = strings("Chat.Input.Join", fallback: "Join")
        case .topics: title = strings("Chat.Input.ReplyToAnswer", fallback: "Reply to message in topics")
        case .answer: title = strings("Chat.Input.ReplyToAnswer.Monoforum_New", fallback: "Select \"Reply\" in context menu to answer")
        case .closed: title = strings("Chat.Input.TopicClosed", fallback: "The topic is closed")
        case .restricted: title = restrictionText()
        case .start: title = strings("Chat.Input.StartBot", fallback: "Start")
        case .restart: title = strings("Chat.Input.Restart", fallback: "Restart")
        case .unblock: title = strings("Chat.Input.Unblock", fallback: "Unblock user")
        case .back: title = strings("Chat.Input.Return", fallback: "Return to the group")
        case .leave: title = strings("Navigation.Close", fallback: "Close")
        case .premium: title = strings("Chat.Input.PremiumRequiredState", fallback: "Only Premium users can message **%@**.\n[Learn More...](premium)").replacingFirst("%@", with: writeName)
        case .openChat: title = strings("ChatInput.OpenChat", fallback: "Open Chat")
        case .boost: title = strings("BoostGroup.ChatInput.Action", fallback: "Boost this group to send messages")
        case .news:
            title = switch newsState {
            case .none: strings("Chat.InputStateContainers.AddToNews", fallback: "Add to News")
            case .news: strings("Chat.InputStateContainers.AddedToNews", fallback: "Added to News")
            case .chats: strings("Chat.InputStateContainers.AddedToChats", fallback: "Added to Chats")
            }
        case .delete: title = strings("Chat.Input.Delete", fallback: "Delete and Leave")
        }
        let font = mode == .join || mode == .start || mode == .news && newsState != .chats ? Self.stateAccentFont : Self.stateFont
        let sides = stateSides(mode), words = mode == .premium ? Self.premiumWords(title) : []
        var record: [String: Value] = [
            "left": .string(sides.left?.icon ?? ""), "right": .string(sides.right?.icon ?? ""), "leftLabel": .string(sides.left?.label ?? ""), "rightLabel": .string(sides.right?.label ?? ""),
            "news": .string(mode == .news ? newsState.rawValue : ""), "quietNews": .bool(writeChatId.flatMap { account.store.chats[$0]?.muted } ?? false), "words": .list(words), "gift": .bool(false),
            "mode": .string(mode.rawValue),
            "title": .string(title),
            "tw": .double(Double(Self.width(title, font))),
            "ph": .string(strings("Messages.Placeholder.SentMessage", fallback: "Write a message...")),
            "av": .string(""), "bell": .string(""), "bl": .string(""), "bt": .string(""), "sched": .bool(false), "slow": .string(""), "sw": .double(0), "only": .bool(false), "ai": .bool(false),
        ]
        guard mode == .send, let id = writeChatId, let chat = account.store.chats[id] else { return .record(record) }
        // Posting in a channel (ChatInputView.inputPlaceholder, ChatInputSendAsView, ChatInputActionsShared.muteImage):
        // "Broadcast…" and the silent-post bell left of the emoji button. With a choice of senders, the avatar the
        // message goes out as stands at the field's left (34 points, 3 in).
        let channel = isBroadcast(chat)
        record["ph"] = .string(placeholder(chat))
        if !senders.isEmpty {
            switch currentSender {
            case .user(let user)?: record["av"] = .string(avatars.name(forUser: account.store.users[user], id: user, size: 34))
            case .chat(let other)?: record["av"] = .string(avatars.name(for: account.store.chats[other] ?? chat, size: 34))
            case nil:
                let me = account.store.myId ?? 0
                record["av"] = .string(avatars.name(forUser: account.store.users[me], id: me, size: 34))
            }
        }
        if channel, place == nil {
            let silent = chatSendsSilently
            record["bell"] = .string(silent ? "icon.chatChannelUnmute" : "icon.chatChannelMute")
            record["bl"] = .string(silent ? strings("VoiceOver.SilentPostOn", fallback: "Silent Broadcast On") : strings("VoiceOver.SilentPostOff", fallback: "Silent Broadcast Off"))
        }
        if chat.type == "chatTypeSecret" {
            // The self-destruct timer (ChatInputActionsShared.secretTimerImage): a clock, or the time that is set.
            let seconds = Int(chat.raw.int("message_auto_delete_time") ?? 0)
            record["bell"] = .string("icon.chatSecretTimer")
            record["bt"] = .string(seconds > 0 ? Self.shortTime(seconds, russian: strings.language.hasPrefix("ru")) : "")
            record["bl"] = .string(seconds > 0 ? strings.filled("VoiceOver.SelfDestructTimerOn", [ServiceText.period(seconds)], fallback: "Self-Destruct Timer: %@")
                                               : strings("VoiceOver.SelfDestructTimerOff", fallback: "Self-Destruct Timer: Off"))
        }
        record["sched"] = .bool(hasScheduled)
        record["gift"] = .bool(offersGift(chat))
        // The AI editor's button (ChatInputDocumentComposer.showAi).
        record["ai"] = .bool(chat.type != "chatTypeSecret" && !HistoryStore.isSecret(id))
        if case .link? = room { record["only"] = .bool(true) }
        if let left = slowModeLeft {
            let text = Self.clock(left)
            record["slow"] = .string(text)
            record["sw"] = .double(max(40, Double(Self.width(text, Self.slowFont)) + 20))
        }
        return .record(record)
    }

    private func placeholder(_ chat: ChatSummary) -> String {
        if permissions(chat).denial(.text) != nil, supergroupId(chat) != nil || chat.type == "chatTypeBasicGroup", !isBroadcast(chat) {
            return strings("Channel.Persmission.MessageBlock", fallback: "Text is not Allowed")
        }
        if let text = roomPlaceholder { return text }
        if editing != nil { return strings("Message.Placeholder.Edit", fallback: "Edit Message...") }
        if let stars = messagePrice(chat) { return strings.filled("Message.Placeholder.PaidMessage", [strings.plural("Star.List.Item.Count", stars)], fallback: "Message for %@...") }
        // A forum shown as messages: the answer goes to the topic of what it answers, everything else to General.
        if place == nil, supergroup(chat.id)?.bool("is_forum") == true, let reply = replyTo {
            if let topic = account.history.messages(chat.id).first(where: { $0.id == reply })?.topic.flatMap({ account.topics.topic(chat.id, $0) }) { return strings.filled("Message.Placeholder.ReplyToTopic", [topic.name], fallback: "Reply to %@...") }
        } else if place == nil, supergroup(chat.id)?.bool("is_forum") == true { return strings("Message.Placeholder.MessageInGeneral", fallback: "Message in General...") }
        if !botPlaceholder.isEmpty { return botPlaceholder }
        if place == .scheduled { return strings("Messages.Placeholder.Scheduled", fallback: "Schedule a message...") }
        if case .comments? = place { return strings("Messages.Placeholder.Comment", fallback: "Comment...") }
        if case .topic(.thread)? = place { return strings("Messages.Placeholder.Reply", fallback: "Reply...") }
        if isBroadcast(chat) {
            return chatSendsSilently ? strings("Messages.Placeholder.SilentBroadcast", fallback: "Silent Broadcast...") : strings("Messages.Placeholder.Broadcast", fallback: "Broadcast a message…")
        }
        if isAnonymous(chat), currentSender == .chat(chat.id) { return strings("Messages.Placeholder.Anonymous", fallback: "Send Anonymously...") }
        if isHidden { return alkuL("Скрытое сообщение 🤫", "Hidden message 🤫") }
        return strings("Messages.Placeholder.SentMessage", fallback: "Write a message...")
    }

    private func restrictionText() -> String {
        guard let id = writeChatId, let chat = account.store.chats[id] else { return "" }
        if room != nil { return roomFullText }
        if chat.type == "chatTypeSecret" {
            let name = chat.userId.flatMap { account.store.users[$0]?.firstName } ?? chat.title
            return strings.filled("Chat.Input.SecretChat.WaitingToUserOnline", [name], fallback: "Waiting for %@ to get online...")
        }
        if memberStatus(chat)?.type == "chatMemberStatusBanned" { return strings("Chat.Comments.Kicked", fallback: "You have been blocked from posting comments.") }
        return text(permissions(chat).denial(.text) ?? .everyone, .text)
    }

    /// shortTimeIntervalString: "5s", "2m", "1h", "3d", "1w".
    static func shortTime(_ seconds: Int, russian: Bool) -> String {
        for (size, en, ru) in [(604_800, "w", "н"), (86_400, "d", "д"), (3_600, "h", "ч"), (60, "m", "м")] where seconds >= size { return "\(seconds / size)" + (russian ? ru : en) }
        return "\(seconds)" + (russian ? "с" : "s")
    }

    /// Whether the open chat is a secret one with nothing in it yet: the Mac tells there what secret chats do.
    func showsSecretFacts(_ chat: ChatSummary) -> Bool {
        chat.type == "chatTypeSecret" && chat.lastMessage == nil && account.history.messages(chat.id).isEmpty
    }

    static let slowFont = LoomShapedFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    static let stateFont = LoomShapedFont.systemFont(ofSize: 14)
    static let stateAccentFont = LoomShapedFont.systemFont(ofSize: 14, weight: .medium)

    public func publishComposer() {
        let value = composerRecord()
        for emit in composerEmitters.values { emit(value) }
    }

    /// The state bar's button.
    func composerAction() {
        if composerMode() == .pinned { panels.onPinnedList?(); return }
        guard let id = writeChatId, let chat = account.store.chats[id] else { return }
        func send(_ requests: [TDObject]) {
            guard let first = requests.first else { return }
            account.client.send(first) { [weak self] result in
                if result.type == "error" { self?.onNotice?(result.string("message") ?? "") } else { send(Array(requests.dropFirst())) }
            }
        }
        switch composerMode() {
        case .premium: onState?("premium"); return
        case .boost: onState?("boost"); return
        case .news: onState?("news"); return
        case .openChat:
            guard case .topic(.savedMessages(let topic))? = place else { return }
            switch account.topics.topic(id, .savedMessages(topic))?.peer {
            case .user(let user)?: onState?("open:\(user)")
            case .chat(let chat)?: onState?("open:\(chat)")
            default: break
            }
            return
        default: break
        }
        let start = TDObject("sendBotStartMessage", ["bot_user_id": chat.userId ?? 0, "chat_id": id, "parameter": pendingStart?.chat == id ? pendingStart?.parameter ?? "" : ""])
        let unblock = Account.blockRequest(chat.userId ?? 0, false)
        switch composerMode() {
        case .filters: onFilters?()
        case .mute, .unmute:
            let mute = composerMode() == .mute
            send([TDObject("setChatNotificationSettings", [
                "chat_id": id,
                "notification_settings": ["@type": "chatNotificationSettings", "use_default_mute_for": false, "mute_for": mute ? 366 * 24 * 3600 : 0,
                                          "use_default_sound": true, "use_default_show_preview": true, "use_default_mute_stories": true,
                                          "use_default_story_sound": true, "use_default_show_story_poster": true,
                                          "use_default_disable_pinned_message_notifications": true,
                                          "use_default_disable_mention_notifications": true],
            ])])
        case .join:
            // The app's own (peerActions) says so when it became a request to join.
            if let onJoin { onJoin(id) } else { send([TDObject("joinChat", ["chat_id": id])]) }
        case .start:
            send([start])
            if pendingStart != nil { pendingStart = nil; publishComposer(); onLayout?() }
        case .restart: send([unblock, start])
        case .unblock: send([unblock])
        case .back:
            guard let me = account.store.myId else { return }
            send([TDObject("addChatMember", ["chat_id": id, "user_id": me, "forward_limit": 0])])
        case .delete: onDeleteChat?(id)
        case .leave: panels.onBack?()
        case .none, .send, .topics, .answer, .closed, .restricted, .pinned, .premium, .boost, .news, .openChat: break
        }
    }
}

/// What stands beside the state bars and the field (ChatState.AdditionAction, ChatInputActionsShared).
extension ChatPaneLibrary {
    /// Where the open channel is for the user: nowhere, in News only, or among the chats too.
    enum NewsState: String { case none = "add", news, chats }

    var newsState: NewsState {
        guard let chat = writeChatId.flatMap({ account.store.chats[$0] }), memberStatus(chat)?.type != "chatMemberStatusLeft" else { return .none }
        return supergroup(chat.id)?.bool("is_hidden_from_chat_lists") == true ? .news : .chats
    }

    /// `newsState` for the bar's menu: "add", "news" or "chats"; nil when the open chat has no such bar.
    public var newsPlace: String? { composerMode() == .news ? newsState.rawValue : nil }

    /// Stars for one message here (sendPaidMessageStars), when they are asked.
    func messagePrice(_ chat: ChatSummary) -> Int? {
        let full = chat.type == "chatTypePrivate" ? chat.userId.flatMap { extras.users[$0] } : supergroupId(chat).flatMap { extras.supergroups[$0] }
        if supergroup(chat.id) != nil, isAdmin(chat) || supergroup(chat.id)?.bool("is_administered_direct_messages_group") == true { return nil }
        return full?.int("outgoing_paid_message_star_count").flatMap { $0 > 0 ? Int($0) : nil }
    }

    /// The first name of who the open private chat is with.
    var writeName: String {
        guard let chat = writeChatId.flatMap({ account.store.chats[$0] }) else { return "" }
        return chat.userId.flatMap { account.store.users[$0]?.firstName }.flatMap { $0.isEmpty ? nil : $0 } ?? chat.title
    }

    /// Glass circles at the bar's ends: a channel's direct messages at the left (for its members) and a gift to it at the
    /// right; what a group for announcements is.
    func stateSides(_ mode: ComposerMode) -> (left: (icon: String, label: String)?, right: (icon: String, label: String)?) {
        guard let chat = writeChatId.flatMap({ account.store.chats[$0] }), let group = supergroup(chat.id) else { return (nil, nil) }
        if group.bool("is_broadcast_group"), mode == .mute || mode == .unmute { return (nil, ("icon.stateInfo", strings("VoiceOver.Common.Info", fallback: "Info"))) }
        guard mode == .news else { return (nil, nil) }
        let direct = newsState != .none && group.bool("has_direct_messages_group")
        let gifts = supergroupId(chat).flatMap { extras.supergroups[$0] }?.bool("can_send_gift") == true
        return (direct ? ("icon.stateSuggest", strings("VoiceOver.SuggestPost", fallback: "Suggest Post")) : nil, gifts ? ("icon.stateGift", strings("VoiceOver.Common.Gift", fallback: "Gift")) : nil)
    }

    /// The gift button in an empty field: in Saved Messages, and with people who (or whose user) want it shown.
    func offersGift(_ chat: ChatSummary) -> Bool {
        guard place == nil, room == nil, chat.type == "chatTypePrivate", let user = chat.userId, account.store.users[user]?.type != "userTypeBot" else { return false }
        if chat.id == account.store.myId { return true }
        return extras.users[user]?.object("gift_settings")?.bool("show_gift_button") == true
    }

    /// "Only Premium users can message **Name**.\n[Learn More...](premium)" as styled pieces.
    static func premiumWords(_ text: String) -> [Value] {
        var pieces: [Value] = [], bold = false
        let parts = text.components(separatedBy: "\n")
        for piece in (parts.first ?? "").components(separatedBy: "**") {
            if !piece.isEmpty { pieces.append(.record(["text": .string(piece), "weight": .string(bold ? "medium" : "regular")])) }
            bold.toggle()
        }
        if parts.count > 1, let end = parts[1].firstIndex(of: "]") {
            pieces.append(.record(["text": .string("\n" + parts[1][..<end].dropFirst()), "color": .string("link")]))
        }
        return pieces
    }
}
