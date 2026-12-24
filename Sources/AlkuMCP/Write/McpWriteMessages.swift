import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// Messages: edited, deleted, forwarded, scheduled ones, polls, checklists, places, stickers, buttons of bots.
@MainActor
enum McpWriteMessages {
    nonisolated static let group = McpToolGroup(changes: [
        "edit_message": edit, "delete_messages": delete, "manage_scheduled": scheduled, "forward_messages": forward,
        "send_poll": sendPoll, "vote_poll": vote, "close_poll": closePoll, "poll_option": pollOption, "send_checklist": sendChecklist, "update_checklist": updateChecklist,
        "send_location": sendLocation, "share_live_location": liveLocation, "send_dice": dice, "send_contact": contact, "send_as": sendAs,
        "start_bot": startBot, "press_button": press, "inline_query": inlineQuery, "send_inline_result": inlineResult, "fact_check": factCheck, "antispam_mistake": antispamMistake,
        "report": report, "pin_message": pin, "unpin_all": unpinAll, "send_quick_reply": quickReply,
    ])

    static func plain(_ text: String) -> [String: Any] { ["@type": "formattedText", "text": text, "entities": [Any]()] }

    /// `topic` as an option and a line in the window.
    static func options(_ change: McpChange, _ chat: Int64) async throws -> (options: SendOptions, facts: [McpChange.Fact]) {
        guard let topic = try await change.topic(chat) else { return (SendOptions(), []) }
        return (SendOptions(topic: .forum(topic.number)), [McpChange.fact("Тема", "Topic", McpText.line(topic.title))])
    }

    static func answer(_ change: McpChange, _ sent: TDObject, _ chat: Int64, _ more: [String: Any]) -> [String: Any] {
        var result = more
        result["chat"] = change.reader.json(chat)
        if let id = sent.int("id").flatMap(change.service.shown) { result["message_id"] = id }
        return result
    }

    // MARK: The user's own messages

    static func edit(_ change: McpChange) async throws -> Any {
        let (chat, number, id, message) = try await change.target()
        let text = try change.formatted(), raw = change.arguments.raw("text") ?? ""
        guard try await change.allows("can_be_edited", chat, id) else { throw McpError("Message \(number) can't be edited.") }
        let isCaption = message.object("content")?.type != "messageText"
        let approved = try await change.confirm(alkuL("Изменить сообщение?", "Edit the Message?"), alkuL("Изменить", "Edit"), chats: [chat], [change.place(chat), McpChange.fact("Сейчас", "Now", McpFilter.text(message))], text: raw, header: alkuL("Станет", "Will be"), note: formatting)
        let request = MessageEdit(text, caption: isCaption).request(chat, id)
        try await approved.send(request.type, request.fields)
        return ["edited": true, "message_id": number, "chat": change.reader.json(chat)]
    }

    static var formatting: String { alkuL("Уйдёт именно этот текст. Знаки разметки (звёздочки, подчёркивания и другие) станут оформлением.", "Exactly this text goes. Its Markdown signs (asterisks, underscores and so on) become formatting.") }

    static func delete(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), (numbers, ids, messages) = try await change.messages(chat), forAll = change.arguments.flag("for_everyone")
        for (number, id) in zip(numbers, ids) {
            let allowed = try await change.read("getMessageProperties", ["chat_id": chat, "message_id": id])
            if forAll, !allowed.bool("can_be_deleted_for_all_users") { throw McpError("Message \(number) can't be deleted for everyone.") }
            if !forAll, !allowed.bool("can_be_deleted_only_for_self") {
                throw McpError(allowed.bool("can_be_deleted_for_all_users") ? "Message \(number) can only be deleted for everyone here: pass for_everyone true if the user wants that." : "Message \(number) can't be deleted.")
            }
        }
        let approved = try await change.confirm(alkuL("Удалить сообщения: \(ids.count)?", "Delete \(McpChange.many(ids.count, "Message"))?"), alkuL("Удалить", "Delete"), chats: [chat], [change.place(chat), forWhom(forAll), change.about(messages)])
        // AlkuGram keeps only what others delete.
        approved.account.history.forget(chat, ids)
        try await approved.send("deleteMessages", ["chat_id": chat, "message_ids": ids, "revoke": forAll])
        return ["deleted": numbers, "for_everyone": forAll]
    }

    static func forWhom(_ isForAll: Bool) -> McpChange.Fact { McpChange.fact("У кого", "For whom", isForAll ? alkuL("у всех, навсегда", "for everyone, for good") : alkuL("только у вас", "only for you")) }

    static func scheduled(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), action = change.arguments.text("action") ?? "", ids = Array(Set(change.arguments.numbers("message_ids"))).sorted()
        let all = try await change.read("getChatScheduledMessages", ["chat_id": chat]).objects("messages")
        let messages = ids.compactMap { id in all.first { $0.int("id") == Int64(id) } }
        guard messages.count == ids.count else { throw McpError("Not every one of these is scheduled in “\(change.reader.title(chat))”: scheduled_messages has them.") }
        let facts = [change.place(chat), change.about(messages)]
        switch action {
        case "cancel":
            let approved = try await change.confirm(alkuL("Отменить отправку: \(ids.count)?", "Cancel \(McpChange.many(ids.count, "Scheduled Message"))?"), alkuL("Удалить", "Delete"), isDestructive: true, chats: [chat], facts)
            try await approved.send("deleteMessages", ["chat_id": chat, "message_ids": ids, "revoke": true])
            return ["cancelled": ids]
        case "send_now":
            let approved = try await change.confirm(alkuL("Отправить сейчас: \(ids.count)?", "Send \(McpChange.many(ids.count, "Scheduled Message")) Now?"), alkuL("Отправить", "Send"), isDestructive: false, chats: [chat], facts)
            for id in ids { try await approved.send("editMessageSchedulingState", ["chat_id": chat, "message_id": id]) }
            return ["sent": ids]
        default:
            let date = try change.date("schedule_at")
            let approved = try await change.confirm(alkuL("Перенести отправку: \(ids.count)?", "Reschedule \(McpChange.many(ids.count, "Message"))?"), alkuL("Перенести", "Reschedule"), isDestructive: false, chats: [chat], facts + [McpChange.fact("Когда", "When", McpWriter.shown(date))])
            for id in ids { try await approved.send("editMessageSchedulingState", ["chat_id": chat, "message_id": id, "scheduling_state": SendOptions.Schedule.at(date).td]) }
            return ["rescheduled": ids, "scheduled_for": McpDates.text(Int64(date.timeIntervalSince1970))]
        }
    }

    static func forward(_ change: McpChange) async throws -> Any {
        let from = try await change.chat("from_chat"), to = try await change.chat("to_chat"), (numbers, ids, messages) = try await change.messages(from)
        let dropsCaptions = change.arguments.flag("hide_captions"), asCopy = change.arguments.flag("hide_sender") || dropsCaptions, isSilent = change.arguments.flag("silent")
        for (number, id) in zip(numbers, ids) {
            guard try await change.allows(asCopy ? "can_be_copied" : "can_be_forwarded", from, id) else { throw McpError("Message \(number) can't be \(asCopy ? "copied" : "forwarded").") }
        }
        var facts = [McpChange.fact("Откуда", "From", change.described(from)), change.to(to), change.about(messages)]
        if asCopy { facts.append(McpChange.fact("Автор", "Author", alkuL("не показывается", "not shown"))) }
        if dropsCaptions { facts.append(McpChange.fact("Подписи", "Captions", alkuL("убираются", "removed"))) }
        if isSilent { facts.append(McpChange.fact("Звук", "Sound", alkuL("без звука у получателя", "none for the receiver"))) }
        let approved = try await change.confirm(alkuL("Переслать сообщения: \(ids.count)?", "Forward \(McpChange.many(ids.count, "Message"))?"), alkuL("Переслать", "Forward"), chats: [from, to], facts)
        _ = try await withCheckedThrowingContinuation { (done: CheckedContinuation<TDObject, Error>) in
            approved.account.forwardMessages(ids, from: from, to: [to], asCopy: asCopy, removeCaption: dropsCaptions, options: SendOptions(silent: isSilent)) { done.resume(with: $0.mapError { $0 }) }
        }
        return ["forwarded": numbers, "to": change.reader.json(to)]
    }

    static func pin(_ change: McpChange) async throws -> Any {
        let (chat, number, id, message) = try await change.target(), isUnpin = change.arguments.flag("unpin"), isSilent = change.arguments.optionalFlag("silent") ?? true
        guard try await change.allows("can_be_pinned", chat, id) else { throw McpError("The user can't pin or unpin message \(number).") }
        let facts = [change.place(chat), change.about(message)]
        if isUnpin {
            let approved = try await change.confirm(alkuL("Открепить сообщение?", "Unpin the Message?"), alkuL("Открепить", "Unpin"), chats: [chat], facts)
            try await approved.send("unpinChatMessage", ["chat_id": chat, "message_id": id])
        } else {
            let isAlone = ["saved"].contains(change.reader.kind(chat))
            let approved = try await change.confirm(alkuL("Закрепить сообщение?", "Pin the Message?"), alkuL("Закрепить", "Pin"), chats: [chat], facts + (isAlone ? [] : [McpChange.fact("Уведомление", "Notification", isSilent ? alkuL("без уведомления", "none") : alkuL("получат все участники", "everyone gets one"))]))
            try await approved.send("pinChatMessage", ["chat_id": chat, "message_id": id, "disable_notification": isSilent, "only_for_self": false])
        }
        return [isUnpin ? "unpinned" : "pinned": number]
    }

    static func unpinAll(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), topic = try await change.topic(chat)
        let approved = try await change.confirm(alkuL("Открепить все сообщения?", "Unpin All Messages?"), alkuL("Открепить все", "Unpin All"), chats: [chat], [change.place(chat)] + (topic.map { [McpChange.fact("Тема", "Topic", McpText.line($0.title))] } ?? []))
        if let topic { try await approved.send("unpinAllForumTopicMessages", ["chat_id": chat, "forum_topic_id": topic.number]) } else { try await approved.send("unpinAllChatMessages", ["chat_id": chat]) }
        return ["unpinned_all": true, "chat": change.reader.json(chat)]
    }

    // MARK: Polls and checklists

    static func sendPoll(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), arguments = change.arguments, question = try change.text("question", limit: 255) ?? ""
        let answers = arguments.texts("options").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard (2...10).contains(answers.count), answers.allSatisfy({ $0.utf16.count <= 100 }) else { throw McpError("options is 2 to 10 answers of at most 100 characters.") }
        let correct = arguments.number("correct"), isAnonymous = arguments.optionalFlag("anonymous") ?? true, isMultiple = arguments.flag("multiple")
        if let correct {
            guard answers.indices.contains(correct) else { throw McpError("correct is an index of options, from 0.") }
            guard !isMultiple else { throw McpError("A quiz has one correct answer: leave out multiple.") }
        }
        let (options, more) = try await options(change, chat)
        var facts = [change.to(chat)] + more
        facts.append(McpChange.fact("Вид", "Kind", [correct == nil ? alkuL("опрос", "poll") : alkuL("викторина, верный ответ: \(answers[correct!])", "quiz, the answer is: \(answers[correct!])"), isAnonymous ? alkuL("анонимный", "anonymous") : alkuL("видно, кто как голосовал", "votes are visible"), isMultiple ? alkuL("несколько ответов", "several answers") : ""].filter { !$0.isEmpty }.joined(separator: ", ")))
        let approved = try await change.confirm(alkuL("Отправить опрос от вашего имени?", "Send a Poll as You?"), alkuL("Отправить", "Send"), chats: [chat], facts, text: ([question] + answers.map { "○ " + $0 }).joined(separator: "\n"), header: alkuL("Опрос", "Poll"))
        let type: [String: Any] = correct.map { ["@type": "inputPollTypeQuiz", "correct_option_ids": [$0], "explanation": plain("")] } ?? ["@type": "inputPollTypeRegular", "allow_adding_options": false]
        let sent = try await approved.deliver([
            "@type": "inputMessagePoll", "question": plain(question), "options": answers.map { ["@type": "inputPollOption", "text": plain($0)] as [String: Any] }, "is_anonymous": isAnonymous,
            "allows_multiple_answers": isMultiple, "allows_revoting": correct == nil, "type": type,
        ], to: chat, options)
        return answer(change, sent, chat, ["sent": question])
    }

    private static func poll(_ message: TDObject, _ number: Int) throws -> TDObject {
        guard let poll = message.object("content")?.object("poll") else { throw McpError("Message \(number) isn't a poll.") }
        return poll
    }

    private static func text(_ object: TDObject?) -> String { object?.object("text")?.string("text") ?? "" }

    static func vote(_ change: McpChange) async throws -> Any {
        let (chat, number, id, message) = try await change.target(), poll = try poll(message, number), options = poll.objects("options"), picked = Array(Set(change.arguments.numbers("options"))).sorted()
        guard !poll.bool("is_closed") else { throw McpError("This poll is closed.") }
        guard picked.allSatisfy(options.indices.contains) else { throw McpError("options are indexes from 0 to \(options.count - 1).") }
        guard picked.count < 2 || poll.bool("allows_multiple_answers") else { throw McpError("This poll takes one answer.") }
        let facts = [change.place(chat), McpChange.fact("Опрос", "Poll", poll.object("question")?.string("text") ?? ""),
                     McpChange.fact("Ваш голос", "Your vote", picked.isEmpty ? alkuL("отозвать", "taken back") : picked.map { text(options[$0]) }.joined(separator: "\n")),
                     McpChange.fact("Кто увидит", "Who sees it", poll.bool("is_anonymous") ? alkuL("опрос анонимный", "the poll is anonymous") : alkuL("все участники", "everyone here"))]
        let approved = try await change.confirm(picked.isEmpty ? alkuL("Отозвать голос?", "Retract Your Vote?") : alkuL("Проголосовать от вашего имени?", "Vote as You?"), picked.isEmpty ? alkuL("Отозвать", "Retract") : alkuL("Проголосовать", "Vote"), chats: [chat], facts)
        try await approved.send("setPollAnswer", ["chat_id": chat, "message_id": id, "option_ids": picked])
        return ["voted": picked, "message_id": number]
    }

    static func closePoll(_ change: McpChange) async throws -> Any {
        let (chat, number, id, message) = try await change.target(), poll = try poll(message, number)
        guard !poll.bool("is_closed") else { throw McpError("This poll is closed already.") }
        guard try await change.allows("can_be_edited", chat, id) else { throw McpError("The user can't stop this poll.") }
        let approved = try await change.confirm(alkuL("Остановить опрос?", "Stop the Poll?"), alkuL("Остановить", "Stop"), isDestructive: true, chats: [chat], [change.place(chat), McpChange.fact("Опрос", "Poll", poll.object("question")?.string("text") ?? "")], note: alkuL("Открыть его снова нельзя.", "It can't be opened again."))
        try await approved.send("stopPoll", ["chat_id": chat, "message_id": id])
        return ["closed": number, "chat": change.reader.json(chat)]
    }

    static func pollOption(_ change: McpChange) async throws -> Any {
        let (chat, number, id, message) = try await change.target(), poll = try poll(message, number), options = poll.objects("options"), remove = change.arguments.number("remove"), add = try change.text("add", limit: 100, required: false)
        guard (add == nil) != (remove == nil) else { throw McpError("Pass either add or remove.") }
        let facts = [change.place(chat), McpChange.fact("Опрос", "Poll", poll.object("question")?.string("text") ?? "")]
        if let add {
            guard message.object("content")?.bool("can_add_option") == true else { throw McpError("This poll takes no new options from the user.") }
            let approved = try await change.confirm(alkuL("Добавить вариант в опрос?", "Add an Option to the Poll?"), alkuL("Добавить", "Add"), chats: [chat], facts, text: add, header: alkuL("Вариант", "Option"))
            try await approved.send("addPollOption", ["chat_id": chat, "message_id": id, "option": ["@type": "inputPollOption", "text": plain(add)] as [String: Any]])
        } else if let remove {
            guard options.indices.contains(remove - 1), let option = options[remove - 1].string("id") else { throw McpError("remove is a number from 1 to \(options.count).") }
            let approved = try await change.confirm(alkuL("Удалить вариант из опроса?", "Remove an Option from the Poll?"), alkuL("Удалить", "Remove"), isDestructive: true, chats: [chat], facts + [McpChange.fact("Вариант", "Option", text(options[remove - 1]))])
            try await approved.send("deletePollOption", ["chat_id": chat, "message_id": id, "option_id": option])
        }
        let now = try? await change.message(number, chat)
        return ["chat": change.reader.json(chat), "message_id": number, "options": (now?.object("content")?.object("poll")?.objects("options") ?? options).map(text)]
    }

    private static func tasks(_ texts: [String], from first: Int) throws -> [[String: Any]] {
        let texts = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard texts.allSatisfy({ !$0.isEmpty && $0.utf16.count <= 100 }) else { throw McpError("A task is 1 to 100 characters.") }
        return texts.enumerated().map { ["@type": "inputChecklistTask", "id": first + $0.offset, "text": plain($0.element)] }
    }

    static func sendChecklist(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), title = try change.text("title", limit: 255) ?? "", items = change.arguments.texts("items")
        guard !items.isEmpty else { throw McpError("items is 1 to 30 tasks.") }
        let tasks = try tasks(items, from: 1), othersAdd = change.arguments.flag("others_can_add"), othersTick = change.arguments.optionalFlag("others_can_complete") ?? true
        let (options, more) = try await options(change, chat)
        let rights = [othersTick ? alkuL("отмечать задачи", "tick tasks") : "", othersAdd ? alkuL("добавлять задачи", "add tasks") : ""].filter { !$0.isEmpty }.joined(separator: ", ")
        let approved = try await change.confirm(alkuL("Отправить список дел от вашего имени?", "Send a Checklist as You?"), alkuL("Отправить", "Send"), chats: [chat],
                                                [change.to(chat)] + more + [McpChange.fact("Другие могут", "Others can", rights.isEmpty ? alkuL("только смотреть", "only look") : rights)], text: ([title] + items.map { "☐ " + $0 }).joined(separator: "\n"), header: alkuL("Список", "Checklist"))
        let sent = try await approved.deliver(["@type": "inputMessageChecklist", "checklist": ["@type": "inputChecklist", "title": plain(title), "tasks": tasks, "others_can_add_tasks": othersAdd, "others_can_mark_tasks_as_done": othersTick] as [String: Any]], to: chat, options)
        return answer(change, sent, chat, ["sent": title, "tasks": items.count, "note": "update_checklist ticks tasks by their index (0 is the first)."])
    }

    static func updateChecklist(_ change: McpChange) async throws -> Any {
        let (chat, number, id, message) = try await change.target()
        guard let list = message.object("content")?.object("list"), message.object("content")?.type == "messageChecklist" else { throw McpError("Message \(number) isn't a checklist.") }
        let all = list.objects("tasks"), done = change.arguments.numbers("done"), undone = change.arguments.numbers("undone"), add = change.arguments.texts("add")
        guard !(done + undone + add.map { _ in 0 }).isEmpty else { throw McpError("Pass done, undone or add.") }
        guard (done + undone).allSatisfy(all.indices.contains), Set(done).isDisjoint(with: undone) else { throw McpError("done and undone are different indexes from 0 to \(all.count - 1).") }
        if !(done + undone).isEmpty, !list.bool("can_mark_tasks_as_done") { throw McpError("The user can't tick tasks in this checklist.") }
        if !add.isEmpty, !list.bool("can_add_tasks") { throw McpError("The user can't add tasks to this checklist.") }
        let new = try tasks(add, from: Int(all.compactMap { $0.int("id") }.max() ?? 0) + 1)
        guard all.count + new.count <= 30 else { throw McpError("A checklist has at most 30 tasks.") }
        func names(_ picked: [Int]) -> String { picked.map { text(all[$0]) }.joined(separator: "\n") }
        var facts = [change.place(chat), McpChange.fact("Список", "Checklist", list.object("title")?.string("text") ?? "")]
        if !done.isEmpty { facts.append(McpChange.fact("Отметить", "Tick", names(done))) }
        if !undone.isEmpty { facts.append(McpChange.fact("Снять отметку", "Untick", names(undone))) }
        if !add.isEmpty { facts.append(McpChange.fact("Добавить", "Add", add.joined(separator: "\n"))) }
        let approved = try await change.confirm(alkuL("Изменить список дел?", "Change the Checklist?"), alkuL("Изменить", "Change"), chats: [chat], facts)
        if !(done + undone).isEmpty { try await approved.send("markChecklistTasksAsDone", ["chat_id": chat, "message_id": id, "marked_as_done_task_ids": done.compactMap { all[$0].int("id") }, "marked_as_not_done_task_ids": undone.compactMap { all[$0].int("id") }]) }
        if !new.isEmpty { try await approved.send("addChecklistTasks", ["chat_id": chat, "message_id": id, "tasks": new]) }
        return ["chat": change.reader.json(chat), "message_id": number, "done": done, "undone": undone, "added": add]
    }

    // MARK: Places, dice, people

    static func point(_ arguments: McpArguments) throws -> (latitude: Double, longitude: Double) {
        guard let latitude = arguments.decimal("latitude"), let longitude = arguments.decimal("longitude"), abs(latitude) <= 90, abs(longitude) <= 180 else { throw McpError("latitude (-90 to 90) and longitude (-180 to 180) are required.") }
        return (latitude, longitude)
    }

    private static func location(_ point: (latitude: Double, longitude: Double)) -> [String: Any] { ["@type": "location", "latitude": point.latitude, "longitude": point.longitude, "horizontal_accuracy": 0] }
    private static func shown(_ point: (latitude: Double, longitude: Double)) -> McpChange.Fact { McpChange.fact("Место", "Place", "\(point.latitude), \(point.longitude)") }

    static func sendLocation(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), point = try point(change.arguments), title = try change.text("title", limit: 128, required: false), address = try change.text("address", limit: 256, required: false)
        var facts = [change.to(chat), shown(point)]
        if let title { facts.append(McpChange.fact("Название", "Name", title)) }
        if let address { facts.append(McpChange.fact("Адрес", "Address", address)) }
        let approved = try await change.confirm(alkuL("Отправить место от вашего имени?", "Send a Location as You?"), alkuL("Отправить", "Send"), chats: [chat], facts)
        let content: [String: Any] = title == nil && address == nil ? ["@type": "inputMessageLocation", "location": location(point)]
            : ["@type": "inputMessageVenue", "venue": ["@type": "venue", "location": location(point), "title": title ?? address ?? "", "address": address ?? "", "provider": "", "id": "", "type": ""] as [String: Any]]
        return answer(change, try await approved.deliver(content, to: chat), chat, ["sent": true])
    }

    static func liveLocation(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), action = change.arguments.text("action") ?? "start"
        func live(_ point: (latitude: Double, longitude: Double), _ seconds: Int) -> [String: Any] { ["@type": "liveLocation", "location": location(point), "live_period": seconds, "heading": 0, "proximity_alert_radius": 0] }
        if action == "start" {
            let point = try point(change.arguments), minutes = change.arguments.text("minutes") ?? "15", seconds = minutes == "until_off" ? LiveLocations.forever : (Int(minutes) ?? 15) * 60
            let approved = try await change.confirm(alkuL("Делиться геопозицией?", "Share a Live Location?"), alkuL("Делиться", "Share"), chats: [chat], [change.to(chat), shown(point), McpChange.fact("Сколько", "How long", minutes == "until_off" ? alkuL("пока не выключите", "until you stop it") : McpChange.span(seconds))])
            _ = try await approved.deliver(["@type": "inputMessageLiveLocation", "location": live(point, seconds)], to: chat)
            return ["chat": change.reader.json(chat), "sharing": minutes, "note": "update with new latitude and longitude moves it; stop ends it."]
        }
        // The user's own that is still running.
        let found = try await change.read("searchChatMessages", ["chat_id": chat, "query": "", "sender_id": Account.sender(change.store.myId ?? 0), "from_message_id": 0, "offset": 0, "limit": 100]).objects("messages")
        let now = Int(Date().timeIntervalSince1970)
        guard let message = found.first(where: { $0.bool("is_outgoing") && $0.object("content")?.type == "messageLiveLocation" && LiveLocations.left($0.object("content")!, date: Int($0.int("date") ?? 0), now: now) != 0 }), let id = message.int("id") else {
            throw McpError("The user shares no live location in “\(change.reader.title(chat))”.")
        }
        if action == "stop" {
            let approved = try await change.confirm(alkuL("Перестать делиться геопозицией?", "Stop Sharing the Live Location?"), alkuL("Остановить", "Stop"), chats: [chat], [change.place(chat)])
            try await approved.send("editMessageLiveLocation", ["chat_id": chat, "message_id": id])
            return ["chat": change.reader.json(chat), "stopped": true]
        }
        let point = try point(change.arguments), period = Int(message.object("content")?.object("location")?.int("live_period") ?? 0)
        let approved = try await change.confirm(alkuL("Передвинуть вашу геопозицию?", "Move Your Live Location?"), alkuL("Передвинуть", "Move"), chats: [chat], [change.place(chat), shown(point)])
        try await approved.send("editMessageLiveLocation", ["chat_id": chat, "message_id": id, "location": live(point, period)])
        return ["chat": change.reader.json(chat), "latitude": point.latitude, "longitude": point.longitude]
    }

    static func dice(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), emoji = change.arguments.text("emoji") ?? "🎲", (options, more) = try await options(change, chat)
        let approved = try await change.confirm(alkuL("Отправить \(emoji) от вашего имени?", "Send \(emoji) as You?"), alkuL("Отправить", "Send"), chats: [chat], [change.to(chat)] + more)
        let sent = try await approved.deliver(["@type": "inputMessageDice", "emoji": emoji, "clear_draft": false], to: chat, options)
        return answer(change, sent, chat, ["sent": emoji, "note": "Telegram rolls the value; read_messages shows it."])
    }

    static func contact(_ change: McpChange) async throws -> Any {
        let user = try await change.person(), chat = try await change.chat()
        let person: TDObject
        if let known = change.store.users[user]?.raw { person = known } else { person = try await change.read("getUser", ["user_id": user]) }
        guard let phone = person.string("phone_number"), !phone.isEmpty else { throw McpError("The user can't see this person's phone number, so there is no contact card to send.") }
        let first = person.string("first_name") ?? "", last = person.string("last_name") ?? ""
        let approved = try await change.confirm(alkuL("Отправить контакт от вашего имени?", "Send a Contact as You?"), alkuL("Отправить", "Send"), chats: [chat, user], [change.to(chat), McpChange.fact("Контакт", "Contact", [first, last].filter { !$0.isEmpty }.joined(separator: " ") + "\n+" + phone.filter(\.isNumber))])
        _ = try await approved.deliver(["@type": "inputMessageContact", "contact": ["@type": "contact", "phone_number": phone, "first_name": first, "last_name": last, "vcard": "", "user_id": user] as [String: Any]], to: chat)
        return ["sent": change.reader.identity(user), "to": change.reader.json(chat)]
    }

    static func sendAs(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), current = SendOptions.Sender(change.store.chats[chat]?.raw.object("message_sender_id"))
        let found = try await change.read("getChatAvailableMessageSenders", ["chat_id": chat]).objects("senders").compactMap { item in SendOptions.Sender(item.object("sender")).map { ($0, item.bool("needs_premium")) } }
        guard !found.isEmpty else { throw McpError("In “\(change.reader.title(chat))” the user's messages come only from the user.") }
        func id(_ sender: SendOptions.Sender) -> Int64 { switch sender { case .user(let id), .chat(let id): return id } }
        func json(_ sender: SendOptions.Sender) -> [String: Any] { id(sender) == change.store.myId ? ["id": String(id(sender)), "title": "me", "type": "user"] : change.reader.identity(id(sender)) }
        let open = found.filter { !change.access.isClosed(id($0.0)) }
        guard change.arguments.text("as") != nil else {
            return ["chat": change.reader.json(chat), "send_as": open.map { json($0.0).merging(["current": $0.0 == current, "needs_premium": $0.1]) { $1 } }, "note": "send_as with as switches who your messages in this chat come from."]
        }
        let wanted = try await change.chat("as")
        guard let match = open.first(where: { id($0.0) == wanted }) else { throw McpError("The user can't write as “\(change.reader.title(wanted))” in this chat.") }
        let approved = try await change.confirm(alkuL("Писать в чате от другого имени?", "Write Here as Someone Else?"), alkuL("Сменить", "Switch"), chats: [chat, wanted], [change.place(chat), McpChange.fact("От имени", "As", change.described(wanted))])
        try await approved.send("setChatMessageSender", ["chat_id": chat, "message_sender_id": match.0.td])
        return ["chat": change.reader.json(chat), "send_as": json(match.0)]
    }

    // MARK: Bots

    static func startBot(_ change: McpChange) async throws -> Any {
        let bot = try await change.chat(), parameter = change.arguments.text("parameter") ?? ""
        guard change.reader.kind(bot) == "bot" else { throw McpError("“\(change.reader.title(bot))” isn't a bot.") }
        guard parameter.range(of: "^[A-Za-z0-9_-]{0,64}$", options: .regularExpression) != nil else { throw McpError("parameter is up to 64 letters, digits, _ and -.") }
        let approved = try await change.confirm(alkuL("Запустить бота?", "Start the Bot?"), alkuL("Запустить", "Start"), chats: [bot], [McpChange.fact("Бот", "Bot", change.described(bot))] + (parameter.isEmpty ? [] : [McpChange.fact("Параметр", "Parameter", parameter)]), note: alkuL("Бот узнает ваше имя и сможет вам писать.", "The bot learns your name and can write to you."))
        try await approved.send("sendBotStartMessage", ["bot_user_id": bot, "chat_id": bot, "parameter": parameter])
        return ["sent": true, "chat": change.reader.json(bot)]
    }

    static func press(_ change: McpChange) async throws -> Any {
        let (chat, number, id, message) = try await change.target(), wanted = change.arguments.text("button") ?? ""
        guard let markup = message.object("reply_markup"), markup.type == "replyMarkupInlineKeyboard", let rows = markup["rows"] as? [[[String: Any]]] else { throw McpError("Message \(number) has no buttons.") }
        let all = rows.enumerated().flatMap { row in row.element.enumerated().map { (place: "\(row.offset):\($0.offset)", button: TDObject($0.element)) } }
        var found = all.filter { $0.place == wanted }
        if found.isEmpty { found = all.filter { $0.button.string("text") == wanted } }
        guard let button = found.first?.button, let type = button.object("type") else { throw McpError("There is no button “\(McpText.line(wanted))”. Buttons: \(all.map { "\($0.place) \($0.button.string("text") ?? "")" }.joined(separator: ", ")).") }
        guard found.count == 1 else { throw McpError("Several buttons are called so. Pass row:column: \(found.map(\.place).joined(separator: ", ")).") }
        let title = button.string("text") ?? ""
        switch type.type {
        case "inlineKeyboardButtonTypeUrl": return ["button": title, "url": type.string("url") ?? "", "note": "This button opens a link; nothing was sent."]
        case "inlineKeyboardButtonTypeCopyText": return ["button": title, "text": type.string("text") ?? ""]
        case "inlineKeyboardButtonTypeCallback":
            let bot = message.int("via_bot_user_id").flatMap { $0 == 0 ? nil : $0 } ?? message.object("sender_id")?.int("user_id")
            var facts = [change.place(chat), change.about(message), McpChange.fact("Кнопка", "Button", title)]
            if let bot, bot != chat { facts.append(McpChange.fact("Бот", "Bot", change.described(bot))) }
            let approved = try await change.confirm(alkuL("Нажать кнопку бота?", "Press the Bot's Button?"), alkuL("Нажать", "Press"), chats: [chat] + (bot.map { [$0] } ?? []), facts)
            let answer = try await approved.send("getCallbackQueryAnswer", ["chat_id": chat, "message_id": id, "payload": ["@type": "callbackQueryPayloadData", "data": type.string("data") ?? ""] as [String: Any]])
            if let url = answer.string("url"), !url.isEmpty { return ["button": title, "url": url] }
            if let text = answer.string("text"), !text.isEmpty { return ["button": title, "answer": text] }
            return ["button": title, "pressed": true, "note": "Read the chat again to see what the bot changed."]
        case "inlineKeyboardButtonTypeBuy": throw McpError("This button pays: only the user can press it.")
        case "inlineKeyboardButtonTypeCallbackWithPassword": throw McpError("This button asks for the user's password: only the user can press it.")
        case "inlineKeyboardButtonTypeLoginUrl": throw McpError("This button signs in on a website: only the user can press it.")
        default: throw McpError("This button only works in AlkuGram's window: the user has to press it.")
        }
    }

    private static func inlineKey(_ change: McpChange, _ bot: Int64, _ query: String) -> String { "\(change.context.client)|\(bot)|\(query)" }

    /// The bot learns who asks and what, so it is a change.
    static func inlineQuery(_ change: McpChange) async throws -> Any {
        let bot = try await change.chat("bot"), query = change.arguments.raw("query")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard change.reader.kind(bot) == "bot" else { throw McpError("bot must be an inline bot like @gif.") }
        let chat = change.arguments.has("chat") ? try await change.chat() : try await change.reader.chat("me")
        let approved = try await change.confirm(alkuL("Отправить запрос боту?", "Send a Query to the Bot?"), alkuL("Отправить", "Send"), chats: [bot, chat], [McpChange.fact("Бот", "Bot", change.described(bot)), McpChange.fact("Для чата", "For the chat", change.described(chat))], text: query,
                                                header: alkuL("Запрос", "Query"), note: alkuL("Бот узнает, что запрос от вас. В чат ничего не отправляется.", "The bot learns that the query is yours. Nothing is sent to the chat."))
        let found = try await approved.send("getInlineQueryResults", ["bot_user_id": bot, "chat_id": chat, "query": query, "offset": ""])
        if change.service.inlineAnswers.count >= 50 { change.service.inlineAnswers = [:] }
        change.service.inlineAnswers[inlineKey(change, bot, query)] = found
        let results = found.objects("results").prefix(20).map { result -> [String: Any] in
            var item: [String: Any] = ["id": result.string("id") ?? "", "type": result.type.replacingOccurrences(of: "inlineQueryResult", with: "").lowercased()]
            for key in ["title", "description"] { if let text = result.string(key) ?? result.object(item["type"] as? String ?? "")?.string(key), !text.isEmpty { item[key] = text } }
            return item
        }
        return ["bot": change.reader.json(bot) as Any, "query": query, "results": results, "note": "Send one with send_inline_result using its id."]
    }

    static func inlineResult(_ change: McpChange) async throws -> Any {
        let bot = try await change.chat("bot"), chat = try await change.chat(), query = change.arguments.raw("query")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", wanted = change.arguments.text("result_id") ?? ""
        guard change.reader.kind(bot) == "bot" else { throw McpError("“\(change.reader.title(bot))” isn't a bot.") }
        // Asking the bot again would be a change of its own.
        guard let found = change.service.inlineAnswers[inlineKey(change, bot, query)], let result = found.objects("results").first(where: { $0.string("id") == wanted }) else { throw McpError("This result isn't known: call inline_query with the same bot and query first.") }
        let words = ["title", "description", "url"].compactMap { result.string($0) ?? result.object("article")?.string($0) }.filter { !$0.isEmpty }.joined(separator: "\n")
        let approved = try await change.confirm(alkuL("Отправить результат бота от вашего имени?", "Send the Bot's Result as You?"), alkuL("Отправить", "Send"), chats: [chat, bot],
                                                [change.to(chat), McpChange.fact("Бот", "Bot", change.described(bot)), McpChange.fact("Запрос", "Query", query)], text: words, header: alkuL("Что выбрано", "What was chosen"), note: alkuL("Само сообщение составляет бот.", "The message itself is made by the bot."))
        let sent = try await approved.send("sendInlineQueryResultMessage", ["chat_id": chat, "query_id": found.string("inline_query_id") ?? String(found.int("inline_query_id") ?? 0), "result_id": wanted, "hide_via_bot": false])
        return answer(change, sent, chat, ["sent": true])
    }

    static func quickReply(_ change: McpChange) async throws -> Any {
        let chat = try await change.personalChat(), reply = try await McpWriteBusiness.reply(change, "shortcut")
        let approved = try await change.confirm(alkuL("Отправить быстрый ответ от вашего имени?", "Send a Quick Reply as You?"), alkuL("Отправить", "Send"), chats: [chat], [change.to(chat), McpChange.fact("Ответ", "Reply", "/" + reply.name), McpChange.fact("Сообщений", "Messages", String(reply.count))], text: McpWriteBusiness.words(reply), header: alkuL("Первое сообщение", "The first message"))
        try await approved.send("sendQuickReplyShortcutMessages", ["chat_id": chat, "shortcut_id": reply.id, "sending_id": 0])
        return ["sent": "/" + reply.name, "messages": reply.count, "chat": change.reader.json(chat)]
    }

    // MARK: Moderation

    static func factCheck(_ change: McpChange) async throws -> Any {
        let (chat, number, id, message) = try await change.target(), isRemoving = change.arguments.flag("delete")
        let text = isRemoving ? "" : try change.text("text", limit: 1024) ?? ""
        let approved = try await change.confirm(isRemoving ? alkuL("Убрать проверку фактов?", "Remove the Fact Check?") : alkuL("Добавить проверку фактов?", "Add a Fact Check?"), isRemoving ? alkuL("Убрать", "Remove") : alkuL("Добавить", "Add"), chats: [chat], [change.place(chat), change.about(message)], text: text)
        try await approved.send("setMessageFactCheck", ["chat_id": chat, "message_id": id, "text": plain(text)])
        return ["chat": change.reader.json(chat), "message_id": number, "fact_check": isRemoving ? "removed" : text]
    }

    static func antispamMistake(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group()
        guard let number = change.arguments.number("message_id") else { throw McpError("message_id is required.") }
        try change.require(rights.isAdmin && rights.kind == .supergroup, "review anti-spam", in: chat)
        let approved = try await change.confirm(alkuL("Сообщить об ошибке антиспама?", "Report an Anti-Spam Mistake?"), alkuL("Сообщить", "Report"), chats: [chat], [change.place(chat), McpChange.fact("Сообщение", "Message", String(number))])
        try await approved.send("reportSupergroupAntiSpamFalsePositive", ["supergroup_id": rights.groupId, "message_id": change.service.known(number)])
        return ["chat": change.reader.json(chat), "message_id": number, "reported": true]
    }

    /// Goes through Telegram's questions with an answer for each; the last step, the one that reports, is after the window.
    static func report(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), stories = change.arguments.numbers("story_ids"), numbers = change.arguments.numbers("message_ids"), reasons = change.arguments.texts("reasons"), comment = try change.text("comment", limit: 512, required: false) ?? ""
        guard stories.isEmpty || numbers.isEmpty else { throw McpError("Pass message_ids or story_ids, not both.") }
        guard stories.count <= 10 else { throw McpError("At most 10 stories at a time.") }
        let messages = numbers.isEmpty ? [] : try await reported(change, chat, numbers)
        func fields(_ option: String, _ text: String, story: Int?) -> (String, [String: Any]) {
            if let story { return ("reportStory", ["story_poster_chat_id": chat, "story_id": story, "option_id": option, "text": text]) }
            return ("reportChat", ["chat_id": chat, "option_id": option, "message_ids": numbers.map(change.service.known), "text": text])
        }
        let first = fields("", "", story: stories.first), list = try await change.read(first.0, first.1)
        func choices(_ answer: TDObject) -> [String] { answer.objects("options").compactMap { $0.string("text") } }
        guard !reasons.isEmpty else { return ["chat": change.reader.json(chat), "question": list.string("title") ?? "", "reasons": choices(list), "sent": false, "note": "Nothing was sent. Call again with reasons in order."] }
        func pick(_ reason: String, _ answer: TDObject) throws -> TDObject {
            let options = answer.objects("options")
            if let number = Int(reason), options.indices.contains(number - 1) { return options[number - 1] }
            guard let found = options.first(where: { $0.string("text")?.lowercased() == reason.lowercased() }) else { throw McpError("“\(McpText.line(reason))” isn't one of: \(choices(answer).joined(separator: ", ")).") }
            return found
        }
        _ = try pick(reasons[0], list)
        var facts = [change.place(chat), McpChange.fact("Причина", "Reason", reasons.joined(separator: " → "))]
        if !messages.isEmpty { facts.append(change.about(messages)) }
        if !stories.isEmpty { facts.append(McpChange.fact("Истории", "Stories", stories.map(String.init).joined(separator: ", "))) }
        let approved = try await change.confirm(alkuL("Пожаловаться в Telegram?", "Report to Telegram?"), alkuL("Пожаловаться", "Report"), chats: [chat], facts, text: comment, header: alkuL("Комментарий", "Comment"))
        for story in stories.isEmpty ? [nil] : stories.map(Optional.init) {
            var answer = list, rest = reasons[...]
            while answer.type.hasSuffix("OptionRequired") {
                guard let reason = rest.popFirst() else { return ["chat": change.reader.json(chat), "question": answer.string("title") ?? "", "reasons": choices(answer), "sent": false, "note": "Telegram asks one more thing: call again with this reason added."] }
                let request = fields(try pick(reason, answer).string("id") ?? "", "", story: story)
                answer = try await approved.send(request.0, request.1)
            }
            if answer.type.hasSuffix("TextRequired") {
                guard !comment.isEmpty || answer.bool("is_optional") else { return ["chat": change.reader.json(chat), "sent": false, "note": "Telegram asks for a comment: call again with comment."] }
                let request = fields(answer.string("option_id") ?? "", comment, story: story)
                answer = try await approved.send(request.0, request.1)
            }
            guard answer.type.hasSuffix("Ok") else { throw McpError(answer.type.hasSuffix("MessagesRequired") ? "Telegram wants to know which messages: pass message_ids." : "Telegram didn't take the report.") }
        }
        return ["chat": change.reader.json(chat), "reported": true, "reasons": reasons]
    }

    private static func reported(_ change: McpChange, _ chat: Int64, _ numbers: [Int]) async throws -> [TDObject] {
        var found: [TDObject] = []
        for number in Set(numbers).sorted() { found.append(try await change.message(number, chat)) }
        return found
    }
}
