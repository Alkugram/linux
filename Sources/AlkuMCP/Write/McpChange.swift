import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// One call of a changing tool. It can read as it likes, but what changes something is sent only through the `McpApproved` that
/// `confirm` gives when the user pressed the button of that one window. There is no "always allow".
@MainActor
final class McpChange {
    typealias Fact = McpQuestion.Fact

    let context: McpCallContext, arguments: McpArguments, reader: McpReader
    var service: McpService { context.service }
    var access: McpAccess { service.access }
    var store: Store { service.account.store }
    var tool: McpTool { context.tool }
    fileprivate(set) var isApproved = false

    init(_ context: McpCallContext, _ arguments: McpArguments) {
        self.context = context
        self.arguments = arguments
        reader = context.reader
    }

    // MARK: Reading

    /// Requests whose name says that they only read. An empty reason asks for the list of them.
    static func onlyReads(_ request: TDObject) -> Bool {
        if ["reportChat", "reportStory"].contains(request.type) { return (request.string("option_id") ?? "").isEmpty && (request.string("text") ?? "").isEmpty }
        if ["getCallbackQueryAnswer", "getMessageFileType", "getInlineQueryResults"].contains(request.type) { return false }
        return request.type == "createPrivateChat" || ["get", "search", "check", "load", "canPost"].contains { request.type.hasPrefix($0) }
    }

    func read(_ type: String, _ fields: [String: Any] = [:]) async throws -> TDObject {
        let request = TDObject(type, fields)
        guard Self.onlyReads(request) else { throw McpError("\(type) needs the user's confirmation.") }
        try Task.checkCancellation()
        return try await service.account.client.request(request)
    }

    // MARK: Chats, people, messages

    func chat(_ name: String = "chat") async throws -> Int64 { try await reader.chat(arguments, name) }

    /// A person or bot by id, @username, phone number, name or "me".
    func person(_ name: String = "user") async throws -> Int64 {
        guard let reference = arguments.text(name) else { throw McpError("\(name) is required.") }
        return try await person(called: reference, name)
    }

    func person(called reference: String, _ name: String) async throws -> Int64 {
        let id = try await peer(called: reference)
        guard let user = store.chats[id]?.userId ?? (id > 0 ? id : nil) else { throw McpError("\(name) must be a person or a bot; “\(reader.title(id))” is a chat.") }
        guard !access.isClosed(user) else { throw McpError(McpAccess.closed) }
        return user
    }

    func people(_ name: String = "users") async throws -> [Int64] {
        var all: [Int64] = []
        for reference in arguments.texts(name) { let id = try await person(called: reference, name); if !all.contains(id) { all.append(id) } }
        return all
    }

    /// A person, or any chat.
    func peer(called reference: String) async throws -> Int64 {
        guard reference.hasPrefix("+"), !reference.contains("/") else { return try await reader.chat(reference) }
        guard let id = try await read("searchUserByPhoneNumber", ["phone_number": reference, "only_local": false]).int("id") else { throw McpError("Nobody with this number was found.") }
        return try await reader.chat(String(id))
    }

    func chats(_ name: String) async throws -> [Int64] {
        var all: [Int64] = []
        for reference in arguments.texts(name) { let id = try await peer(called: reference); if !all.contains(id) { all.append(id) } }
        return all
    }

    /// The private chat with a person, and never a bot's or a group.
    func personalChat(_ name: String = "chat") async throws -> Int64 {
        let id = try await chat(name)
        guard reader.kind(id) == "user" else { throw McpError("This works in a one-to-one chat with a person; “\(reader.title(id))” isn't one.") }
        return id
    }

    /// A group or channel with what the account may do there.
    func group(_ name: String = "chat") async throws -> (id: Int64, rights: ChatRights) {
        let id = try await chat(name)
        guard ["group", "channel"].contains(reader.kind(id)) else { throw McpError("This works in groups and channels; “\(reader.title(id))” isn't one.") }
        if ChatRights(id, store) == nil, let type = store.chats[id]?.raw.object("type") {
            // TDLib tells of a group with its chat; one it has not told of is asked for.
            if let group = type.int("supergroup_id") { store.apply(TDObject("updateSupergroup", ["supergroup": try await read("getSupergroup", ["supergroup_id": group]).fields])) }
            else if let group = type.int("basic_group_id") { store.apply(TDObject("updateBasicGroup", ["basic_group": try await read("getBasicGroup", ["basic_group_id": group]).fields])) }
        }
        guard let rights = ChatRights(id, store) else { throw McpError("AlkuGram doesn't know this group yet. Try again.") }
        return (id, rights)
    }

    func require(_ isAllowed: Bool, _ what: String, in chat: Int64) throws {
        guard isAllowed else { throw McpError("The user can't \(what) in “\(reader.title(chat))”.") }
    }

    func message(_ number: Int, _ chat: Int64) async throws -> TDObject {
        let found = try? await read("getMessage", ["chat_id": chat, "message_id": service.known(number)])
        guard let found, found.type == "message", found.int("chat_id") ?? chat == chat, !access.isClosed(found) else { throw McpError("Message \(number) isn't in “\(reader.title(chat))”.") }
        return found
    }

    /// `chat` and `message_id`.
    func target() async throws -> (chat: Int64, number: Int, id: Int64, message: TDObject) {
        let chat = try await chat()
        guard let number = arguments.number("message_id") else { throw McpError("message_id is required.") }
        return (chat, number, service.known(number), try await message(number, chat))
    }

    /// All of them, or none: a message that is not there is said.
    func messages(_ chat: Int64, limit: Int = 100) async throws -> (numbers: [Int], ids: [Int64], messages: [TDObject]) {
        let numbers = Array(Set(arguments.numbers("message_ids"))).sorted()
        guard !numbers.isEmpty, numbers.count <= limit else { throw McpError("message_ids is 1 to \(limit) ids.") }
        let found = try await read("getMessages", ["chat_id": chat, "message_ids": numbers.map(service.known)]).objects("messages").filter { !access.isClosed($0) }
        let known = Set(found.compactMap { $0.int("id") }), missing = numbers.filter { !known.contains(service.known($0)) }
        guard missing.isEmpty else { throw McpError("Not in “\(reader.title(chat))”: \(missing.map(String.init).joined(separator: ", ")).") }
        return (numbers, numbers.map(service.known), found.sorted { ($0.int("id") ?? 0) < ($1.int("id") ?? 0) })
    }

    func topic(_ chat: Int64) async throws -> (number: Int, title: String)? {
        guard let topic = arguments.number("topic") else { return nil }
        guard let info = try? await read("getForumTopic", ["chat_id": chat, "forum_topic_id": topic]), info.type == "forumTopic" else { throw McpError("“\(reader.title(chat))” has no topic \(topic): list_topics has them.") }
        return (topic, info.object("info")?.string("name") ?? String(topic))
    }

    /// A text argument of at most so many UTF-16 units.
    func text(_ name: String, limit: Int, required: Bool = true) throws -> String? {
        guard let text = arguments.text(name) else {
            if required { throw McpError("\(name) is required.") }
            return nil
        }
        guard text.utf16.count <= limit else { throw McpError("\(name) is at most \(limit) characters.") }
        return text
    }

    /// The same with its Markdown read.
    func formatted(_ name: String = "text", limit: Int = McpWriter.textLimit) throws -> FormattedText {
        let text = FormattedText(try text(name, limit: limit) ?? "").readingMarkdown.trimmed
        guard !text.isEmpty else { throw McpError("Nothing is left of \(name) without its formatting signs.") }
        return text
    }

    func date(_ name: String, atMostDays days: Double = 366) throws -> Date {
        guard let date = arguments.text(name).flatMap({ McpDates.date($0, zone: .current)?.date }), date.timeIntervalSinceNow > 10, date.timeIntervalSinceNow < days * 86400 else {
            throw McpError("\(name) must be an ISO 8601 date-time in the future, at most \(days >= 365 ? "a year" : "\(Int(days)) days") ahead.")
        }
        return date
    }

    /// What TDLib allows with a message (messageProperties).
    func allows(_ property: String, _ chat: Int64, _ message: Int64) async throws -> Bool { try await read("getMessageProperties", ["chat_id": chat, "message_id": message]).bool(property) }

    // MARK: What the window says

    /// The chat with its kind and @username or id, so that two of the same name are told apart.
    func described(_ chat: Int64) -> String {
        let kinds = ["user": alkuL("личный чат", "private chat"), "bot": alkuL("бот", "bot"), "group": alkuL("группа", "group"), "channel": alkuL("канал", "channel")]
        guard store.chats[chat] != nil else {
            let user = store.users[chat]
            return [McpText.line(user?.name ?? ""), user?.username.map { "@" + $0 } ?? "ID \(chat)"].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        let kind = reader.kind(chat)
        if kind == "saved" { return reader.title(chat) }
        return [McpText.line(reader.title(chat)), kinds[kind] ?? "", reader.username(chat).map { "@" + $0 } ?? "ID \(chat)"].joined(separator: " · ")
    }

    func place(_ chat: Int64) -> Fact { Fact(title: alkuL("Чат", "Chat"), value: described(chat)) }
    func to(_ chat: Int64) -> Fact { Fact(title: alkuL("Куда", "To"), value: described(chat)) }
    func who(_ user: Int64) -> Fact { Fact(title: alkuL("Кто", "Who"), value: user == store.myId ? alkuL("вы", "you") : described(user)) }

    /// Every one of them: nothing is hidden behind "and 5 more".
    func list(_ peers: [Int64]) -> String { peers.map(described).joined(separator: "\n") }

    func words(_ message: TDObject) -> String {
        let author = message.bool("is_outgoing") ? alkuL("Вы", "You") : reader.json(message)?["from"] as? String ?? ""
        let text = McpText.line(McpFilter.text(message), limit: 160)
        return (author.isEmpty ? "" : McpText.line(author, limit: 40) + ": ") + (text.isEmpty ? alkuL("сообщение без текста", "a message without text") : text)
    }

    func about(_ message: TDObject) -> Fact { Fact(title: alkuL("Сообщение", "Message"), value: words(message)) }

    /// All the messages, a line each.
    func about(_ messages: [TDObject]) -> Fact { Fact(title: alkuL("Сообщений: \(messages.count)", "Messages: \(messages.count)"), value: messages.map(words).joined(separator: "\n")) }

    static func fact(_ russian: String, _ english: String, _ value: String) -> Fact { Fact(title: alkuL(russian, english), value: value) }
    /// "1 Message", "2 Messages".
    static func many(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }
    static func onOff(_ isOn: Bool) -> String { isOn ? alkuL("включено", "on") : alkuL("выключено", "off") }
    static func span(_ seconds: Int) -> String {
        if seconds == 0 { return alkuL("выключено", "off") }
        for (size, russian, english) in [(86400, "дн.", "days"), (3600, "ч", "hours"), (60, "мин", "minutes")] where seconds % size == 0 { return "\(seconds / size) " + alkuL(russian, english) }
        return "\(seconds) " + alkuL("с", "seconds")
    }

    // MARK: Asking

    /// Shows the window and gives what changes are sent with. `chats`: every chat and person the change touches; they are looked
    /// at once more after the answer.
    func confirm(_ title: String, _ button: String, isDestructive: Bool? = nil, chats: [Int64], _ facts: [Fact] = [], text: String = "", header: String = "", note: String = "") async throws -> McpApproved {
        var question = McpQuestion(kind: .change(.init(title: title, button: button, isDestructive: isDestructive ?? tool.isDestructive, header: header, note: note)), client: context.client)
        question.facts = facts.map { Fact(title: $0.title, value: McpText.shown($0.value)) }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        // The end of a long text is below what the window shows at once.
        if text.count > 500 || lines > 12 { question.facts.append(Self.fact("Размер", "Size", alkuL("\(text.count) знаков, строк: \(lines). Прокрутите до конца", "\(text.count) characters, \(lines) lines. Scroll to the end"))) }
        question.text = McpText.shown(text)
        try await service.confirm(question, tool, chats: chats)
        isApproved = true
        return McpApproved(self)
    }
}

/// The user's yes to one window. Everything that changes something goes through it.
@MainActor
struct McpApproved {
    let account: Account
    private let service: McpService

    fileprivate init(_ change: McpChange) { service = change.service; account = change.service.account }

    @discardableResult
    func send(_ type: String, _ fields: [String: Any] = [:]) async throws -> TDObject { try await account.client.request(TDObject(type, fields)) }

    /// What only the window or this computer's settings can do (McpHost.actions).
    @discardableResult
    func perform(_ name: String, _ fields: [String: Any] = [:]) async throws -> [String: Any] { try await service.host.perform(name, fields) }

    /// A message; the answer has its number once the server gave one.
    func deliver(_ content: [String: Any], to chat: Int64, _ options: SendOptions = SendOptions()) async throws -> TDObject {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<TDObject, Error>) in
            account.send(content: content, to: chat, options: options) { done.resume(with: $0.mapError { $0 }) }
        }
    }

    func deliver(_ batch: [[String: Any]], to chat: Int64, _ options: SendOptions) async throws {
        if batch.count == 1 { _ = try await deliver(batch[0], to: chat, options); return }
        _ = try await withCheckedThrowingContinuation { (done: CheckedContinuation<TDObject, Error>) in
            account.sendAlbum(batch, to: chat, options: options) { done.resume(with: $0.mapError { $0 }) }
        }
    }
}

extension McpToolGroup {
    typealias Change = @MainActor (McpChange) async throws -> Any

    /// Changing tools by name, their words from McpWriteDefinitions.
    init(changes: KeyValuePairs<String, Change>) {
        let runs = Dictionary(uniqueKeysWithValues: changes.map { ($0.key, $0.value) })
        tools = changes.map { change in McpWriteDefinitions.all.first { $0.name == change.key } ?? { preconditionFailure("no definition of \(change.key)") }() }
        run = { context, arguments in
            guard let run = runs[context.tool.name] else { throw McpError("There is no tool “\(context.tool.name)”.") }
            let change = McpChange(context, arguments), result = try await run(change)
            // Nothing was changed: it was reading, and stands under that switch.
            if context.tool.kind == .mixed, !change.isApproved {
                guard context.service.settings.reads else { throw McpError(McpService.readingIsOff) }
                try context.service.checkOpen(context.tool, context.client)
            }
            return result
        }
    }
}
