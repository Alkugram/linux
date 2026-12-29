import Foundation
import LoomCore
import LoomTelegramAPI

struct McpTool {
    enum Action { case read(TelegramReadSource), write(TelegramWriteOperation) }
    struct Parameter {
        let name: String, target: String, about: String?
        init(_ name: String, _ target: String? = nil, _ about: String? = nil) { (self.name, self.target, self.about) = (name, target ?? name, about) }
    }

    let name: String, action: Action, about: String, given: [Parameter]

    init(_ name: String, _ source: TelegramReadSource, _ about: String, _ given: [Parameter] = []) { (self.name, action, self.about, self.given) = (name, .read(source), about, given) }
    init(_ name: String, _ operation: TelegramWriteOperation, _ about: String, _ given: [Parameter]) { (self.name, action, self.about, self.given) = (name, .write(operation), about, given) }

    var targets: [TelegramReadParameter] {
        switch action {
        case let .read(source): return source.parameters
        case let .write(operation): return operation.parameters
        }
    }

    private static let chat = Parameter("chat", "peerId", "@username or the id of a chat from an earlier answer, e.g. peer:0:123."), text = Parameter("text"), silent = Parameter("silent", nil, "Send without notification.")
    private static let count = Parameter("limit", "count"), cursor = Parameter("cursor", nil, "nextCursor of the page before, for the next one.")
    private static let message = Parameter("message_id", "messageId", "Message id from an earlier answer."), reply = Parameter("reply_to", "replyToMessageId", "Message id from an earlier answer.")

    static let all = [
        McpTool("list_chats", .chatsList, "The user's chats, newest first, with unread counts.", [.init("folder"), count, cursor]),
        McpTool("unread_chats", .chatsFiltered, "The chat list narrowed down: unread by default, or groups, channels, bots, contacts.", [.init("filter"), count, cursor]),
        McpTool("search_chats", .searchChats, "Finds chats, channels, bots and people by name or username.", [.init("query")]),
        McpTool("chat_info", .profileInfo, "What is known of a chat or a person: name, username, about.", [chat]),
        McpTool("chat_members", .chatsMembers, "Members of a group or channel.", [chat, .init("query"), count, cursor]),
        McpTool("read_messages", .messagesHistory, "Messages of a chat, newest first.", [chat, count, cursor]),
        McpTool("search_messages", .searchMessages, "Searches messages by text in one chat, or everywhere without chat.", [.init("query"), chat, count, cursor, .init("from", "fromPeerId", "Only from this person: @username or an id.")]),
        McpTool("pinned_messages", .messagesPinned, "Pinned messages of a chat.", [chat, count, cursor]),
        McpTool("list_contacts", .contactsPage, "The user's contacts.", [count, cursor]),
        McpTool("list_folders", .chatsFolders, "The user's chat folders."),
        McpTool("my_profile", .profileSelf, "The signed-in user."),
        McpTool("send_message", .sendText, "Sends a text as the user.", [chat, text, reply, silent]),
        McpTool("schedule_message", .scheduleMessage, "Schedules a text as the user.", [chat, text, .init("at", "scheduleAt", "Unix time in the future."), reply, silent]),
        McpTool("draft_message", .saveDraft, "Puts a draft into a chat's field without sending it, in place of the one there. An empty text clears it.", [chat, text, reply]),
        McpTool("forward_messages", .forward, "Forwards messages to another chat.", [.init("from_chat", "fromPeerId", "Where they are: @username or an id."), .init("message_ids", "messageIds"), .init("to_chat", "toPeerId", "Where they go: @username or an id."), .init("hide_author", "hideAuthor"), silent]),
        McpTool("edit_message", .editMessage, "Replaces the text of the user's own message.", [message, text]),
        McpTool("delete_messages", .deleteMessages, "Deletes the user's own messages for everyone. It can't be undone.", [chat, .init("message_ids", "messageIds")]),
        McpTool("react", .react, "Puts a reaction on a message, or takes it off with remove.", [message, .init("reaction", nil, "An emoji, e.g. 👍 ❤️ 🔥 😂."), .init("remove")]),
        McpTool("send_poll", .createPoll, "Sends a poll as the user.", [chat, .init("question"), .init("options"), .init("anonymous"), .init("multiple_answers", "multipleAnswers"), .init("correct_option", "quizCorrectOption", "Makes it a quiz: the number of the right answer, from 0.")]),
        McpTool("mark_read", .markRead, "Marks a chat as read.", [chat]),
        McpTool("pin_message", .pin, "Pins a message.", [chat, message, silent]),
        McpTool("unpin_message", .unpin, "Unpins a message.", [chat, message]),
        McpTool("mute_chat", .mute, "Mutes a chat, for ever unless seconds are given.", [chat, .init("seconds", "durationSeconds")]),
        McpTool("unmute_chat", .unmute, "Unmutes a chat.", [chat]),
        McpTool("pin_chat", .pinChat, "Pins a chat in the chat list.", [chat]),
        McpTool("unpin_chat", .unpinChat, "Unpins a chat in the chat list.", [chat]),
        McpTool("archive_chat", .archiveChat, "Moves a chat to the archive.", [chat]),
        McpTool("unarchive_chat", .unarchiveChat, "Takes a chat out of the archive.", [chat]),
    ]

    static func named(_ name: String) -> McpTool? { all.first { $0.name == name } }

    private func target(_ parameter: Parameter) -> TelegramReadParameter? { targets.first { $0.name == parameter.target } }

    var definition: [String: Any] {
        var properties: [String: Any] = [:]
        for parameter in given {
            guard let target = target(parameter) else { continue }
            var schema = Self.schema(target.kind)
            if let about = parameter.about { schema["description"] = about }
            properties[parameter.name] = schema
        }
        let required = given.filter { parameter in target(parameter).map { !$0.omittable } == true }.map(\.name)
        var hints: [String: Any] = ["readOnlyHint": true], about = about
        if case let .write(operation) = action {
            hints = ["readOnlyHint": false, "destructiveHint": operation == .deleteMessages]
            about += " (AlkuGram asks the user first.)"
        }
        return ["name": name, "description": about, "annotations": hints, "inputSchema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false] as [String: Any]]
    }

    private static func schema(_ kind: TelegramReadParameter.Kind) -> [String: Any] {
        switch kind {
        case .bool: return ["type": "boolean"]
        case .count: return ["type": "integer", "minimum": 1, "maximum": 100]
        case .integer, .offset, .int32, .scheduleTimestamp, .muteDuration: return ["type": "integer"]
        case .strings, .pollOptions, .messageIds, .nonemptyMessageIds, .peerIds, .int64s: return ["type": "array", "items": ["type": "string"]]
        default: return kind.choices.isEmpty ? ["type": "string"] : ["type": "string", "enum": kind.choices]
        }
    }

    func values(_ arguments: [String: Any]) throws -> [Value] {
        var values: [String: Value] = [:]
        for (name, value) in arguments where !(value is NSNull) {
            guard let parameter = given.first(where: { $0.name == name }), let target = target(parameter) else {
                throw McpError("\(self.name) has no argument “\(McpText.line(name, limit: 60))”. It takes: \(given.isEmpty ? "nothing" : given.map(\.name).joined(separator: ", ")).")
            }
            values[target.name] = try Self.value(value, target.kind, name)
        }
        if let missing = given.first(where: { parameter in target(parameter).map { !$0.omittable && values[$0.name] == nil } == true }) { throw McpError("\(missing.name) is required.") }
        if name == "unread_chats", values["filter"] == nil { values["filter"] = "unread" }
        guard let last = targets.lastIndex(where: { values[$0.name] != nil }) else { return [] }
        return try targets[...last].map { target in try values[target.name] ?? Self.standard(target) }
    }

    private static func standard(_ parameter: TelegramReadParameter) throws -> Value {
        if parameter.nullable { return .null }
        switch parameter.kind {
        case .count: return 30
        case .offset: return 0
        case .bool: return .bool(parameter.name == "anonymous" || parameter.name == "bothSides")
        case .searchFilter: return "all"
        case .chatFolder: return "root"
        case .searchScope: return "everywhere"
        case .chatFilter: return "all"
        case .memberFilter: return "recent"
        default: throw McpError("\(parameter.name) is required.")
        }
    }

    private static func value(_ value: Any, _ kind: TelegramReadParameter.Kind, _ name: String) throws -> Value {
        switch kind {
        case .bool:
            guard isFlag(value), let flag = value as? Bool else { throw McpError("\(name) must be true or false.") }
            return .bool(flag)
        case .count, .integer, .offset, .int32, .scheduleTimestamp, .muteDuration:
            guard !isFlag(value), let number = value as? NSNumber, let whole = Int(exactly: number.doubleValue) else { throw McpError("\(name) must be a whole number.") }
            if kind == .count, !(1...100).contains(whole) { throw McpError("\(name) is 1 to 100.") }
            return .int(whole)
        case .strings, .pollOptions, .messageIds, .nonemptyMessageIds, .peerIds, .int64s:
            guard let list = value as? [String], !list.isEmpty, list.count <= 100 else { throw McpError("\(name) must be a list of 1 to 100 texts.") }
            return .list(list.map { .string($0) })
        default:
            guard let text = value as? String else { throw McpError("\(name) must be a text.") }
            if !kind.choices.isEmpty, !kind.choices.contains(text) { throw McpError("\(name) is one of: \(kind.choices.joined(separator: ", ")).") }
            return .string(text)
        }
    }

    private static func isFlag(_ value: Any) -> Bool {
        if type(of: value) == Bool.self { return true }
        return (value as? NSNumber).map { ["c", "B"].contains(String(cString: $0.objCType)) } ?? false
    }
}
