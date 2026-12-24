import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// An open chat's calendar, the Mac's `calendar.modal.loom` (CalendarModalLoomLibrary): the days with a picture or video
/// show it, a click goes to the day, and the check mark clears the history of the days picked.
public final class ChatCalendar {
    private let account: Account
    private let strings: Strings
    private let months: CalendarSearch
    /// nil in a topic, comments and a secret chat, as on the Mac: no pictures, no clearing.
    private var chatId: Int64?
    private var media: [Int: HistoryMessage] = [:]
    /// The oldest message asked up to; 0 when there are no more.
    private var next: Int64 = 0
    private var month = Date()
    private var isLoading = false
    private var turn = 0
    private var paths: [Int64: String] = [:]
    private var requested: Set<Int64> = []
    private var emitters: [UUID: (Value) -> Void] = [:]
    private var plan: Plan?
    /// A picture by the history's name for it.
    public var picture: (String) -> LoomCGImage? = { _ in nil }
    public var thumbnail: (TDObject, String) -> String? = { _, _ in nil }
    /// What the chat lets the user do (ChatMenu.describe).
    public var describe: (Int64) -> ChatMenuChat? = { _ in nil }

    struct Plan: Equatable {
        enum Scope: String { case person = "default", all, own }
        var chatId: Int64
        /// The first second and the last one.
        var from: Int, to: Int
        var days: Int
        var scope: Scope
        var isPrivate = false, isChannel = false
    }

    public init(account: Account, strings: Strings) {
        self.account = account
        self.strings = strings
        months = CalendarSearch(strings: strings)
    }

    private let calendar = Calendar(identifier: .gregorian)
    private func start(_ date: Date) -> Int { Int(calendar.startOfDay(for: date).timeIntervalSince1970) }
    private func monthStart(_ date: Date) -> Date { calendar.dateInterval(of: .month, for: date)?.start ?? date }
    private static func date(_ value: Value?) -> Date? { value?.asDouble.map { Date(timeIntervalSince1970: $0) } }

    /// The document's state, opened on `current`.
    public func open(_ chatId: Int64?, current: Date, scale: Double) -> [String: Value] {
        self.chatId = chatId
        media = [:]
        next = 0
        plan = nil
        turn += 1
        isLoading = false
        month = monthStart(current)
        if chatId != nil { load(from: 0) }
        let kind = chatId.flatMap(describe)?.kind
        return ["month": .int(Int(month.timeIntervalSince1970)), "selectedDay": .int(start(current)), "backingScale": .double(scale),
                "canSelectInitially": .bool([.user, .bot, .savedMessages, .service].contains(kind))]
    }

    // MARK: - The days' pictures

    /// getChatMessageCalendar gives a page of days; older pages are asked for once the month shown needs them.
    private func load(from message: Int64) {
        guard let chatId, !isLoading else { return }
        isLoading = true
        let turn = turn
        account.client.send(TDObject("getChatMessageCalendar", ["chat_id": chatId, "filter": ["@type": "searchMessagesFilterPhotoAndVideo"], "from_message_id": message])) { [weak self] result in
            guard let self, turn == self.turn else { return }
            self.isLoading = false
            let found = result.objects("days").compactMap { $0.object("message") }.map { HistoryMessage($0) }
            self.next = found.map(\.id).min().flatMap { $0 == message ? nil : $0 } ?? 0
            for message in found where !message.isOnce && ["messagePhoto", "messageVideo"].contains(message.contentType) {
                let day = self.start(Date(timeIntervalSince1970: Double(message.date)))
                if (self.media[day]?.id ?? 0) < message.id { self.media[day] = message }
            }
            self.publish()
            self.loadMonth()
        }
    }

    private func loadMonth() {
        guard next != 0, let oldest = media.values.map(\.date).min(), Double(oldest) >= month.timeIntervalSince1970 else { return }
        load(from: next)
    }

    /// The picture's name for the history's image source, asking TDLib for the file once.
    private func source(_ message: HistoryMessage) -> String? {
        let content = message.content
        let holder = content?.object(message.contentType == "messagePhoto" ? "photo" : "video")
        let small = holder.flatMap { thumbnail($0, "calendar\(message.chatId):\(message.id)") }
        if content?.bool("has_spoiler") == true { return small }
        let file: TDObject?
        if message.contentType == "messagePhoto" {
            let sizes = holder?.objects("sizes") ?? []
            file = (sizes.first { ($0.int("width") ?? 0) >= 100 } ?? sizes.last)?.object("photo")
        } else { file = holder?.object("thumbnail")?.object("file") }
        guard let file, let id = file.int("id") else { return small }
        if let path = ProfileLibrary.localPath(file) ?? paths[id] { return (message.contentType == "messagePhoto" ? "photo:\(id):" : "media:visual:f:") + path }
        if requested.insert(id).inserted {
            account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 2, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
                guard let self, let path = ProfileLibrary.localPath(file) else { return }
                self.paths[id] = path
                self.publish()
            }
        }
        return small
    }

    private var sources: [String: String] = [:]

    var previews: Value {
        var days: [String: Value] = [:]
        for (day, message) in media where monthStart(Date(timeIntervalSince1970: Double(day))) == month {
            guard let source = source(message) else { continue }
            // A thumbnail that arrives gets a new name.
            let name = "calendarPreview:\(message.chatId):\(message.id):\(source.hasPrefix("photo:") || source.hasPrefix("media:visual:f:") ? 2 : 1)"
            sources[name] = source
            days[String(day)] = .string(name)
        }
        return .record(.init(uniqueKeysWithValues: days.map { ($0.key, $0.value) }))
    }

    public func image(_ name: String) -> LoomCGImage? { sources[name].flatMap(picture)?.middleSquare() }

    private func publish() { let value = previews; for emit in emitters.values { emit(value) } }

    // MARK: - Clearing days

    /// chatCalendarCanClearRange: everyone's own copy, a group's messages by its rights, a channel's by an administrator.
    static func canClear(_ chat: ChatMenuChat?) -> Bool {
        switch chat?.kind {
        case .user, .bot, .savedMessages, .service, .basicGroup, .supergroup: return true
        case .channel: return chat?.canDeleteMessages == true
        default: return false
        }
    }

    func days(_ from: Date, _ to: Date) -> Int { from > to ? 0 : (calendar.dateComponents([.day], from: from, to: to).day ?? 0) + 1 }

    /// The confirmation's words (CalendarRangeDeletion.prepare); null when the days cannot be cleared.
    func prepare(_ from: Date?, _ to: Date?) -> Value {
        plan = nil
        guard let chatId, let from, let to, from <= to, to <= calendar.startOfDay(for: months.now()), let end = calendar.date(byAdding: .day, value: 1, to: to),
              let chat = describe(chatId), Self.canClear(chat) else { return .null }
        var plan = Plan(chatId: chatId, from: Int(from.timeIntervalSince1970), to: Int(end.timeIntervalSince1970) - 1, days: days(from, to), scope: .person)
        var words: [String: Value] = [:]
        switch chat.kind {
        case .user, .service:
            plan.isPrivate = true
            words["peerName"] = .string(account.store.users[chatId]?.raw.string("first_name")?.nonEmpty ?? account.store.chats[chatId]?.title ?? "")
        case .bot, .savedMessages: plan.isPrivate = true
        case .basicGroup: if chat.isAdmin { words["canDeleteForAllMembers"] = .bool(true) }
        default:
            plan.isChannel = true
            plan.scope = chat.canDeleteMessages ? .all : .own
        }
        self.plan = plan
        words["scope"] = .string(plan.scope.rawValue)
        words["days"] = .int(plan.days)
        return .record(.init(uniqueKeysWithValues: words.map { ($0.key, $0.value) }))
    }

    /// Clears what `prepare` was asked about: deleteChatMessagesByDate in a private chat, elsewhere deleteMessages of
    /// the messages found. The outcome is the document's: both, local, messages, empty or cancelled, and a count.
    @MainActor func clear(everyone: Bool) async -> (outcome: String, count: Int) {
        guard let plan else { return ("cancelled", 0) }
        self.plan = nil
        // Not to be kept as "deleted by its sender".
        let known = account.history.messages(plan.chatId).filter { (plan.from...plan.to).contains($0.date) }.map(\.id)
        if plan.isPrivate {
            account.history.forget(plan.chatId, known)
            let result = try? await account.client.request(TDObject("deleteChatMessagesByDate", ["chat_id": plan.chatId, "min_date": plan.from, "max_date": plan.to, "revoke": everyone]))
            return result == nil ? ("cancelled", 0) : (everyone ? "both" : "local", plan.days)
        }
        guard let ids = await messages(plan) else { return ("cancelled", 0) }
        guard !ids.isEmpty else { return ("empty", 0) }
        account.history.forget(plan.chatId, plan.scope == .own ? ids : Array(Set(ids + known)))
        for start in stride(from: 0, to: ids.count, by: 100) {
            let part = Array(ids[start..<min(start + 100, ids.count)])
            guard (try? await account.client.request(TDObject("deleteMessages", ["chat_id": plan.chatId, "message_ids": part, "revoke": plan.isChannel || everyone]))) != nil else {
                return start == 0 ? ("cancelled", 0) : ("messages", start)
            }
        }
        return ("messages", ids.count)
    }

    /// The messages of the days, the user's own ones without the right to delete others'; nil when TDLib failed.
    @MainActor private func messages(_ plan: Plan) async -> [Int64]? {
        var from: Int64
        do {
            guard let last = try await account.client.request(TDObject("getChatMessageByDate", ["chat_id": plan.chatId, "date": plan.to])).int("id") else { return [] }
            from = last
        } catch { return [] } // nothing up to that day
        var ids: [Int64] = [], first = true
        while true {
            guard let page = try? await account.client.request(TDObject("getChatHistory", ["chat_id": plan.chatId, "from_message_id": from, "offset": first ? -1 : 0, "limit": 100, "only_local": false])) else { return nil }
            let found = page.objects("messages")
            for message in found {
                guard let id = message.int("id"), !ids.contains(id), let date = message.int("date"), (plan.from...plan.to).contains(Int(date)) else { continue }
                if plan.scope == .own, !message.bool("is_outgoing") { continue }
                ids.append(id)
            }
            guard let oldest = found.compactMap({ $0.int("id") }).min(), first || oldest < from, (found.compactMap { $0.int("date") }.min() ?? 0) >= plan.from else { return ids }
            from = oldest
            first = false
        }
    }

    // MARK: - The library

    public func install(into libraries: LoomLibraries) {
        libraries.implement("calendarModal.month") { [self] args in Self.date(args.first).map(months.month) ?? .null }
        libraries.implement("calendarModal.changeYear") { [self] args in
            guard args.count > 2, let month = Self.date(args[0]), let day = Self.date(args[1]), let year = args[2].asInt else { return .null }
            return changeYear(month: month, day: day, year: year)
        }
        libraries.implement("calendarModal.dayCount") { [self] args in
            guard args.count > 1, let from = Self.date(args[0]), let to = Self.date(args[1]) else { return .int(0) }
            return .int(days(from, to))
        }
        libraries.implementSource("calendarModal.previews") { [weak self] args, _, emit in
            guard let self else { return {} }
            if let shown = Self.date(args.first) { self.month = self.monthStart(shown) }
            let id = UUID()
            self.emitters[id] = emit
            emit(self.previews)
            self.loadMonth()
            return { [weak self] in self?.emitters[id] = nil }
        }
        libraries.implementSource("calendarModal.canSelect") { [weak self] _, _, emit in
            emit(.bool(Self.canClear(self?.chatId.flatMap { self?.describe($0) })))
            return {}
        }
        libraries.implementAction("calendarModal.prepareClear") { [weak self] args, call in
            guard let self, args.count > 2 else { call.reply(); return }
            call.send(args[0].text, [self.prepare(Self.date(args[1]), Self.date(args[2]))])
            call.reply()
        }
        libraries.implementAction("calendarModal.clear") { [weak self] args, call in
            let event = args.first?.text ?? "", everyone = args.count > 1 && args[1].isTruthy
            Task { @MainActor in
                let done = await self?.clear(everyone: everyone) ?? ("cancelled", 0)
                call.send(event, [.string(done.0), .int(done.1)])
                LoomTransaction.flush()
            }
            call.reply()
        }
    }

    /// CalendarPickerDates.changeYear, for the past only.
    func changeYear(month: Date, day: Date, year: Int) -> Value {
        let today = calendar.startOfDay(for: months.now()), current = calendar.component(.year, from: today)
        let number = calendar.component(.day, from: day)
        guard let target = calendar.date(from: DateComponents(year: min(max(year, CalendarSearch.lowYear), current), month: calendar.component(.month, from: month), day: 1)),
              let last = calendar.range(of: .day, in: .month, for: target)?.count else { return .null }
        func selection(_ date: Date?) -> Value {
            date.map { .record(["month": .int(Int(monthStart($0).timeIntervalSince1970)), "day": .int(Int($0.timeIntervalSince1970))]) } ?? .null
        }
        return .record([
            "dayNumber": .int(number), "lastDayNumber": .int(last), "candidate": number > last ? .null : selection(calendar.date(byAdding: .day, value: number - 1, to: target)),
            "lastDay": selection(calendar.date(byAdding: .day, value: last - 1, to: target)), "today": selection(today), "limit": .null, "year": .int(year), "noYear": .int(1),
            "lowYear": .int(CalendarSearch.lowYear), "currentYear": .int(current), "canBeNoYear": .bool(false), "onlyFuture": .bool(false),
        ])
    }
}
