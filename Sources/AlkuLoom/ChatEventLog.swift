import AlkuCore
import Foundation
import LoomCore
import TDClient

/// Recent Actions: what members and administrators of a group or channel did in the last 48 hours (getChatEventLog), as
/// rows for the history (`HistoryThread.log`): the Mac's words for each event, and the message it is about under them.
/// The rows' messages have ids of their own, so nothing the history does with a message reaches a real one.
public final class ChatEventLog {
    /// What Filters chose (channel.eventfilter.loom).
    public struct Filter: Equatable {
        public static let all: Set<String> = ["restrictions", "newMembers", "newAdmins", "groupInfo", "deletedMessages", "editedMessages", "voiceChats", "sendMessages", "pinnedMessages", "leavingMembers", "invites"]
        public var events = Filter.all
        public var excluded: Set<Int64> = []
        public var admins: Set<Int64> = []
        public var expanded: [String] = []
        public init() {}

        /// chatEventLogFilters' fields for the chosen kinds; nil: all.
        var fields: Set<String>? {
            guard events != Self.all else { return nil }
            var fields: Set<String> = []
            for event in events {
                switch event {
                case "restrictions": fields.insert("member_restrictions")
                case "newMembers": fields.formUnion(["member_joins", "member_invites"])
                case "newAdmins": fields.formUnion(["member_promotions", "member_tag_changes"])
                case "leavingMembers": fields.insert("member_leaves")
                case "groupInfo": fields.formUnion(["info_changes", "setting_changes", "forum_changes"])
                case "invites": fields.insert("invite_link_changes")
                case "voiceChats": fields.insert("video_chat_changes")
                case "deletedMessages": fields.insert("message_deletions")
                case "editedMessages": fields.insert("message_edits")
                case "pinnedMessages": fields.insert("message_pins")
                default: break
                }
            }
            return fields
        }
        /// The administrators whose actions show; empty: everyone's.
        var users: [Int64] { excluded.isEmpty ? [] : admins.subtracting(excluded).sorted() }
        var showsNothing: Bool { fields?.isEmpty == true || !excluded.isEmpty && users.isEmpty }
    }

    public let chat: Int64
    let account: Account
    let strings: Strings
    private let isChannel: Bool
    public private(set) var filter = Filter()
    public private(set) var query = ""
    /// Oldest first.
    private var events: [TDObject] = []
    private var ids: [String: Int64] = [:]
    private var expanded: Set<Int64> = []
    private var isLoading = false, isComplete = false, turn = 0

    /// What the history shows, and the words of its service rows.
    public private(set) var messages: [HistoryMessage] = []
    public private(set) var words: [Int64: [ServiceText.Piece]] = [:]
    public var onChange: (() -> Void)?
    public var onError: ((Error) -> Void)?

    public init(account: Account, strings: Strings, chat: Int64) {
        self.account = account
        self.strings = strings
        self.chat = chat
        isChannel = account.chatRights(chat)?.isChannel == true
    }

    // MARK: Loading

    @MainActor public func show(filter: Filter? = nil, query: String? = nil) async {
        if let filter { self.filter = filter }
        if let query { self.query = query }
        turn += 1
        events = []
        expanded = []
        isLoading = false
        isComplete = self.filter.showsNothing
        rebuild()
        await loadOlder()
    }

    @MainActor public func loadOlder() async {
        guard !isLoading, !isComplete else { return }
        isLoading = true
        let turn = turn
        do {
            // Newest first.
            let page = try await account.eventLog(chat, query: query, from: events.first?.int("id") ?? 0, limit: 50, filters: filter.fields, users: filter.users)
            guard turn == self.turn else { return }
            let known = Set(events.compactMap { $0.int("id") })
            let new = page.filter { !known.contains($0.int("id") ?? 0) }
            isComplete = new.isEmpty
            events = new.reversed() + events
            await load(new)
            guard turn == self.turn else { return }
        } catch {
            guard turn == self.turn else { return }
            isComplete = true
            onError?(error)
        }
        isLoading = false
        rebuild()
    }

    /// The people and chats the events name.
    @MainActor private func load(_ events: [TDObject]) async {
        var peers: Set<Int64> = []
        for event in events {
            peers.insert(Self.peer(event.object("member_id")))
            guard let action = event.object("action") else { continue }
            for name in ["user_id", "approver_user_id", "old_linked_chat_id", "new_linked_chat_id"] { peers.insert(action.int(name) ?? 0) }
            for name in ["member_id", "participant_id"] { peers.insert(Self.peer(action.object(name))) }
            for name in ["message", "new_message", "old_message"] { peers.insert(Self.peer(action.object(name)?.object("sender_id"))) }
        }
        peers.remove(0)
        await account.loadUsers(peers.filter { $0 > 0 && account.store.users[$0] == nil })
        await account.loadChats(peers.filter { $0 < 0 && account.store.chats[$0] == nil })
    }

    static func peer(_ sender: TDObject?) -> Int64 { sender?.int("user_id") ?? sender?.int("chat_id") ?? 0 }

    // MARK: Rows

    /// Opens or closes a run of deleted messages ("show all").
    public func toggle(_ event: Int64) {
        if expanded.remove(event) == nil { expanded.insert(event) }
        rebuild()
    }

    private func id(_ event: Int64, _ part: String) -> Int64 {
        let key = "\(event)\(part)"
        if let id = ids[key] { return id }
        ids[key] = Int64(ids.count + 1)
        return Int64(ids.count)
    }

    func rebuild() {
        messages = []
        words = [:]
        var i = 0
        while i < events.count {
            let event = events[i]
            var run = [event]
            if event.object("action")?.type == "chatEventMessageDeleted" {
                while i + run.count < events.count, events[i + run.count].object("action")?.type == "chatEventMessageDeleted",
                      Self.peer(events[i + run.count].object("member_id")) == Self.peer(event.object("member_id")) { run.append(events[i + run.count]) }
            }
            i += run.count
            if run.count > 1 { put(run) } else { put(event) }
        }
        if messages.isEmpty, isComplete {
            let text = strings(!query.isEmpty || filter != Filter() ? "Channel.EventLog.EmptySearch" : isChannel ? "Channel.EventLog.EmptyText" : "Group.EventLog.EmptyText")
            service(0, "empty", 0, ServiceText.fill(text, []))
        }
        onChange?()
    }

    private func service(_ event: Int64, _ part: String, _ date: Int64, _ pieces: [ServiceText.Piece]) {
        let id = id(event, part)
        messages.append(HistoryMessage(TDObject("message", ["id": id, "chat_id": chat, "date": date, "sender_id": Account.sender(chat), "is_outgoing": false,
                                                            "content": ["@type": "messageCustomServiceAction", "text": pieces.map(\.text).joined()]])))
        words[id] = pieces
    }

    /// The message an event is about, at the event's time and without what belongs to the real one.
    private func bubble(_ event: TDObject, _ part: String, _ message: TDObject) {
        var fields = message.fields
        for name in ["interaction_info", "reply_markup", "media_album_id", "scheduling_state", "sending_state", "topic_id", "unread_reactions", "contains_unread_mention"] { fields[name] = nil }
        fields["id"] = id(event.int("id") ?? 0, part)
        fields["chat_id"] = chat
        fields["date"] = event.int("date") ?? 0
        fields["edit_date"] = 0
        messages.append(HistoryMessage(TDObject(fields)))
    }

    private func put(_ run: [TDObject]) {
        let first = run[0].int("id") ?? 0, open = expanded.contains(first)
        var names: [String] = []
        for event in run {
            let name = ServiceText.context.name(Self.peer(event.object("action")?.object("message")?.object("sender_id")), short: true)
            if !names.contains(name) { names.append(name) }
        }
        let who = names.count < 2 ? names.first ?? "" : strings.filled("EventLog.Service.And", names.dropLast().joined(separator: ", "), names[names.count - 1])
        let pieces = ServiceText.fill(strings.pluralTemplate("EventLog.Service.DeletedMessageMultiple." + (open ? "Hide" : "Show"), run.count), [actor(run[0]), .init("\(run.count)"), .init(who, bold: true)])
            .map { $0.link == "call" ? ServiceText.Piece($0.text, bold: true, link: "log:\(first)") : $0 }
        service(first, "run", run[run.count - 1].int("date") ?? 0, pieces)
        guard open else { return }
        for event in run { if let message = event.object("action")?.object("message") { bubble(event, "m", message) } }
    }

    private func put(_ event: TDObject) {
        let id = event.int("id") ?? 0, date = event.int("date") ?? 0
        guard let action = event.object("action"), let pieces = text(event, action), !pieces.isEmpty else { return }
        service(id, "s", date, pieces)
        switch action.type {
        case "chatEventMessageEdited":
            if let new = action.object("new_message") { bubble(event, "m", new) }
            let old = action.object("old_message").map { HistoryMessage($0).text } ?? ""
            service(id, "o", date, [.init(strings("Channel.EventLog.OriginalMessage"), bold: true), .init("\n" + (old.isEmpty ? strings("Channel.EventLog.Empty") : old))])
        case "chatEventMessageDeleted", "chatEventMessagePinned", "chatEventMessageUnpinned", "chatEventPollStopped":
            if let message = action.object("message") { bubble(event, "m", message) }
        default: break
        }
    }

    // MARK: Words

    private func person(_ peer: Int64) -> ServiceText.Piece { .init(ServiceText.context.name(peer), bold: true, link: "peer:\(peer)") }
    private func actor(_ event: TDObject) -> ServiceText.Piece { person(Self.peer(event.object("member_id"))) }

    /// The Mac's words for an event (ServiceEventLogItem); nil: one it does not tell about.
    func text(_ event: TDObject, _ action: TDObject) -> [ServiceText.Piece]? {
        let actor = actor(event), kind = isChannel ? "Channel" : "Group"
        typealias Piece = ServiceText.Piece
        func say(_ key: String, _ values: Piece...) -> [Piece] { ServiceText.fill(strings(key), [actor] + values) }
        func bold(_ text: String) -> Piece { Piece(text, bold: true) }
        /// The new value under the words, then the one before.
        func changed(_ pieces: [Piece], _ new: String, _ old: String, _ previous: String) -> [Piece] {
            pieces + (new.isEmpty ? [] : [Piece("\n" + new)]) + (old.isEmpty ? [] : [bold("\n" + strings(previous)), Piece("\n" + old)])
        }
        /// Words that go on from the name before them.
        func told(_ key: String, _ peer: Int64, _ rest: Piece...) -> [Piece] {
            let name = account.store.users[peer]?.username ?? ""
            var pieces = ServiceText.fill(strings(key), [person(peer), Piece(name.isEmpty ? "" : "(@\(name))")] + rest)
            if let first = pieces.first, first.link == nil, let letter = first.text.first { pieces[0].text = letter.lowercased() + first.text.dropFirst() }
            return [actor, Piece(" ")] + pieces
        }
        func link(_ name: String = "invite_link") -> Piece {
            let link = action.object(name), title = link?.string("name") ?? ""
            return bold(title.isEmpty ? (link?.string("invite_link") ?? "").replacingOccurrences(of: "https://", with: "") : title)
        }
        switch action.type {
        case "chatEventTitleChanged":
            return changed(say("\(kind).EventLog.Service.TitleUpdated"), action.string("new_title") ?? "", action.string("old_title") ?? "", "EventLog.Service.PreviousTitle")
        case "chatEventDescriptionChanged":
            let new = action.string("new_description") ?? ""
            return changed(say("\(kind).EventLog.Service.About" + (new.isEmpty ? "Removed" : "Updated")), new, action.string("old_description") ?? "", "EventLog.Service.PreviousDesc")
        case "chatEventUsernameChanged", "chatEventActiveUsernamesChanged":
            func name(_ which: String) -> String {
                let names = action.type == "chatEventUsernameChanged" ? [action.string(which + "_username") ?? ""] : action.strings(which + "_usernames")
                return names.filter { !$0.isEmpty }.map { "t.me/" + $0 }.joined(separator: ", ")
            }
            return changed(say("\(kind).EventLog.Service.Link" + (name("new").isEmpty ? "Removed" : "Updated")), name("new"), name("old"), "EventLog.Service.PreviousLink")
        case "chatEventPhotoChanged": return say("\(kind).EventLog.Service.Photo" + (action.object("new_photo") == nil ? "Removed" : "Updated"))
        case "chatEventStickerSetChanged", "chatEventCustomEmojiStickerSetChanged":
            return say("EventLog.Service." + ((action.int("new_sticker_set_id") ?? action.int("new_custom_emoji_sticker_set_id") ?? 0) == 0 ? "Removed" : "Changed") + "StickerSet")
        case "chatEventLinkedChatChanged":
            let new = action.int("new_linked_chat_id") ?? 0, other = person(new != 0 ? new : action.int("old_linked_chat_id") ?? 0)
            return say("Channel.EventLog.MessageChanged" + (new != 0 ? "Linked" : "Unlinked") + (isChannel ? "Group" : "Channel"), other)
        case "chatEventInvitesToggled": return say("Group.EventLog.Service." + (action.bool("can_invite_users") ? "Enable" : "Disable") + "Invites")
        case "chatEventSignMessagesToggled": return say("Channel.EventLog.Service." + (action.bool("sign_messages") ? "Enable" : "Disable") + "Signatures")
        case "chatEventHasProtectedContentToggled": return say("Channel.EventLog.MessageToggleNoForwards" + (action.bool("has_protected_content") ? "On" : "Off"))
        case "chatEventHasAggressiveAntiSpamEnabledToggled": return say("Channel.EventLog.Service.Antispam" + (action.bool("has_aggressive_anti_spam_enabled") ? "Enabled" : "Disabled"))
        case "chatEventIsAllHistoryAvailableToggled": return say("Channel.EventLog.Service.MessageGroupPreHistory" + (action.bool("is_all_history_available") ? "Visible" : "Hidden"))
        case "chatEventIsForumToggled": return say("Channel.EventLog.Service." + (action.bool("is_forum") ? "Enabled" : "Disabled") + "Topics")
        case "chatEventForumTopicCreated": return say("Channel.EventLog.Service.TopicCreated", bold(action.object("topic_info")?.string("name") ?? ""))
        case "chatEventForumTopicEdited": return say("Channel.EventLog.Service.TopicEdited", bold(action.object("new_topic_info")?.string("name") ?? ""))
        case "chatEventSlowModeDelayChanged":
            let delay = Int(action.int("new_slow_mode_delay") ?? 0)
            return delay == 0 ? say("Channel.EventLog.Service.DisabledSlowMode") : say("Channel.EventLog.Service.SetSlowMode1", bold(strings.span(delay)))
        case "chatEventMessageAutoDeleteTimeChanged":
            let time = Int(action.int("new_message_auto_delete_time") ?? 0)
            return time == 0 ? say("Channel.AdminLog.MessageChangedAutoremoveTimeoutRemove") : say("Channel.AdminLog.MessageChangedAutoremoveTimeoutSet", bold(strings.span(time)))
        case "chatEventBackgroundChanged": return say("Channel.EventLog.MessageChangedWallpaper")
        case "chatEventAccentColorChanged", "chatEventProfileAccentColorChanged":
            let prefix = action.type == "chatEventAccentColorChanged" ? "" : "profile_"
            let color = action.int("old_\(prefix)accent_color_id") != action.int("new_\(prefix)accent_color_id")
            let emoji = action.int("old_\(prefix)background_custom_emoji_id") != action.int("new_\(prefix)background_custom_emoji_id")
            return say(color && emoji ? "Channel.EventLog.MessageChangedNameAndBackground" : emoji ? "Channel.EventLog.MessageChangedBackgroundEmojiSet.New" : "Channel.EventLog.MessageChangedNameColorSet.New")
        case "chatEventAvailableReactionsChanged":
            let new = action.object("new_available_reactions"), list = new?.objects("reactions") ?? []
            if new?.type == "chatAvailableReactionsAll" { return say("Channel.AdminLog.ReactionsEnabled") }
            return list.isEmpty ? say("Channel.AdminLog.ReactionsDisabled") : say("Channel.AdminLog.AllowedReactionsUpdated", Piece(list.map { $0.string("emoji") ?? "⭐" }.joined(separator: " ")))

        case "chatEventMessageDeleted": return say("EventLog.Service.DeletedMessage")
        case "chatEventMessagePinned": return say("EventLog.Service.UpdatePinned")
        case "chatEventMessageUnpinned": return say("EventLog.Service.RemovePinned")
        case "chatEventPollStopped": return say("EventLog.Service.EditedMessage")
        case "chatEventMessageEdited":
            let old = action.object("old_message")?.object("content"), new = action.object("new_message")?.object("content")
            guard let new, new.type != "messageText" else { return say("EventLog.Service.EditedMessage") }
            guard old?.type != "messageText" else { return say("EventLog.Service.AddedMedia") }
            func text(_ content: TDObject?) -> String { content?.object("caption")?.string("text") ?? "" }
            return say(text(old) != text(new) ? "EventLog.Service.EditedCaption" : "EventLog.Service.EditedMedia")

        case "chatEventMemberJoined": return say("\(kind).EventLog.Service.UpdateJoin")
        case "chatEventMemberLeft": return say("\(kind).EventLog.Service.UpdateLeft")
        case "chatEventMemberJoinedByInviteLink": return say("Channel.AdminLog.JoinedViaInviteLink" + (action.bool("via_chat_folder_invite_link") ? ".ViaFolder" : ""), link())
        case "chatEventMemberJoinedByRequest": return say("Channel.AdminLog.JoinedViaRequest", link(), person(action.int("approver_user_id") ?? 0))
        case "chatEventMemberInvited": return ServiceText.fill(strings("Chat.Service.Group.AddedMembers1", fallback: "%1$@ invited %2$@"), [actor, person(action.int("user_id") ?? 0)])
        case "chatEventMemberPromoted": return promoted(action, told)
        case "chatEventMemberRestricted": return restricted(action, told)
        case "chatEventMemberTagChanged":
            let tag = action.string("new_tag") ?? "", user = action.int("user_id") ?? 0
            return [actor, Piece(" ")] + ServiceText.fill(strings("Channel.EventLog.MessageRankName"), [person(user), bold(tag.isEmpty ? strings("Channel.EventLog.Empty") : tag)])

        case "chatEventInviteLinkEdited": return say("Channel.AdminLog.EditedInviteLink", link("new_invite_link"))
        case "chatEventInviteLinkRevoked": return say("Channel.AdminLog.RevokedInviteLink", link())
        case "chatEventInviteLinkDeleted": return say("Channel.AdminLog.DeletedInviteLink", link())

        case "chatEventVideoChatCreated": return say("Channel.AdminLog.StartedVoiceChat")
        case "chatEventVideoChatEnded": return say("Channel.AdminLog.EndedVoiceChat")
        case "chatEventVideoChatMuteNewParticipantsToggled": return say("Channel.AdminLog." + (action.bool("mute_new_participants") ? "MutedNewMembers" : "AllowedNewMembersToSpeak"))
        case "chatEventVideoChatParticipantIsMutedToggled": return say("Channel.AdminLog." + (action.bool("is_muted") ? "MutedParticipant" : "UnmutedMutedParticipant"), person(Self.peer(action.object("participant_id"))))
        case "chatEventVideoChatParticipantVolumeLevelChanged":
            return say("Channel.AdminLog.UpdatedParticipantVolume", person(Self.peer(action.object("participant_id"))), bold("\((action.int("volume_level") ?? 0) / 100)%"))
        case "chatEventPermissionsChanged":
            let old = ChatRights.permissions(action.object("old_permissions")), new = ChatRights.permissions(action.object("new_permissions"))
            var words = strings("EventLog.Service.ChangedDefaultsRights")
            words = words.prefix(1).lowercased() + words.dropFirst()
            return [actor, Piece(" " + words), Piece(difference(permissions: old, new))]
        default: return nil
        }
    }

    private static let rightKeys = [
        "changeInfo": "EventLog.Service.Promote.ChangeInfo", "postMessages": "EventLog.Service.Promote.PostMessages", "editMessages": "EventLog.Service.Promote.EditMessages",
        "deleteMessages": "EventLog.Service.Promote.DeleteMessages", "inviteUsers": "EventLog.Service.Promote.AddUsers", "banUsers": "EventLog.Service.Promote.BanUsers",
        "pinMessages": "EventLog.Service.Promote.PinMessages", "manageTopics": "Channel.AdminLog.CanManageTopics", "addAdmins": "EventLog.Service.Promote.AddNewAdmins",
        "manageCalls": "Channel.AdminLog.CanManageCalls", "postStories": "Channel.EditAdmin.PostStories", "editStories": "Channel.EditAdmin.EditStories", "deleteStories": "Channel.EditAdmin.DeleteStories",
        "manageDirect": "EventLog.Service.Promote.ManageDirect", "manageWelcomeMessages": "Channel.EditAdmin.Permission.ManageWelcomeMessages", "anonymous": "EventLog.Service.Promote.RemainAnonymous",
    ]
    private static let permissionKeys = [
        "text": "EventLog.Service.Demote.SendMessages", "photos": "Channel.EditAdmin.Permission.SendPhotos", "videos": "Channel.EditAdmin.Permission.SendVideos", "stickers": "EventLog.Service.Demote.SendStickers",
        "music": "Channel.EditAdmin.Permission.SendMusic", "files": "Channel.EditAdmin.Permission.SendFiles", "voice": "Channel.EditAdmin.Permission.SendVoice", "videoMessages": "Channel.EditAdmin.Permission.SendInstantVideo",
        "links": "EventLog.Service.Demote.EmbedLinks", "polls": "EventLog.Service.Demote.PostPolls", "reactions": "ChannelPermissions.SendReactions", "addMembers": "EventLog.Service.Demote.AddMembers",
        "pinMessages": "EventLog.Service.Demote.PinMessages", "editRank": "ChannelPermissions.EditOwnTags", "topics": "Channel.EditAdmin.Permission.CreateTopics", "changeInfo": "EventLog.Service.Demote.ChangeInfo",
    ]

    /// "+ Pin Messages" for what was given, "- …" for what was taken.
    private func lines(_ order: [String], _ keys: [String: String], added: Set<String>, removed: Set<String>, _ marks: (String, String) = ("+", "-")) -> String {
        func list(_ names: Set<String>, _ mark: String) -> String { order.filter(names.contains).compactMap { keys[$0].map { "\n\(mark) " + strings($0) } }.joined() }
        return list(added, marks.0) + list(removed, marks.1)
    }
    private func difference(permissions old: Set<String>, _ new: Set<String>) -> String {
        lines(ChatRights.permissionNames.map(\.name), Self.permissionKeys, added: new.subtracting(old), removed: old.subtracting(new))
    }

    private typealias Told = (_ key: String, _ peer: Int64, _ rest: ServiceText.Piece...) -> [ServiceText.Piece]

    private func promoted(_ action: TDObject, _ told: Told) -> [ServiceText.Piece] {
        let user = action.int("user_id") ?? 0, old = action.object("old_status"), new = action.object("new_status")
        if new?.type == "chatMemberStatusCreator", old?.type != "chatMemberStatusCreator" { return told("Channel.EventLog.MessageTransferedName1", user) }
        func rights(_ status: TDObject?) -> Set<String> { status?.type == "chatMemberStatusCreator" ? (status?.bool("is_anonymous") == true ? ["anonymous"] : []) : ChatRights.rights(status?.object("rights")) }
        let before = rights(old), after = rights(new), wasAdmin = old?.type == "chatMemberStatusAdministrator" || old?.type == "chatMemberStatusCreator"
        return told(wasAdmin ? "EventLog.Service.Promoted.Changed1" : "EventLog.Service.Promoted1", user)
            + [.init(lines(ChatRights.names.map(\.name), Self.rightKeys, added: after.subtracting(before), removed: before.subtracting(after)))]
    }

    private func restricted(_ action: TDObject, _ told: Told) -> [ServiceText.Piece] {
        let peer = Self.peer(action.object("member_id")), old = action.object("old_status"), new = action.object("new_status")
        if new?.type == "chatMemberStatusBanned" { return told("EventLog.Service.Banned1", peer) }
        let all = Set(ChatRights.permissionNames.map(\.name))
        func allowed(_ status: TDObject?) -> Set<String> { status?.type == "chatMemberStatusRestricted" ? ChatRights.permissions(status?.object("permissions")) : status?.type == "chatMemberStatusBanned" ? [] : all }
        let changed = ["chatMemberStatusRestricted", "chatMemberStatusBanned"].contains(old?.type ?? ""), until = new?.int("restricted_until_date") ?? 0
        let key = "EventLog.Service.Demoted" + (changed ? ".Changed" : "") + (until > 0 ? ".Until1" : "1")
        let pieces = until > 0 ? told(key, peer, .init(strings.moment(until))) : told(key, peer)
        // A lifted restriction gives back what it had taken, not all there is.
        let had = allowed(old), has = allowed(new)
        return pieces + [.init(old?.type == "chatMemberStatusBanned" && new?.type != "chatMemberStatusRestricted" ? "" : difference(permissions: had, has))]
    }
}

extension Strings {
    /// "30 seconds", "1 hour": the Mac's autoremoveLocalized.
    func span(_ seconds: Int) -> String {
        for (key, size) in [("Timer.Years", 31_536_000), ("Timer.Months", 2_592_000), ("Timer.Weeks", 604_800), ("Timer.Days", 86400), ("Timer.Hours", 3600), ("Timer.Minutes", 60)] where seconds >= size { return plural(key, seconds / size) }
        return plural("Timer.Seconds", seconds)
    }
    func moment(_ seconds: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language)
        formatter.setLocalizedDateFormatFromTemplate("dMMMyyjmm")
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }
}
