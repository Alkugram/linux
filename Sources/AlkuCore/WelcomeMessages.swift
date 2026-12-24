import Foundation
import TDClient

/// A group's or channel's welcome messages (`welcomeMessage`), kept by chat as TDLib tells them. They are written in a room
/// of QuickReplies: what the composer does there becomes a request about the chat's welcome messages, never a message in it.
extension QuickReplies {
    /// How many a chat may have.
    public var welcomeLimit: Int { account.store.options["welcome_message_count_max"].flatMap { Int("\($0)") } ?? 5 }

    /// The room where a chat's welcome messages are written.
    public func room(welcome chat: Int64) -> Int64 { existing(.welcome(chat)) ?? make(.welcome(chat)).chat }

    public func welcome(_ chat: Int64) -> [TDObject] { welcomes[chat] ?? [] }

    func applyWelcome(_ update: TDObject) {
        guard let chat = update.int("chat_id") else { return }
        welcomes[chat] = update.objects("messages")
        showWelcome(chat)
        onChange?()
    }

    func welcomeContent(_ chat: Int64, in room: Int64) -> [TDObject] { welcome(chat).map { message($0, in: room) } }

    func route(_ request: TDObject, welcome owner: Int64, room chat: Int64) -> TDClient.Route {
        let id = request.int("message_id") ?? 0
        func add(_ content: TDObject) -> TDObject { TDObject("addChatWelcomeMessage", ["chat_id": owner, "input_message_content": Self.plain(content).fields]) }
        func pass(_ to: TDObject) -> TDClient.Route { .replace(to) { $0 } }
        func edited(_ content: TDObject) -> TDClient.Route { pass(TDObject("editChatWelcomeMessage", ["chat_id": owner, "welcome_message_id": id, "input_message_content": Self.plain(content).fields])) }
        let known = welcome(owner).first { $0.int("id") == id }
        switch request.type {
        case "sendMessage":
            guard let content = request.object("input_message_content"), Self.takesWelcome(content) else { return Self.refused("This cannot be a welcome message") }
            return pass(add(content))
        case "sendMessageAlbum":
            // There are no albums here: each goes by itself, in order.
            let contents = request.objects("input_message_contents")
            guard !contents.isEmpty, contents.allSatisfy(Self.takesWelcome) else { return Self.refused("This cannot be a welcome message") }
            for content in contents.dropLast() { account.client.send(add(content)) { [weak self] in self?.account.reportError($0) } }
            return pass(add(contents[contents.count - 1]))
        case "getChatHistory":
            let start = request.int("from_message_id") ?? 0
            let list = welcomeContent(owner, in: chat).filter { start == 0 || ($0.int("id") ?? 0) < start }.reversed().map(\.fields)
            return .answer(TDObject("messages", ["total_count": list.count, "messages": Array(list)]))
        case "getMessage":
            return .answer(welcomeContent(owner, in: chat).first { $0.int("id") == id } ?? TDObject("error", ["code": 404, "message": "Message not found"]))
        case "getMessageProperties":
            let editable = known?.object("content").map { ["messageText", "messagePhoto", "messageVideo", "messageAnimation", "messageAudio", "messageDocument"].contains($0.type) } ?? false
            return .answer(TDObject("messageProperties", ["can_be_copied": true, "can_be_deleted_only_for_self": true, "can_be_edited": editable, "can_edit_media": editable, "can_be_saved": true]))
        case "editMessageText", "editMessageMedia":
            guard known != nil, let content = request.object("input_message_content"), Self.takesWelcome(content) else { return Self.refused("This cannot be a welcome message") }
            return edited(content)
        case "editMessageCaption":
            guard let old = known?.object("content"), let content = Self.input(old, caption: request.object("caption"), above: request.bool("show_caption_above_media")) else { return Self.refused("This caption cannot be changed") }
            return edited(content)
        case "deleteMessages":
            let ids = request.ints("message_ids").filter { id in welcome(owner).contains { $0.int("id") == id } }
            guard let last = ids.last else { return .answer(Self.done) }
            func delete(_ id: Int64) -> TDObject { TDObject("deleteChatWelcomeMessage", ["chat_id": owner, "welcome_message_id": id]) }
            for id in ids.dropLast() { account.client.send(delete(id)) { [weak self] in self?.account.reportError($0) } }
            return pass(delete(last))
        default: return Self.refused("\(request.type) is not for this chat")
        }
    }

    /// What TDLib takes in a welcome message (addChatWelcomeMessage).
    public static func takesWelcome(_ content: TDObject) -> Bool {
        ["inputMessageText", "inputMessageAnimation", "inputMessageAudio", "inputMessageDocument", "inputMessagePhoto", "inputMessageRichMessage", "inputMessageSticker", "inputMessageVideo",
         "inputMessageVideoNote", "inputMessageVoiceNote", "inputMessageLocation", "inputMessageVenue", "inputMessageContact"].contains(content.type)
    }
}
