import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// The writing tools: a message, a reaction, a draft. Each shows the user where it goes and exactly what goes, and does
/// nothing until they press the button. Plugins do not see these texts: what was shown is what is sent.
@MainActor
struct McpWriter {
    nonisolated static let textLimit = 4096, quoteLimit = 1024

    let service: McpService, tool: McpTool, client: String
    private let reader: McpReader
    private var account: Account { service.account }

    init(_ service: McpService, tool: McpTool, client: String) {
        self.service = service; self.tool = tool; self.client = client
        reader = McpReader(service)
    }

    func run(_ arguments: McpArguments) async throws -> Any {
        let chat = try await reader.chat(arguments)
        switch tool.name {
        case "send_message": return try await send(arguments, chat)
        case "draft_message": return try await draft(arguments, chat)
        case "react": return try await react(arguments, chat)
        default: throw McpError("There is no tool “\(tool.name)”.")
        }
    }

    // MARK: What the window says

    private func place(_ chat: Int64) -> McpQuestion.Fact {
        let kinds = ["user": alkuL("личный чат", "private chat"), "bot": alkuL("бот", "bot"), "group": alkuL("группа", "group"), "channel": alkuL("канал", "channel"), "saved": ""]
        let parts = [McpText.line(reader.title(chat)), kinds[reader.kind(chat)] ?? "", reader.username(chat).map { "@" + $0 } ?? "ID \(chat)"]
        return .init(title: alkuL("Куда", "To"), value: (reader.kind(chat) == "saved" ? [parts[0]] : parts).joined(separator: " · "))
    }

    private func question(_ kind: McpQuestion.Kind, _ chat: Int64, _ facts: [McpQuestion.Fact] = [], text: String = "") -> McpQuestion {
        var question = McpQuestion(kind: kind, client: client)
        question.facts = [place(chat)] + facts
        // The end of a long text is below what the window shows at once.
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        if text.count > 500 || lines > 12 { question.facts.append(.init(title: alkuL("Размер", "Size"), value: alkuL("\(text.count) знаков, строк: \(lines). Прокрутите до конца", "\(text.count) characters, \(lines) lines. Scroll to the end"))) }
        question.text = McpText.shown(text)
        return question
    }

    /// A message the change is about, as it is on the server now.
    private func message(_ number: Int, _ chat: Int64) async throws -> TDObject {
        let found = try? await account.client.request(TDObject("getMessage", ["chat_id": chat, "message_id": service.known(number)]))
        guard let found, found.type == "message", found.int("chat_id") ?? chat == chat, !service.access.isClosed(found) else { throw McpError("Message \(number) isn't in “\(reader.title(chat))”.") }
        return found
    }

    private func words(_ message: TDObject) -> String {
        let author = message.bool("is_outgoing") ? alkuL("Вы", "You") : reader.json(message)?["from"] as? String ?? ""
        return McpText.line(author, limit: 40) + ": " + McpText.line(McpFilter.text(message), limit: 160)
    }

    private func text(_ arguments: McpArguments) throws -> String {
        guard let text = arguments.text("text") else { throw McpError("text is required.") }
        guard text.utf16.count <= Self.textLimit else { throw McpError("text is longer than \(Self.textLimit) characters.") }
        return text
    }

    // MARK: Sending

    private func send(_ arguments: McpArguments, _ chat: Int64) async throws -> Any {
        let text = try text(arguments), content = FormattedText(text).readingMarkdown.trimmed
        guard !content.isEmpty else { throw McpError("Nothing is left of text without its formatting signs.") }
        var options = SendOptions(), facts: [McpQuestion.Fact] = [], isScheduled = false
        var result: [String: Any] = ["sent": true, "chat": reader.json(chat)]

        if arguments.flag("when_online") {
            guard reader.kind(chat) == "user", !arguments.has("schedule_at") else { throw McpError("when_online works only in a one-to-one chat with a person, without schedule_at.") }
            options.schedule = .whenOnline
            result["scheduled_for"] = "when online"
            facts.append(.init(title: alkuL("Когда", "When"), value: alkuL("когда собеседник будет в сети", "when they are next online")))
            isScheduled = true
        } else if let when = arguments.text("schedule_at") {
            guard let date = McpDates.date(when, zone: .current)?.date, date.timeIntervalSinceNow > 10, date.timeIntervalSinceNow < 366 * 86400 else { throw McpError("schedule_at must be an ISO 8601 date-time in the future, at most a year ahead.") }
            options.schedule = .at(date)
            result["scheduled_for"] = McpDates.text(Int64(date.timeIntervalSince1970))
            facts.append(.init(title: alkuL("Когда", "When"), value: Self.shown(date)))
            isScheduled = true
        }
        if let topic = arguments.number("topic") {
            guard let info = try? await account.client.request(TDObject("getForumTopic", ["chat_id": chat, "forum_topic_id": topic])), info.type == "forumTopic" else { throw McpError("“\(reader.title(chat))” has no topic \(topic): list_topics has them.") }
            options.topic = .forum(topic)
            facts.append(.init(title: alkuL("Тема", "Topic"), value: McpText.line(info.object("info")?.string("name") ?? String(topic))))
        }
        if let reply = arguments.number("reply_to") {
            let answered = try await message(reply, chat)
            var quote: SendOptions.Quote?
            if let part = arguments.text("quote") {
                guard part.utf16.count <= Self.quoteLimit else { throw McpError("quote is at most \(Self.quoteLimit) characters.") }
                let whole = FormattedText(answered.object("content").flatMap { $0.object("text") ?? $0.object("caption") })
                guard let range = whole.text.range(of: part) else { throw McpError("quote must be text copied from the message in reply_to.") }
                let start = whole.text.utf16.distance(from: whole.text.startIndex, to: range.lowerBound)
                quote = SendOptions.Quote(whole, start..<(start + part.utf16.count))
            }
            options.reply = .message(service.known(reply), quote: quote)
            // In a forum the answer goes where the question is.
            if options.topic == nil, let topic = SendOptions.Topic(answered.object("topic_id")), case .forum = topic { options.topic = topic }
            facts.append(.init(title: alkuL("Ответ на", "Reply to"), value: words(answered)))
            if let quote { facts.append(.init(title: alkuL("Цитата", "Quote"), value: McpText.shown(quote.text))) }
        } else if arguments.has("quote") { throw McpError("quote needs reply_to: the message the quote comes from.") }
        options.silent = arguments.flag("silent")
        if options.silent { facts.append(.init(title: alkuL("Звук", "Sound"), value: alkuL("без звука у получателя", "none for the receiver"))) }
        if arguments.has("link_preview"), !arguments.flag("link_preview") { 
            options.linkPreview = .init(disabled: true)
            facts.append(.init(title: alkuL("Ссылки", "Links"), value: alkuL("без предпросмотра", "without a preview")))
        }

        try await service.confirm(question(isScheduled ? .schedule : .send, chat, facts, text: text), tool, chat: chat)
        // The user's yes was given: a program that leaves now does not stop it halfway.
        let sent = try await withCheckedThrowingContinuation { (done: CheckedContinuation<TDObject, Error>) in
            account.sendText(content.text, entities: content.entities, to: chat, options: options) { done.resume(with: $0.mapError { $0 }) }
        }
        if let id = sent.int("id").flatMap(service.shown) { result["message_id"] = id }
        return result
    }

    static func shown(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: alkuL("ru_RU", "en_GB"))
        formatter.dateFormat = "d MMMM yyyy, HH:mm"
        return formatter.string(from: date)
    }

    // MARK: Drafts

    private func draft(_ arguments: McpArguments, _ chat: Int64) async throws -> Any {
        let raw = arguments.raw("text") ?? "", isClearing = arguments.text("text") == nil
        let content = isClearing ? FormattedText() : FormattedText(try text(arguments))
        func checkField() throws {
            if service.host.field(chat)?.editing != nil { throw McpError("The user is editing a message in this chat, so its field is taken. Try again later.") }
            if account.store.chats[chat]?.hasForeignDraft == true { throw McpError("The chat's draft is a recording: it is left alone.") }
        }
        try checkField()
        let before = (service.host.field(chat)?.draft ?? ChatDraft(account.store.chats[chat]?.draft)).text
        let facts: [McpQuestion.Fact] = before.isEmpty ? [] : [.init(title: alkuL("Пропадёт", "Replaces"), value: McpText.line(before, limit: 300))]
        try await service.confirm(question(isClearing ? .clearDraft : .draft, chat, facts, text: isClearing ? "" : raw), tool, chat: chat)
        try checkField()
        if let field = service.host.field(chat) {
            // What the user has typed since the window opened is theirs.
            guard field.draft.text == before else { throw McpError("The user has changed the draft in the meantime. Read it again.") }
            field.set(content)
        } else {
            let saved = ChatDraft(account.store.chats[chat]?.draft)
            guard saved.text == before else { throw McpError("The user has changed the draft in the meantime. Read it again.") }
            save(ChatDraft(content, reply: saved.reply), chat)
        }
        return isClearing ? ["cleared": true, "chat": reader.json(chat)] : ["drafted": true, "chat": reader.json(chat), "note": "The user still has to press Send."]
    }

    /// As ChatDrafts saves one: the store first, which the chat list and the next opening read; then the server, where drafts go
    /// there at all.
    private func save(_ draft: ChatDraft, _ chat: Int64) {
        var fields: [String: Any] = ["chat_id": chat]
        let td = draft.td()
        if let td { fields["draft_message"] = td }
        account.store.apply(TDObject("updateChatDraftMessage", fields))
        account.onChange?("updateChatDraftMessage")
        guard account.client.tellsOthers else { return }
        account.client.send(TDObject("setChatDraftMessage", ["chat_id": chat, "draft_message": td ?? NSNull()]))
    }

    // MARK: Reactions

    private func react(_ arguments: McpArguments, _ chat: Int64) async throws -> Any {
        let number = arguments.number("message_id", 0), emoji = arguments.text("emoji")
        if let emoji, emoji.count > 1 || emoji.unicodeScalars.allSatisfy({ $0.isASCII }) { throw McpError("emoji is one emoji, e.g. 👍.") }
        let target = try await message(number, chat)
        func mine(_ message: TDObject) -> [TDObject] {
            message.object("interaction_info")?.object("reactions")?.objects("reactions").filter { $0.bool("is_chosen") }.compactMap { $0.object("type") }.filter { $0.type != "reactionTypePaid" } ?? []
        }
        if emoji == nil, mine(target).isEmpty { throw McpError("There is no reaction of the user's on message \(number).") }
        var facts = [McpQuestion.Fact(title: alkuL("Сообщение", "Message"), value: words(target))]
        if let emoji { facts.append(.init(title: alkuL("Реакция", "Reaction"), value: emoji)) }
        try await service.confirm(question(emoji == nil ? .unreact : .react, chat, facts), tool, chat: chat)

        let place: [String: Any] = ["chat_id": chat, "message_id": service.known(number)]
        // The Mac's setMessageReactions: one in place of what the user had, or none.
        let now = mine(try await message(number, chat))
        for type in now where emoji == nil || type.string("emoji") != emoji { _ = try await account.client.request(TDObject("removeMessageReaction", place.merging(["reaction_type": type.fields]) { $1 })) }
        if let emoji, !now.contains(where: { $0.string("emoji") == emoji }) {
            _ = try await account.client.request(TDObject("addMessageReaction", place.merging(["reaction_type": ["@type": "reactionTypeEmoji", "emoji": emoji], "is_big": false, "update_recent_reactions": false]) { $1 }))
        }
        return ["reacted": emoji ?? "", "message_id": number]
    }
}
