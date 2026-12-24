import Foundation
import TDClient

/// A business's quick replies (TDLib's quick reply shortcuts; the greeting and the away message are two of them), and the
/// rooms where they are written: a chat of this program only (`TDRooms`), whose messages are the shortcut's.
///
/// Everything the composer does in a room is a request about the room's id. `route` turns the few that make sense into
/// requests about the shortcut and refuses all others, so a message typed, pasted, recorded or dropped there cannot go
/// to a person: no real chat is named anywhere. A business link's text is written in a room too: sending there saves it.
/// Main thread only, as the stores are.
public final class QuickReplies {
    public struct Shortcut {
        public var id: Int64
        public var name: String
        /// A `quickReplyMessage`.
        public var first: TDObject?
        public var count: Int
        public var kind: Kind { Kind(name: name) }
        /// TDLib counts the ones it has not sent yet from here on (MAX_SERVER_SHORTCUT_ID).
        public var isOnServer: Bool { id <= 1_999_999_999 }
    }

    public enum Kind: Equatable {
        case reply, greeting, away
        /// Telegram's names of the two automatic messages.
        public init(name: String) { self = Self.greetings.contains(name) ? .greeting : Self.aways.contains(name) ? .away : .reply }
        public static let greetings = ["hello", "_hello"], aways = ["away", "_away"]
        public var name: String { self == .greeting ? "hello" : self == .away ? "away" : "" }
    }

    /// What a room writes to.
    public enum Target: Equatable {
        case shortcut(name: String)
        /// A link to chat, and the name the user gave it.
        case link(String, title: String)
        /// What a hashtag's search found (TagRoom), to read only.
        case tag(String, onlyMy: Bool)
        /// The welcome messages of a group or channel (WelcomeMessages.swift).
        case welcome(Int64)
    }

    final class Room {
        let chat: Int64
        var target: Target
        /// The shortcut it showed last: the name it has now may be another.
        var shortcut: Int64?
        var found: TagRoom?
        init(_ chat: Int64, _ target: Target) { self.chat = chat; self.target = target }
    }

    unowned let account: Account
    /// Welcome messages by chat.
    var welcomes: [Int64: [TDObject]] = [:]
    /// In the user's order.
    public private(set) var shortcuts: [Shortcut] = []
    /// Whether the list came (it may be empty).
    public private(set) var isLoaded = false
    /// Messages by shortcut (`quickReplyMessage`).
    private var messages: [Int64: [TDObject]] = [:]
    /// Rooms stay known until the program ends: a recording or an upload may finish after one is left.
    private var rooms: [Int64: Room] = [:]
    private var asking = false
    /// The list, a shortcut or a room's place changed.
    public var onChange: (() -> Void)?
    /// What was sent in a link's room, to be saved as its text (a `formattedText`).
    public var onLink: ((_ link: String, _ text: TDObject) -> Void)?

    init(_ account: Account) { self.account = account }

    // MARK: The list

    /// Asks for the list once; `onChange` tells when it is here.
    public func load() {
        guard !isLoaded, !asking else { return }
        asking = true
        account.client.send(TDObject("loadQuickReplyShortcuts")) { [weak self] answer in
            guard let self else { return }
            self.asking = false
            guard answer.type == "ok" else { return }
            self.isLoaded = true
            self.onChange?()
        }
    }

    /// The replies a person picks from, without the automatic messages.
    public var replies: [Shortcut] { shortcuts.filter { $0.kind == .reply } }
    public func shortcut(_ kind: Kind) -> Shortcut? { shortcuts.first { $0.kind == kind } }
    public func shortcut(named name: String) -> Shortcut? { shortcuts.first { $0.name == name } }
    public func shortcut(_ id: Int64) -> Shortcut? { shortcuts.first { $0.id == id } }

    public func apply(_ update: TDObject) {
        switch update.type {
        case "updateChatWelcomeMessages": applyWelcome(update); return
        case "updateQuickReplyShortcut":
            guard let object = update.object("shortcut"), let id = object.int("id"), let name = object.string("name") else { return }
            let shortcut = Shortcut(id: id, name: name, first: object.object("first_message"), count: Int(object.int("message_count") ?? 0))
            if let index = shortcuts.firstIndex(where: { $0.id == id }) { shortcuts[index] = shortcut } else { shortcuts.append(shortcut) }
            for room in rooms.values {
                guard case let .shortcut(old) = room.target else { continue }
                // Renamed, or made by the first message sent in the room (and once more under the server's own id).
                if room.shortcut == id { room.target = .shortcut(name: name) } else if old == name { room.shortcut = id }
            }
            show(id)
        case "updateQuickReplyShortcutDeleted":
            guard let id = update.int("shortcut_id") else { return }
            shortcuts.removeAll { $0.id == id }
            messages[id] = nil
            for room in rooms.values where room.shortcut == id {
                room.shortcut = nil
                if isOpen(room.chat) { account.history.setRoom(room.chat, []) }
            }
        case "updateQuickReplyShortcuts":
            let ids = update.ints("shortcut_ids")
            isLoaded = true
            let known = Dictionary(shortcuts.map { ($0.id, $0) }) { _, new in new }
            shortcuts = ids.compactMap { known[$0] }
        case "updateQuickReplyShortcutMessages":
            guard let id = update.int("shortcut_id") else { return }
            messages[id] = update.objects("messages")
            show(id)
        default: return
        }
        onChange?()
    }

    // MARK: Rooms

    /// The room where a shortcut's messages are written; there need not be such a shortcut yet: the first message makes it.
    public func room(named name: String) -> Int64 {
        let shown = shortcut(named: name)
        if let room = rooms.values.first(where: { $0.target == .shortcut(name: name) }) { room.shortcut = shown?.id; return room.chat }
        let room = make(.shortcut(name: name))
        room.shortcut = shown?.id
        return room.chat
    }

    /// The room where a link's text is written.
    public func room(link: String, title: String) -> Int64 {
        for room in rooms.values { if case .link(link, _) = room.target { room.target = .link(link, title: title); return room.chat } }
        return make(.link(link, title: title)).chat
    }

    /// The room that shows a hashtag's messages: `found` so far, and where the search goes on. Each search has its own.
    public func room(tag: String, onlyMy: Bool, found: [TDObject], next: String) -> Int64 {
        let room = make(.tag(tag, onlyMy: onlyMy)), search = TagRoom(tag, onlyMy: onlyMy, next: next)
        search.add(found, room: room.chat)
        room.found = search
        return room.chat
    }
    /// The real message behind one of a hashtag's room.
    public func origin(_ chat: Int64, _ message: Int64) -> (chat: Int64, message: Int64)? { rooms[chat]?.found?.origins[message] }

    /// Another name for a link; its room shows it.
    public func rename(link: String, title: String) {
        for room in rooms.values { if case .link(link, _) = room.target { room.target = .link(link, title: title) } }
        onChange?()
    }

    func existing(_ target: Target) -> Int64? { rooms.values.first { $0.target == target }?.chat }
    func showWelcome(_ chat: Int64) { for room in rooms.values where room.target == .welcome(chat) && isOpen(room.chat) { show(room) } }

    func make(_ target: Target) -> Room {
        let room = Room(TDRooms.id(Int64(rooms.count + 1)), target)
        rooms[room.chat] = room
        return room
    }

    public func target(_ chat: Int64?) -> Target? { chat.flatMap { rooms[$0]?.target } }
    /// The shortcut a room writes to; nil while it has no message.
    public func shortcut(room chat: Int64) -> Shortcut? { rooms[chat].flatMap { room in room.shortcut.flatMap { self.shortcut($0) } } }

    public func isOpen(_ chat: Int64) -> Bool { account.store.chats[chat] != nil && rooms[chat] != nil }

    /// Puts the room among the chats, so that the chat's window can show it.
    public func enter(_ chat: Int64) {
        guard let room = rooms[chat] else { return }
        let all = ["can_send_basic_messages", "can_send_audios", "can_send_documents", "can_send_photos", "can_send_videos", "can_send_video_notes", "can_send_voice_notes", "can_send_polls",
                   "can_send_other_messages", "can_add_link_previews"]
        var permissions: [String: Any] = ["@type": "chatPermissions"]
        for name in all { permissions[name] = true }
        account.store.apply(TDObject("updateNewChat", ["chat": [
            "@type": "chat", "id": chat, "title": title(room),
            // Found messages stand as in a group: each with its sender.
            "type": room.found == nil ? ["@type": "chatTypePrivate", "user_id": chat] as [String: Any] : ["@type": "chatTypeBasicGroup", "basic_group_id": chat] as [String: Any], "permissions": permissions, "positions": [Any](),
        ] as [String: Any]]))
        if case .welcome(let owner) = room.target { account.client.send(TDObject("loadChatWelcomeMessages", ["chat_id": owner])) }
        if let id = room.shortcut, messages[id] == nil { account.client.send(TDObject("loadQuickReplyShortcutMessages", ["shortcut_id": id])) }
        show(room)
    }

    /// The room's window closed.
    public func leave(_ chat: Int64) {
        guard let room = rooms[chat] else { return }
        room.found = nil
        account.store.removeRoom(chat)
        account.history.setRoom(chat, nil)
    }

    private func title(_ room: Room) -> String {
        switch room.target {
        case .shortcut(let name): return name
        case let .link(link, title): return title.isEmpty ? link : title
        case .tag(let tag, _): return tag
        case .welcome(let owner): return account.store.chats[owner]?.title ?? ""
        }
    }

    private func show(_ id: Int64) { for room in rooms.values where room.shortcut == id && isOpen(room.chat) { show(room) } }
    private func show(_ room: Room) { account.history.setRoom(room.chat, content(room)) }

    private func content(_ room: Room) -> [TDObject] {
        if let found = room.found { return found.messages }
        if case .welcome(let owner) = room.target { return welcomeContent(owner, in: room.chat) }
        guard let id = room.shortcut else { return [] }
        return (messages[id] ?? shortcut(id)?.first.map { [$0] } ?? []).map { message($0, in: room.chat) }
    }

    /// A quick reply's message as the history shows messages: the user's own. It has no date.
    public func message(_ reply: TDObject, in chat: Int64) -> TDObject {
        var fields = reply.fields
        let answered = reply.int("reply_to_message_id") ?? 0
        fields["reply_to_message_id"] = nil
        fields["can_be_edited"] = nil
        fields["@type"] = "message"
        fields["chat_id"] = chat
        fields["is_outgoing"] = true
        fields["date"] = 0
        fields["sender_id"] = ["@type": "messageSenderUser", "user_id": account.store.myId ?? 0] as [String: Any]
        if answered != 0 { fields["reply_to"] = ["@type": "messageReplyToMessage", "chat_id": chat, "message_id": answered] as [String: Any] }
        return TDObject(fields)
    }

    // MARK: Requests

    static let done = TDObject("ok")
    static func refused(_ why: String) -> TDClient.Route { .answer(TDObject("error", ["code": 400, "message": why])) }
    /// What only tells others about being in a chat: there is nobody here.
    private static let silent: Set<String> = ["openChat", "closeChat", "viewMessages", "setChatDraftMessage", "sendChatAction", "readAllChatMentions", "readAllChatReactions", "openMessageContent",
                                              "toggleChatIsMarkedAsUnread", "sendMessageViewMetrics"]

    /// A request that names a room, turned into one about its shortcut.
    func route(_ request: TDObject) -> TDClient.Route {
        guard let chat = request.int("chat_id"), let room = rooms[chat] else { return Self.refused("\(request.type) is not for this chat") }
        if Self.silent.contains(request.type) { return .answer(Self.done) }
        switch room.target {
        case .shortcut(let name): return route(request, room, name)
        case .link(let link, _): return route(request, link: link)
        case .welcome(let owner): return route(request, welcome: owner, room: chat)
        case .tag: return room.found?.route(request, room: chat) ?? Self.refused("\(request.type) is not for this chat")
        }
    }

    private func route(_ request: TDObject, link: String) -> TDClient.Route {
        switch request.type {
        case "getChatHistory": return .answer(TDObject("messages", ["total_count": 0, "messages": [Any]()]))
        case "sendMessage":
            guard let content = request.object("input_message_content"), content.type == "inputMessageText", let text = content.object("text") else { return Self.refused("A link has only text") }
            guard let onLink else { return Self.refused("Nothing keeps the link's text") }
            onLink(link, text)
            return .answer(Self.done)
        default: return Self.refused("\(request.type) is not for this chat")
        }
    }

    private func route(_ request: TDObject, _ room: Room, _ name: String) -> TDClient.Route {
        let chat = room.chat
        func sent(_ to: TDObject) -> TDClient.Route {
            .replace(to) { [weak self] answer in
                guard let self else { return answer }
                if answer.type == "quickReplyMessage" { return self.message(answer, in: chat) }
                if answer.type == "quickReplyMessages" {
                    let list = answer.objects("messages").map { self.message($0, in: chat).fields }
                    return TDObject("messages", ["total_count": list.count, "messages": list])
                }
                return answer
            }
        }
        // Only a message of the same room can be answered.
        let reply = request.object("reply_to"), answered = reply?.type == "inputMessageReplyToMessage" ? reply?.int("message_id") ?? 0 : 0
        let id = request.int("message_id") ?? 0
        switch request.type {
        case "sendMessage":
            guard let content = request.object("input_message_content"), Self.takes(content) else { return Self.refused("This cannot be a quick reply") }
            return sent(TDObject("addQuickReplyShortcutMessage", ["shortcut_name": name, "reply_to_message_id": answered, "input_message_content": Self.plain(content).fields]))
        case "sendMessageAlbum":
            let contents = request.objects("input_message_contents")
            guard contents.allSatisfy(Self.takes) else { return Self.refused("This cannot be a quick reply") }
            return sent(TDObject("addQuickReplyShortcutMessageAlbum", ["shortcut_name": name, "reply_to_message_id": answered, "input_message_contents": contents.map { Self.plain($0).fields }]))
        case "sendInlineQueryResultMessage":
            return sent(TDObject("addQuickReplyShortcutInlineQueryResultMessage", [
                "shortcut_name": name, "reply_to_message_id": answered, "query_id": request["query_id"] ?? 0, "result_id": request.string("result_id") ?? "", "hide_via_bot": request.bool("hide_via_bot"),
            ]))
        case "resendMessages":
            return sent(TDObject("readdQuickReplyShortcutMessages", ["shortcut_name": name, "message_ids": request.ints("message_ids")]))
        case "getChatHistory":
            // Everything is here at once; what TDLib has more comes as an update.
            let start = request.int("from_message_id") ?? 0
            let list = content(room).filter { start == 0 || ($0.int("id") ?? 0) < start }.reversed().map(\.fields)
            return .answer(TDObject("messages", ["total_count": list.count, "messages": Array(list)]))
        case "getMessage":
            return .answer(content(room).first { $0.int("id") == id } ?? TDObject("error", ["code": 404, "message": "Message not found"]))
        case "getMessageProperties":
            let editable = room.shortcut.flatMap { messages[$0] }?.first { $0.int("id") == id }?.bool("can_be_edited") ?? false
            return .answer(TDObject("messageProperties", ["can_be_copied": true, "can_be_deleted_only_for_self": true, "can_be_edited": editable, "can_edit_media": editable, "can_be_replied": true, "can_be_saved": true]))
        case "editMessageText", "editMessageMedia":
            guard let shortcut = room.shortcut, let content = request.object("input_message_content"), Self.takes(content) else { return Self.refused("This cannot be a quick reply") }
            return sent(TDObject("editQuickReplyMessage", ["shortcut_id": shortcut, "message_id": id, "input_message_content": Self.plain(content).fields]))
        case "editMessageCaption":
            guard let shortcut = room.shortcut, let old = messages[shortcut]?.first(where: { $0.int("id") == id })?.object("content"),
                  let content = Self.input(old, caption: request.object("caption"), above: request.bool("show_caption_above_media")) else { return Self.refused("This caption cannot be changed") }
            return sent(TDObject("editQuickReplyMessage", ["shortcut_id": shortcut, "message_id": id, "input_message_content": content.fields]))
        case "deleteMessages":
            guard let shortcut = room.shortcut else { return .answer(Self.done) }
            return sent(TDObject("deleteQuickReplyShortcutMessages", ["shortcut_id": shortcut, "message_ids": request.ints("message_ids")]))
        default: return ["get", "search", "load"].contains { request.type.hasPrefix($0) } ? .answer(TDObject("error", ["code": 404, "message": "\(request.type) is not for this chat"])) : Self.refused("\(request.type) is not for this chat")
        }
    }

    /// What TDLib takes in a quick reply.
    public static func takes(_ content: TDObject) -> Bool {
        return !["", "inputMessageForwarded", "inputMessageLiveLocation", "inputMessagePaidMedia", "inputMessageInvoice", "inputMessagePoll", "inputMessageChecklist", "inputMessageStakeDice"].contains(content.type)
    }

    /// Nothing destroys itself in a quick reply.
    static func plain(_ content: TDObject) -> TDObject {
        var content = content
        content["self_destruct_type"] = nil
        content["clear_draft"] = nil
        return content
    }

    /// The content of a message to send again under another caption, by the files it has.
    static func input(_ content: TDObject, caption: TDObject?, above: Bool) -> TDObject? {
        func file(_ object: TDObject?) -> [String: Any]? { object?.int("id").map { ["@type": "inputFileId", "id": $0] } }
        func size(_ object: TDObject?) -> [String: Any] { ["width": Int(object?.int("width") ?? 0), "height": Int(object?.int("height") ?? 0)] }
        func with(_ type: String, _ key: String, _ media: [String: Any], visual: Bool) -> TDObject {
            var fields: [String: Any] = [key: media]
            if let caption { fields["caption"] = caption.fields }
            if visual { fields["show_caption_above_media"] = above; fields["has_spoiler"] = content.bool("has_spoiler") }
            return TDObject(type, fields)
        }
        switch content.type {
        case "messagePhoto":
            let largest = content.object("photo")?.objects("sizes").max { ($0.int("width") ?? 0) < ($1.int("width") ?? 0) }
            guard let photo = file(largest?.object("photo")) else { return nil }
            return with("inputMessagePhoto", "photo", ["@type": "inputPhoto", "photo": photo].merging(size(largest)) { a, _ in a }, visual: true)
        case "messageVideo":
            let video = content.object("video")
            guard let data = file(video?.object("video")) else { return nil }
            return with("inputMessageVideo", "video", ["@type": "inputVideo", "video": data, "duration": Int(video?.int("duration") ?? 0), "supports_streaming": video?.bool("supports_streaming") ?? false].merging(size(video)) { a, _ in a }, visual: true)
        case "messageAnimation":
            let animation = content.object("animation")
            guard let data = file(animation?.object("animation")) else { return nil }
            return with("inputMessageAnimation", "animation", ["@type": "inputAnimation", "animation": data, "duration": Int(animation?.int("duration") ?? 0)].merging(size(animation)) { a, _ in a }, visual: true)
        case "messageAudio":
            let audio = content.object("audio")
            guard let data = file(audio?.object("audio")) else { return nil }
            return with("inputMessageAudio", "audio", ["@type": "inputAudio", "audio": data, "duration": Int(audio?.int("duration") ?? 0), "title": audio?.string("title") ?? "", "performer": audio?.string("performer") ?? ""], visual: false)
        case "messageDocument":
            guard let data = file(content.object("document")?.object("document")) else { return nil }
            return with("inputMessageDocument", "document", ["@type": "inputDocument", "document": data], visual: false)
        default: return nil
        }
    }

    // MARK: Sending one

    /// Sends a shortcut's messages to a person's chat (`TDLib`: private chats only).
    public func send(_ id: Int64, to chat: Int64) {
        guard shortcut(id) != nil, !TDRooms.contains(chat) else { return }
        account.client.send(TDObject("sendQuickReplyShortcutMessages", ["chat_id": chat, "shortcut_id": id, "sending_id": 0])) { [weak self] in self?.account.reportError($0) }
    }
}
