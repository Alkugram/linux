import Foundation
import TDClient

/// The words of service messages ("X pinned …"), as ServiceMessageText and ChatServiceContent put them on the Mac.
public struct ServiceText {
    public struct Piece: Equatable {
        public var text: String
        public var bold: Bool
        /// What a click does: "peer:<id>", "reply:<message id>" or "call".
        public var link: String?

        public init(_ text: String, bold: Bool = false, link: String? = nil) {
            self.text = text
            self.bold = bold
            self.link = link
        }
    }

    /// What the words need to know of the account, and the app's strings (set once by the app).
    public struct Context {
        public var localize: (_ key: String, _ english: String) -> String = { _, english in english }
        /// A string with plural forms: the form for a count, with its number placeholder still in it.
        public var plural: (_ key: String, _ english: String, _ count: Int) -> String = { _, english, _ in english }
        public weak var store: Store?
        /// A message of a chat that is loaded (what was pinned, the checklist a task belongs to).
        public var message: (_ chat: Int64, _ id: Int64) -> HistoryMessage? = { _, _ in nil }
        public init() {}

        public func name(_ peer: Int64?, short: Bool = false) -> String {
            guard let peer else { return "" }
            if let user = store?.users[peer] { return short && !user.firstName.isEmpty ? user.firstName : user.name }
            return store?.chats[peer]?.title ?? localize("Chat.Service.Premium.Unknown", "Unknown user")
        }
        func isChannel(_ chat: Int64) -> Bool { store?.chats[chat]?.raw.object("type")?.bool("is_channel") ?? false }
        func isPrivate(_ chat: Int64) -> Bool { ["chatTypePrivate", "chatTypeSecret"].contains(store?.chats[chat]?.type ?? "") }
    }

    /// Used by every preview and row; the app fills it.
    nonisolated(unsafe) public static var context = Context()

    // MARK: - Templates

    /// Puts values into a string of the Mac's tables: `%1$@`, `%@`, `%2$d`, `{name}`; `**bold**` and `[link](open)` become
    /// pieces of their own.
    public static func fill(_ template: String, _ values: [Piece], named: [String: [Piece]] = [:]) -> [Piece] {
        var pieces: [Piece] = [], plain = "", bold = false, linked: String?, next = 0
        func flush() {
            if !plain.isEmpty { pieces.append(Piece(plain, bold: bold, link: linked)); plain = "" }
        }
        func put(_ value: Piece) {
            flush()
            guard !value.text.isEmpty else { return }
            pieces.append(Piece(value.text, bold: value.bold || bold, link: value.link ?? linked))
        }
        let chars = Array(template)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "*", i + 1 < chars.count, chars[i + 1] == "*" {
                flush(); bold.toggle(); i += 2
            } else if c == "[", let end = chars[i...].firstIndex(of: "]"), end + 1 < chars.count, chars[end + 1] == "(",
                      let close = chars[end...].firstIndex(of: ")") {
                flush()
                linked = "call"
                plain = String(chars[(i + 1)..<end])
                flush()
                linked = nil
                i = close + 1
            } else if c == "{", let end = chars[i...].firstIndex(of: "}"), let value = named[String(chars[(i + 1)..<end])] {
                for (index, piece) in value.enumerated() {
                    if index > 0 { plain += ", " }
                    put(piece)
                }
                i = end + 1
            } else if c == "%" {
                var j = i + 1, digits = ""
                while j < chars.count, chars[j].isNumber { digits.append(chars[j]); j += 1 }
                var position: Int?
                if j < chars.count, chars[j] == "$", let number = Int(digits) { position = number - 1; j += 1 } else if !digits.isEmpty { j = chars.count }
                if j < chars.count, chars[j] == "@" || chars[j] == "d" {
                    let index = position ?? next
                    if position == nil { next += 1 }
                    if values.indices.contains(index) { put(values[index]) }
                    i = j + 1
                } else {
                    plain.append(c); i += 1
                }
            } else {
                plain.append(c); i += 1
            }
        }
        flush()
        return pieces
    }

    // MARK: - Amounts

    /// "$4.99"; Stars as "50 Stars" (formatCurrencyAmount).
    public static func money(_ amount: Int64, _ currency: String) -> String {
        if currency == "XTR" { return stars(amount) }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.locale = Locale(identifier: "en_US")
        let value = Double(amount) / pow(10, Double(formatter.maximumFractionDigits))
        return formatter.string(from: NSNumber(value: value)) ?? "\(value) \(currency)"
    }

    public static func stars(_ count: Int64) -> String {
        context.plural("Star.List.Item.Count", count == 1 ? "%d Star" : "%d Stars", Int(count)).replacingOccurrences(of: "%d", with: Numbers.spaced(Int(count)))
    }

    /// TON from its smallest units (a billionth) or, for prices, hundredths.
    public static func grams(_ amount: Int64, unit: Double = 1_000_000_000) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 9
        return (formatter.string(from: NSNumber(value: Double(amount) / unit)) ?? "\(amount)") + " TON"
    }

    /// A GiftResalePrice, a SuggestedPostPrice or a starAmount.
    public static func price(_ value: TDObject?) -> String {
        guard let value else { return "" }
        if let cents = value.int("gram_cent_count") { return grams(cents, unit: 100) }
        return stars(value.int("star_count") ?? 0)
    }

    /// "5 minutes", "2 days" (autoremoveLocalized).
    public static func period(_ seconds: Int) -> String {
        func form(_ unit: String, _ count: Int) -> String {
            context.plural("Timer.\(unit)", "%d \(count == 1 ? String(unit.dropLast()) : unit)".lowercased(), count).replacingOccurrences(of: "%d", with: "\(count)")
        }
        let day = 86400
        if seconds < 60 { return form("Seconds", seconds) }
        if seconds < 3600 { return form("Minutes", seconds / 60) }
        if seconds < day { return form("Hours", seconds / 3600) }
        if seconds < 7 * day { return form("Days", seconds / day) }
        let weeks = seconds / (7 * day)
        return weeks >= 4 ? form("Months", weeks / 4) : form("Weeks", weeks)
    }

    /// "0:32", "1:02:03" (String.durationTransformed).
    public static func duration(_ seconds: Int) -> String {
        let h = seconds / 3600, m = seconds % 3600 / 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    public static func date(_ timestamp: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = TimeFormat.locale
        formatter.setLocalizedDateFormatFromTemplate("dMMMjm")
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(timestamp)))
    }

    // MARK: - Messages

    public static func string(_ message: TDObject) -> String? { pieces(message).map { $0.map(\.text).joined() } }

    /// The words of a service message; nil for a message that is not one (or has no words here).
    public static func pieces(_ message: TDObject) -> [Piece]? {
        guard let content = message.object("content") else { return nil }
        let context = Self.context, l = context.localize
        let chat = message.int("chat_id") ?? 0
        let sender = message.object("sender_id").flatMap { $0.int("user_id") ?? $0.int("chat_id") }
        let mine = message.bool("is_outgoing") || (sender != nil && sender == context.store?.myId)
        let channel = context.isChannel(chat)
        let who = mine ? Piece(l("Chat.Service.You", "You"), bold: true, link: sender.map { "peer:\($0)" })
            : Piece(context.name(sender), bold: true, link: sender.map { "peer:\($0)" })
        func peer(_ id: Int64?, short: Bool = false) -> Piece { Piece(context.name(id, short: short), bold: true, link: id.map { "peer:\($0)" }) }
        func other() -> Piece { peer(context.store?.chats[chat]?.userId ?? chat, short: true) }
        func text(_ key: String, _ english: String, _ values: Piece...) -> [Piece] { fill(l(key, english), values) }
        func plain(_ value: String) -> Piece { Piece(value) }
        /// "%1$@ invited %2$@" with several people in the second place.
        func list(_ key: String, _ english: String, _ ids: [Int64]) -> [Piece] {
            fill(l(key, english).replacingOccurrences(of: "%2$@", with: "{people}"), [who], named: ["people": ids.map { peer($0) }])
        }

        switch content.type {
        case "messageBasicGroupChatCreate", "messageSupergroupChatCreate":
            return channel ? text("ChatService.ChannelCreated", "Channel created")
                : text("Chat.Service.Group.Created1", "%1$@ created the group \"%2$@\"", who, plain(content.string("title") ?? ""))
        case "messageChatChangeTitle":
            let title = plain(content.string("title") ?? "")
            return channel ? text("Chat.Service.Channel.UpdatedTitle", "Channel renamed to \"%@\"", title)
                : text("Chat.Service.Group.UpdatedTitle1", "%1$@ changed the group name to \"%2$@\"", who, title)
        case "messageChatChangePhoto":
            return channel ? text("Chat.Service.Channel.UpdatedPhoto", "Channel photo updated") : text("Chat.Service.Group.UpdatedPhoto", "%@ updated group photo", who)
        case "messageChatDeletePhoto":
            return channel ? text("Chat.Service.Channel.RemovedPhoto", "Channel photo removed") : text("Chat.Service.Group.RemovedPhoto", "%@ removed group photo", who)
        case "messageChatAddMembers":
            let ids = content.ints("member_user_ids")
            if ids.isEmpty || ids == [sender] {
                return channel ? text("ChatService.JoinedChannel", "You joined the channel") : text("Chat.Service.Group.AddedSelf", "%@ joined the group", who)
            }
            return list("Chat.Service.Group.AddedMembers1", "%1$@ invited %2$@", ids)
        case "messageChatDeleteMember":
            let id = content.int("user_id")
            return id == sender ? text("Chat.Service.Group.RemovedSelf", "%@ left the group", who)
                : list("Chat.Service.Group.RemovedMembers1", "%1$@ removed %2$@", [id ?? 0])
        case "messageChatJoinByLink":
            return text("Chat.Service.Group.JoinedByLink", "%@ joined the group via invite link", who)
        case "messageChatJoinByRequest":
            if mine {
                return channel ? text("ChatService.JoinedChannelByRequest", "Your request to join the channel was approved")
                    : text("ChatService.JoinedGroupByRequest", "Your request to join the group was approved")
            }
            return channel ? text("ChatService.UserJoinedChannelByRequest", "%@ joined the channel by request", who)
                : text("ChatService.UserJoinedGroupByRequest", "%@ was accepted to the group", who)
        case "messageChatJoinFromCommunity":
            return mine ? text("TextUtils.JoinedViaCommunityYou", "You joined the group via community") : text("TextUtils.JoinedViaCommunity", "%1$@ joined the group via community", who)
        case "messageChatAddedToCommunity":
            // The community's title takes a request of its own: AlkuGram's words, without it.
            return channel ? text("AlkuGram.Service.ChannelInCommunity", "The channel was added to a community") : text("AlkuGram.Service.GroupInCommunity", "%1$@ added this group to a community", who)
        case "messageChatRemovedFromCommunity":
            return text("TextUtils.RemovedFromCommunity", "Removed from a community")
        case "messageChatOwnerLeft":
            return text("Notification.GroupCreatorChangePending", "%2$@ will become the new main admin in 7 days if %1$@ does not return.", who, peer(content.int("new_owner_user_id")))
        case "messageChatOwnerChanged":
            return text("Notification.GroupCreatorChangeApplied", "%1$@ has transferred ownership of the group to %2$@.", who, peer(content.int("new_owner_user_id")))
        case "messageChatUpgradeTo", "messageChatUpgradeFrom":
            return text("Chat.Service.Group.MigratedToSupergroup", "This group was upgraded to a supergroup")
        case "messageChatHasProtectedContentToggled":
            return content.bool("new_has_protected_content") ? text("ChatService.CopyProtection.SharingDisabled", "%1$@ disabled sharing in this chat", who)
                : text("ChatService.CopyProtection.SharingEnabled", "%1$@ enabled sharing in this chat", who)
        case "messageChatHasProtectedContentDisableRequested":
            return content.bool("is_expired") ? text("ChatService.CopyProtection.RequestExpired", "Sharing request has expired")
                : text("ChatService.CopyProtection.WouldLikeEnable", "%1$@ would like to enable sharing", who)
        case "messagePinMessage":
            let id = content.int("message_id") ?? 0
            var pinned = l("Chat.Service.PinnedMessage", "pinned message")
            if let target = context.message(chat, id) {
                let words = MessagePreview.text(TDObject("message", ["content": target.content?.fields ?? [:], "chat_id": chat])).replacingOccurrences(of: "\n", with: " ")
                if !words.isEmpty { pinned = words.count > 30 ? words.prefix(30) + "…" : words }
            }
            return text("Chat.Service.Group.UpdatedPinnedMessage1", "%1$@ pinned \"%2$@\"", who, Piece(pinned, link: id == 0 ? nil : "reply:\(id)"))
        case "messageScreenshotTaken":
            return text("Chat.Service.Group.TookScreenshot", "%@ took a screenshot!", who)
        case "messageChatSetBackground":
            let same = (content.int("old_background_message_id") ?? 0) != 0
            if mine {
                if same { return text("ChatService.YouChangedToSameWallpaper", "You set the same wallpaper as your chat partner") }
                return content.bool("only_for_self") || !context.isPrivate(chat) ? text("ChatService.YouChangedWallpaper", "You set a new wallpaper for this chat")
                    : text("ChatService.YouChangedWallpaperBoth", "You set a new wallpaper for %@ and you", other())
            }
            return same ? text("ChatService.ChangedToSameWallpaper", "%1$@ set the same wallpaper for this chat", who)
                : text("ChatService.ChangedWallpaper", "%1$@ set a new wallpaper for this chat", who)
        case "messageChatSetTheme":
            let theme = content.object("theme")
            if let gift = theme?.object("gift_theme")?.object("gift") {
                let name = plain("\(gift.string("title") ?? "") #\(gift.int("number") ?? 0)")
                return mine ? text("Chat.Theme.SelfSet", "You set %1$@ as a new theme for this chat.", name) : text("Chat.Theme.OtherSet", "%1$@ set %2$@ as a new theme for this chat.", who, name)
            }
            let name = theme?.string("name") ?? ""
            if name.isEmpty { return mine ? text("Chat.Service.DisabledTheme.You", "You disabled the chat theme") : text("Chat.Service.DisabledTheme", "%1$@ disabled the chat theme", who) }
            return mine ? text("Chat.Service.UpdateTheme.You", "You changed the chat theme to %@", plain(name)) : text("Chat.Service.UpdateTheme", "%1$@ changed the chat theme to %2$@", who, plain(name))
        case "messageChatSetMessageAutoDeleteTime":
            let seconds = Int(content.int("message_auto_delete_time") ?? 0), time = plain(period(seconds))
            let source = content.int("from_user_id") ?? 0
            if channel { return seconds > 0 ? text("Chat.Service.Channel.SetTimer", "Messages in this channel will be automatically deleted after %@", time) : text("Chat.Service.Channel.DisabledTimer", "Messages in this channel will no longer be automatically deleted") }
            if mine {
                if seconds == 0 { return text("Chat.Service.SecretChat.DisabledTimer.Self1", "You disabled the auto-delete timer") }
                return source != 0 ? text("Chat.AutoremoveTimerSetUserGlobalYou", "You set a self-destruct timer for all chats.\nAll new messages in this chat will be automatically deleted %1$@ after they're sent.", time)
                    : text("Chat.Service.SecretChat.SetTimer.Self1", "You set messages to auto-delete after %@", time)
            }
            if !context.isPrivate(chat) { return seconds > 0 ? text("Chat.Service.Group.SetTimer", "A group admin set messages to auto-delete after %@", time) : text("Chat.Service.Group.DisabledTimer", "A group admin disabled the auto-delete timer") }
            if seconds == 0 { return text("Chat.Service.SecretChat.DisabledTimer1", "%@ disabled the auto-delete timer", who) }
            return source != 0 ? text("Chat.AutoremoveTimerSetUserGlobal", "%1$@ uses a self-destruct timer for all chats.\nAll new messages in this chat will be automatically deleted after %2$@ they are sent.", who, time)
                : text("Chat.Service.SecretChat.SetTimer1", "%@ set messages to auto-delete after %@", who, time)
        case "messageChatBoost":
            let count = Int(content.int("boost_count") ?? 1)
            if count <= 1 { return mine ? text("Notification.Boost.SingleYou", "You boosted the group") : text("Notification.Boost.Single", "%1$@ boosted the group", who) }
            let times = plain(context.plural("Notification.Boost.Times", "%@ times", count).replacingOccurrences(of: "%@", with: "\(count)").replacingOccurrences(of: "%d", with: "\(count)"))
            return mine ? text("Notification.Boost.MultipleYou", "You boosted the group %1$@", times) : text("Notification.Boost.Multiple", "%1$@ boosted the group %2$@", who, times)
        case "messageForumTopicCreated":
            return text("Chat.Service.Group.TopicCreated", "The topic \"%2$@\" was created", plain(""), plain(content.string("name") ?? ""))
        case "messageForumTopicEdited":
            let name = content.string("name") ?? ""
            if !name.isEmpty {
                return mine ? text("Chat.Service.Group.TopicEdited.You.Title", "You changed topic name to \"%1$@\"", plain(name)) : text("Chat.Service.Group.TopicEdited.Title", "%1$@ changed the topic name to \"%2$@\"", who, plain(name))
            }
            if (content.int("icon_custom_emoji_id") ?? 0) == 0 {
                return mine ? text("Chat.Service.Group.TopicEdited.You.Icon.Removed", "You removed the icon") : text("Chat.Service.Group.TopicEdited.Icon.Removed", "%1$@ removed the icon", who)
            }
            // The new icon is a custom emoji, which has no words.
            return text("AlkuGram.Service.TopicIcon", "%1$@ changed the topic icon", who)
        case "messageForumTopicIsClosedToggled":
            let closed = content.bool("is_closed")
            if mine { return closed ? text("Chat.Service.Group.TopicEdited.You.Paused", "You closed the topic") : text("Chat.Service.Group.TopicEdited.You.Resumed", "You reopened the topic") }
            return closed ? text("Chat.Service.Group.TopicEdited.Paused", "%1$@ closed the topic", who) : text("Chat.Service.Group.TopicEdited.Resumed", "%1$@ reopened the topic", who)
        case "messageForumTopicIsHiddenToggled":
            let hidden = content.bool("is_hidden")
            if mine { return hidden ? text("Chat.Service.Group.TopicEdited.You.Hided", "You hid the general topic") : text("Chat.Service.Group.TopicEdited.You.Unhided", "You unhid the general topic") }
            return hidden ? text("Chat.Service.Group.TopicEdited.Hided", "%1$@ hid the general topic", who) : text("Chat.Service.Group.TopicEdited.Unhided", "%1$@ unhid the general topic", who)
        case "messageSuggestProfilePhoto":
            return mine ? text("Chat.Service.YouSuggestedPhoto", "You suggested a profile photo") : text("Chat.Service.SuggestedPhoto", "%@ suggests this photo for your Telegram profile", who)
        case "messageSuggestBirthdate":
            return mine ? text("Chat.Service.Birthday.SuggestedToOther", "You suggested %@ to add a birthday", other()) : text("Chat.Service.Birthday.SuggestedToYou", "%@ suggested you add your birthday", who)
        case "messageCustomServiceAction":
            return [plain(content.string("text") ?? "")]
        case "messageContactRegistered":
            return text("Chat.Service.PeerJoinedTelegram", "%@ joined Telegram", who)
        case "messageExpiredPhoto": return text("ChatList.Service.DestructingPhoto", "self-destructing photo")
        case "messageExpiredVideo": return text("ChatList.Service.DestructingVideo", "self-destructing video")
        case "messageExpiredVideoNote": return text("Chat.List.InstantVideo", "Video message")
        case "messageExpiredVoiceNote": return text("Chat.List.Voice", "Voice Message")
        case "messageProximityAlertTriggered":
            func party(_ key: String) -> Int64? { content.object(key).flatMap { $0.int("user_id") ?? $0.int("chat_id") } }
            let traveler = party("traveler_id"), watcher = party("watcher_id"), me = context.store?.myId
            let meters = content.int("distance") ?? 0
            let distance = plain(meters >= 1000 ? String(format: l("AlkuGram.Distance.Kilometers", "%.1f km"), Double(meters) / 1000) : l("AlkuGram.Distance.Meters", "%d m").replacingOccurrences(of: "%d", with: "\(meters)"))
            if traveler == me { return text("Notification.ProximityYouReached_1", "You are now within %1$@ from %2$@", distance, peer(watcher)) }
            if watcher == me { return text("Notification.ProximityReachedYou_1", "%1$@ is now within %2$@ from you", peer(traveler), distance) }
            return text("Notification.ProximityReached_1", "%1$@ is now within %2$@ from %3$@", peer(traveler), distance, peer(watcher))

        // Calls.
        case "messageVideoChatStarted":
            if channel { return text("Chat.Service.VoiceChatStarted.Channel1", "[Live stream](open) started") }
            return mine ? text("Chat.Service.VoiceChatStartedYou", "You started a [video chat](open)") : text("Chat.Service.VoiceChatStarted", "%1$@ started a [video chat](open)", who)
        case "messageVideoChatEnded":
            let time = plain(period(Int(content.int("duration") ?? 0)))
            if channel { return text("Chat.Service.VoiceChatFinished.Channel1", "Live stream ended (%1$@)", time) }
            return mine ? text("Chat.Service.VoiceChatFinishedYou", "You ended the video chat (%@)", time) : text("Chat.Service.VoiceChatFinished", "%1$@ ended the video chat (%2$@)", who, time)
        case "messageVideoChatScheduled":
            let when = plain(date(content.int("start_date") ?? 0))
            if channel { return text("Chat.Service.VoiceChatScheduled.Channel1", "[Live Stream](open) scheduled for %@", when) }
            return mine ? text("Chat.Service.VoiceChatScheduledYou", "You scheduled a [video chat](open) for %1$@", when) : text("Chat.Service.VoiceChatScheduled", "%1$@ scheduled a [video chat](open) for %2$@", who, when)
        case "messageInviteVideoChatParticipants":
            let ids = content.ints("user_ids")
            if !mine, let me = context.store?.myId, ids == [me] { return text("Chat.Service.VoiceChatInvitationForYou", "%1$@ invited you to the [video chat](open)", who) }
            let names = plain(ids.map { context.name($0) }.joined(separator: ", "))
            return mine ? text("Chat.Service.VoiceChatInvitationByYou", "You invited %1$@ to the [video chat](open)", names) : text("Chat.Service.VoiceChatInvitation", "%1$@ invited %2$@ to the [video chat](open)", who, names)

        // Checklists and polls.
        case "messageChecklistTasksDone":
            let list = context.message(chat, content.int("checklist_message_id") ?? 0)?.content?.object("list")
            let done = content.ints("marked_as_done_task_ids"), undone = content.ints("marked_as_not_done_task_ids")
            let names = (done.isEmpty ? undone : done).map { id in
                Piece("\"\(list?.objects("tasks").first { $0.int("id") == id }?.object("text")?.string("text") ?? "#\(id)")\"", bold: true)
            }
            let key = "Chat.Service.Todo.Marked.\(done.isEmpty ? "Undone" : "Done")\(mine ? ".You" : "")"
            return fill(l(key, "\(mine ? "You" : "{author}") marked {values} as \(done.isEmpty ? "not " : "")done."), [], named: ["author": [who], "values": names])
        case "messageChecklistTasksAdded":
            let list = context.message(chat, content.int("checklist_message_id") ?? 0)?.content?.object("list")
            let names = content.objects("tasks").map { Piece("\"\($0.object("text")?.string("text") ?? "")\"", bold: true) }
            let many = names.count > 1
            return fill(l("Chat.Service.Todo.Added\(many ? ".Multi" : "")\(mine ? ".You" : "")", "\(mine ? "You" : "{author}") added \(many ? "new tasks" : "a new task") {values} to {task}."), [],
                        named: ["author": [who], "values": names, "task": [Piece("\"\(list?.object("title")?.string("text") ?? "")\"", bold: true)]])
        case "messagePollOptionAdded":
            return text("ChatService.PollOptionAppended", "%1$@ added a new option: %2$@", who, plain(content.object("text")?.string("text") ?? ""))
        case "messagePollOptionDeleted":
            return text("ChatService.PollOptionDeleted", "%1$@ deleted an option: %2$@", who, plain(content.object("text")?.string("text") ?? ""))

        // Bots and games.
        case "messageGameScore":
            let score = Int(content.int("score") ?? 0)
            let game = context.message(chat, content.int("game_message_id") ?? 0)?.content?.object("game")?.string("title") ?? ""
            let words = context.plural("ChatList.Service.GameScored1", "scored %d in %@", score).replacingOccurrences(of: "%d", with: "\(score)")
            return [who, plain(" ")] + fill(words, [plain(game.isEmpty ? "🎮" : game)])
        case "messageBotWriteAccessAllowed":
            let reason = content.object("reason")
            switch reason?.type {
            case "botWriteAccessAllowReasonConnectedWebsite": return text("Chat.Service.BotPermissionAllowed", "You allowed this bot to message you when you logged in on %@", plain(reason?.string("domain_name") ?? ""))
            case "botWriteAccessAllowReasonLaunchedWebApp": return text("AuthSessions.MessageApp", "You allowed this bot to message you when you opened %@.", plain(reason?.object("web_app")?.string("title") ?? ""))
            case "botWriteAccessAllowReasonAddedToAttachmentMenu": return text("Chat.Service.BotWriteAllowed", "You allowed this bot to message you when you added it to your attachment menu.")
            default: return text("AlkuGram.Service.BotAllowed", "You allowed this bot to message you.")
            }
        case "messageWebAppDataSent", "messageWebAppDataReceived":
            return text("Chat.Service.WebData", "Data from the \"%@\" button was transferred to the bot.", plain(content.string("button_text") ?? ""))
        case "messageUsersShared":
            let names = content.objects("users").map { user in
                let name = [user.string("first_name"), user.string("last_name")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                return name.isEmpty ? context.name(user.int("user_id")) : name
            }
            return text("Chat.Service.PeerRequested", "You shared %1$@ with %2$@.", Piece(names.joined(separator: ", "), bold: true), other())
        case "messageChatShared":
            let shared = content.object("chat")
            return text("Chat.Service.PeerRequested", "You shared %1$@ with %2$@.", Piece(shared?.string("title").flatMap { $0.isEmpty ? nil : $0 } ?? context.name(shared?.int("chat_id")), bold: true), other())
        case "messageManagedBotCreated":
            return text("ChatService.ManagedBotCreated", "%1$@ created %2$@", who, peer(content.int("bot_user_id")))
        case "messageBotInvite":
            let id = content.int("inviter_user_id") ?? 0
            if id == 0 { return text("Bot.InvitationServiceText.YouInvited", "You were invited to this bot.") }
            return text("Bot.InvitationServiceText.InvitedYou", "%1$@ invited you to this bot.", peer(id))
        case "messagePassportDataSent", "messagePassportDataReceived":
            let types = content.type == "messagePassportDataSent" ? content.objects("types") : content.objects("elements").compactMap { $0.object("type") }
            return text("Chat.Service.SecureId.AccessGranted", "%@ received the following documents: %@", other(), plain(types.map { passport($0.type, l) }.joined(separator: ", ")))

        // Payments.
        case "messagePaymentSuccessful", "messagePaymentSuccessfulBot":
            let amount = plain(money(content.int("total_amount") ?? 0, content.string("currency") ?? "")), title = content.string("invoice_name") ?? ""
            let kind = content.bool("is_first_recurring") ? "RecurringInit" : content.bool("is_recurring") ? "RecurringUsed" : "1"
            return text("Chat.Service.PaymentSent\(kind)\(title.isEmpty ? "NoTitle" : "")", "You have successfully transferred **%1$@** to **%2$@**" + (title.isEmpty ? "" : " for **%3$@**"), amount, other(), plain(title))
        case "messagePaymentRefunded":
            return text("Chat.Service.Refund", "%@ refunded %@", peer(content.object("owner_id").flatMap { $0.int("user_id") ?? $0.int("chat_id") }), plain(money(content.int("total_amount") ?? 0, content.string("currency") ?? "")))
        case "messageGiveawayCreated":
            let count = content.int("star_count") ?? 0
            if count > 0 {
                return fill(context.plural("Chat.Service.GiveawayStarted.Stars", "%1$@ just started a giveaway of %2$d Telegram Stars for its followers.", Int(count)), [who, plain("\(count)")])
            }
            return text("Chat.Service.GiveawayStarted", "%1$@ just started a giveaway of Telegram Premium subscriptions for its followers.", who)
        case "messageGiveawayCompleted":
            let winners = Int(content.int("winner_count") ?? 0), left = Int(content.int("unclaimed_prize_count") ?? 0), suffix = content.bool("is_star_giveaway") ? ".Stars" : ""
            func plural(_ key: String, _ english: String, _ count: Int) -> [Piece] { fill(context.plural("ChatService.\(key)\(suffix)", english, count), [plain("\(count)")]) }
            if winners == 0 { return plural("GiveawayResultsNoWinners", "Due to the giveaway terms, no winners could be selected by Telegram.", left) }
            if left > 0 {
                return plural("GiveawayResultsMixedWinners", "**%d** winners of the giveaway were randomly selected by Telegram.", winners) + [plain("\n")]
                    + plural("GiveawayResultsMixedUnclaimed", "%d undistributed prizes were forwarded to channel administrators", left)
            }
            return plural("GiveawayResults", "%d winners of the giveaway were randomly selected by Telegram.", winners)
        case "messageGiveawayPrizeStars":
            return text("ChatService.StarsPrize", "You won a prize in a giveaway organized by %1$@.\n\nYour prize is %2$@.", peer(content.int("boosted_chat_id")), plain(stars(content.int("star_count") ?? 0)))
        case "messagePaidMessagesRefunded":
            let amount = plain(stars(content.int("star_count") ?? 0))
            return mine ? text("Notification.PaidMessageRefundYou", "You refunded %1$@ to %2$@", amount, other()) : text("Notification.PaidMessageRefund", "%1$@ refunded you %2$@", who, amount)
        case "messagePaidMessagePriceChanged", "messageDirectMessagePriceChanged":
            let amount = plain(stars(content.int("paid_message_star_count") ?? 0))
            return mine ? text("Notification.PaidMessagePriceChangedYou", "You changed price to %1$@ per message", amount) : text("Notification.PaidMessagePriceChanged", "%1$@ changed price to %2$@ per message", who, amount)
        case "messageUnpaidMessagesAllowedByLink":
            return mine ? text("Notification.NoPaidMessagesTokenUsedYou", "You used %@’s link to message for free", other()) : text("Notification.NoPaidMessagesTokenUsed", "%@ used your link to message you for free", who)
        case "messageSuggestedPostApproved": return text("Chat.Service.SuggestPost.Status.Approved", "🤝 Post approved.")
        case "messageSuggestedPostApprovalFailed":
            return mine ? text("Chat.Service.SuggestPost.Status.Rejected.Outgoing.LowBalance", "**%1$@** was unable to post the message, because the user did not have enough Stars.", peer(chat))
                : text("Chat.Service.SuggestPost.Status.Rejected.Incoming.LowBalance", "**%1$@** was unable to post your message, because you did not have enough Stars.", peer(chat))
        case "messageSuggestedPostDeclined":
            let comment = content.string("comment") ?? ""
            if comment.isEmpty { return mine ? text("Chat.Service.SuggestPost.Status.Rejected.Outgoing.NoComment", "You rejected the post.") : text("Chat.Service.SuggestPost.Status.Rejected.Incoming.NoComment", "**%1$@** rejected your post.", who) }
            return mine ? text("Chat.Service.SuggestPost.Status.Rejected.Outgoing.WithComment", "You rejected the post with the following comment:\n\n%1$@", plain(comment))
                : text("Chat.Service.SuggestPost.Status.Rejected.Incoming.WithComment", "**%1$@** rejected your message with the comment:\n\n%2$@", who, plain(comment))
        case "messageSuggestedPostPaid":
            let gram = content.int("gram_amount") ?? 0
            return text("Chat.Service.SuggestPost.Success.Received", "**%1$@** received **%2$@** for publishing this post", peer(chat), plain(gram > 0 ? grams(gram) : price(content.object("star_amount"))))
        case "messageSuggestedPostRefunded":
            return content.object("reason")?.type == "suggestedPostRefundReasonPostDeleted" ? text("Chat.Service.SuggestPost.Refunded.Deleted", "Suggested post was refunded because the message was deleted")
                : text("Chat.Service.SuggestPost.Refunded.User", "Suggested post was refunded due to insufficient balance")

        // Gifts (their cards are drawn by the history; these are the words over them and in the chat list).
        case "messageGift":
            let amount = plain(stars(content.object("gift")?.int("star_count") ?? 0))
            if mine { return text("Chat.Service.StarGift.SentYou", "You sent a gift for %@", amount) }
            if channel { return text("Chat.Service.StarGift.ChannelSelt", "%1$@ sent a gift to %2$@ for %3$@", who, peer(chat), amount) }
            return text("Chat.Service.StarGift.Sent", "%1$@ sent you a gift for %2$@", who, amount)
        case "messageUpgradedGift":
            let origin = content.object("origin"), gift = content.object("gift")
            let name = plain("\(gift?.string("title") ?? "") #\(gift?.int("number") ?? 0)")
            switch origin?.type {
            case "upgradedGiftOriginUpgrade", "upgradedGiftOriginPrepaidUpgrade", "upgradedGiftOriginBlockchain":
                let prepaid = origin?.type == "upgradedGiftOriginPrepaidUpgrade"
                if mine { return prepaid ? text("Notification.StarsGift.UpgradePrepaidYou", "You unpacked the gift that %@ helped upgrade", other()) : text("Notification.StarsGift.UpgradeYou", "You turned the gift from %@ into a unique collectible", other()) }
                return prepaid ? text("Notification.StarsGift.UpgradePrepaid", "%@ unboxed the gift that you helped upgrade", who) : text("Notification.StarsGift.Upgrade", "%@ turned the gift from you into a unique collectible", who)
            case "upgradedGiftOriginResale", "upgradedGiftOriginOnChainResale", "upgradedGiftOriginOnChainOffer":
                let amount = plain(origin?.object("price").map(price) ?? grams(origin?.int("gram_amount") ?? 0))
                return mine ? text("Chat.Service.Resale.You", "You bought **%1$@** for **%2$@** and gifted it to %3$@", name, amount, other()) : text("Chat.Service.Resale", "%1$@ bought **%2$@** for **%3$@** and gifted it to you", who, name, amount)
            case "upgradedGiftOriginOffer":
                let amount = plain(price(origin?.object("price")))
                return mine ? text("Chat.Service.Offer.SoldGift", "You sold **%1$@** to %2$@ for %3$@", name, other(), amount) : text("Chat.Service.Offer.BoughtGift", "You bought **%1$@** from %2$@ for %3$@", name, who, amount)
            case "upgradedGiftOriginCraft": return text("ChatService.CraftedUniqueCollectible", "You crafted a new unique collectible")
            default: return mine ? text("Notification.StarsGift.TransferYou", "You transferred a unique collectible") : text("Notification.StarsGift.Transfer", "%@ transferred a unique collectible to you", who)
            }
        case "messageRefundedUpgradedGift":
            return text("Chat.Service.StarGift.Refunded", "This gift cannot be converted to Stars because the payment related to it was refunded.")
        case "messageUpgradedGiftPurchaseOffer", "messageUpgradedGiftOnChainPurchaseOffer", "messageUpgradedGiftPurchaseOfferRejected":
            let gift = content.object("gift"), name = plain("\(gift?.string("title") ?? "") #\(gift?.int("number") ?? 0)")
            let amount = plain(content.object("price").map(price) ?? grams(content.int("gram_amount") ?? 0))
            if content.type == "messageUpgradedGiftPurchaseOfferRejected" {
                let expired = content.bool("was_expired")
                if mine { return expired ? text("ChatService.GiftOffer.ExpiredOutgoing", "The offer from **%1$@** to buy your **%2$@** for %3$@ has expired.", other(), name, amount) : text("ChatService.GiftOffer.RejectedOutgoing", "The offer from **%1$@** to buy your **%2$@** for %3$@ has rejected.", other(), name, amount) }
                return expired ? text("ChatService.GiftOffer.ExpiredIncoming", "**%1$@** didn't respond to your offer for **%2$@** - your %3$@ have been refunded.", who, name, amount) : text("ChatService.GiftOffer.RejectedIncoming", "**%1$@** rejected your offer for %2$@ — your **%3$@** have been refunded", who, name, amount)
            }
            return mine ? text("Chat.Service.Offer.SentOffer", "You offered **%1$@** for **%2$@'s** gift **%3$@**.", amount, other(), name) : text("Chat.Service.Offer.ReceivedOffer", "%1$@ offered you **%2$@** for your gift **%3$@**.", who, amount, name)
        case "messageGiftedPremium", "messageGiftedStars", "messagePremiumGiftCode":
            let amount = content.int("amount") ?? 0
            if content.type == "messagePremiumGiftCode", amount == 0 { return mine ? text("Chat.Service.GiftLink.Sent", "You sent a gift") : text("Chat.Service.GiftLink", "You received a gift") }
            let value = plain(money(amount, content.string("currency") ?? "USD"))
            return mine ? text("Chat.Service.PremiumGift.SentYou", "You sent a gift for %@", value) : text("Chat.Service.PremiumGift.Sent", "%1$@ sent you a gift for %2$@", who, value)
        case "messageGiftedGrams":
            let value = plain(grams(content.int("gram_amount") ?? 0))
            return mine ? text("Chat.Service.PremiumGift.SentYou", "You sent a gift for %@", value) : text("Chat.Service.PremiumGift.Sent", "%1$@ sent you a gift for %2$@", who, value)
        case "messageTonWalletTransfer":
            let value = plain(grams(abs(content.int("amount") ?? 0)))
            return mine ? text("AlkuGram.Service.TransferYou", "You sent %1$@ to %2$@", value, other()) : text("Chat.Service.GramTransfer", "%1$@ sent you %2$@", who, value)
        case "messageTonConnectRequest":
            return text("AlkuGram.Service.WalletRequest", "Wallet request: %1$@", plain(content.string("dapp_name") ?? ""))
        default:
            return nil
        }
    }

    private static func passport(_ type: String, _ l: (String, String) -> String) -> String {
        let keys: [String: (String, String)] = [
            "PersonalDetails": ("PersonalDetails", "Personal Details"), "Passport": ("Passport", "Passport"), "DriverLicense": ("DriversLicense", "Driver's License"),
            "IdentityCard": ("IDCard", "Identity Card"), "InternalPassport": ("InternalPassport", "Internal Passport"), "Address": ("ResidentialAddress", "Residential Address"),
            "UtilityBill": ("UtilityBill", "Utility Bill"), "BankStatement": ("BankStatement", "Bank Statement"), "RentalAgreement": ("TenancyAgreement", "Tenancy Agreement"),
            "PassportRegistration": ("PassportRegistration", "Passport Registration"), "TemporaryRegistration": ("TemporaryRegistration", "Temporary Registration"),
            "PhoneNumber": ("Phone", "Phone Number"), "EmailAddress": ("Email", "Email Address"),
        ]
        guard let (key, english) = keys[type.replacingOccurrences(of: "passportElementType", with: "")] else { return "" }
        return l("SecureId.Request.Permission.\(key)", english)
    }

    /// The messages drawn as a service line (a pill in the middle) rather than in a bubble or as a card.
    public static let types: Set<String> = [
        "messageBasicGroupChatCreate", "messageSupergroupChatCreate", "messageChatChangeTitle", "messageChatChangePhoto", "messageChatDeletePhoto",
        "messageChatAddMembers", "messageChatDeleteMember", "messageChatJoinByLink", "messageChatJoinByRequest", "messageChatJoinFromCommunity",
        "messageChatAddedToCommunity", "messageChatRemovedFromCommunity", "messageChatOwnerLeft", "messageChatOwnerChanged", "messageChatUpgradeTo",
        "messageChatUpgradeFrom", "messageChatHasProtectedContentToggled", "messageChatHasProtectedContentDisableRequested", "messagePinMessage",
        "messageScreenshotTaken", "messageChatSetBackground", "messageChatSetTheme", "messageChatSetMessageAutoDeleteTime", "messageChatBoost",
        "messageForumTopicCreated", "messageForumTopicEdited", "messageForumTopicIsClosedToggled", "messageForumTopicIsHiddenToggled",
        "messageSuggestProfilePhoto", "messageSuggestBirthdate", "messageCustomServiceAction", "messageContactRegistered", "messageExpiredPhoto",
        "messageExpiredVideo", "messageExpiredVideoNote", "messageExpiredVoiceNote", "messageProximityAlertTriggered", "messageVideoChatStarted",
        "messageVideoChatEnded", "messageVideoChatScheduled", "messageInviteVideoChatParticipants", "messageChecklistTasksDone", "messageChecklistTasksAdded",
        "messagePollOptionAdded", "messagePollOptionDeleted", "messageGameScore", "messageBotWriteAccessAllowed", "messageWebAppDataSent",
        "messageWebAppDataReceived", "messageUsersShared", "messageChatShared", "messageManagedBotCreated", "messageBotInvite", "messagePassportDataSent",
        "messagePassportDataReceived", "messagePaymentSuccessful", "messagePaymentSuccessfulBot", "messagePaymentRefunded", "messageGiveawayCreated",
        "messageGiveawayCompleted", "messageGiveawayPrizeStars", "messagePaidMessagesRefunded", "messagePaidMessagePriceChanged", "messageDirectMessagePriceChanged",
        "messageUnpaidMessagesAllowedByLink", "messageSuggestedPostApproved", "messageSuggestedPostApprovalFailed", "messageSuggestedPostDeclined",
        "messageSuggestedPostPaid", "messageSuggestedPostRefunded", "messageUpgradedGift", "messageRefundedUpgradedGift", "messageUpgradedGiftPurchaseOffer",
        "messageUpgradedGiftOnChainPurchaseOffer", "messageUpgradedGiftPurchaseOfferRejected", "messageGiftedGrams", "messageTonWalletTransfer", "messageTonConnectRequest",
    ]

    /// A message the chat list shows without its sender's name (the words name them).
    public static func isService(_ message: TDObject?) -> Bool {
        guard let type = message?.object("content")?.type else { return false }
        return types.contains(type) || ["messageGift", "messageGiftedPremium", "messageGiftedStars", "messagePremiumGiftCode", "messageCall", "messageGroupCall"].contains(type)
    }
}
