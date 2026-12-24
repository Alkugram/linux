import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The greeting and the away message (business.message.loom), and choosing the chats they are for.
extension BusinessLibrary {
    func installMessages(_ libraries: LoomLibraries) {
        libraries.implementSource("businessMessage.data") { [weak self] _, _, emit in
            guard let self else { return {} }
            let kind = self.messageKind
            var saved: Value?
            self.replies.load()
            let update = { [weak self] in
                guard let self, let saved, self.replies.isLoaded else { return }
                emit(.record(["saved": saved, "shortcut": self.preview(kind, saved)]))
            }
            let stop = self.follow(update)
            self.info { info in
                saved = Self.saved(kind, info)
                update()
            }
            return stop
        }
        source(libraries, "businessMessage.recipients") { me, args in .list(Self.ids(args.first).map(me.recipient)) }
        libraries.implement("businessMessage.now") { _ in .int(Int(Date().timeIntervalSince1970)) }
        libraries.implement("businessMessage.dateLabel") { [strings] args in args.first?.asInt.map { .string(Self.dateLabel($0, strings)) } ?? .string("") }
        action(libraries, "businessMessage.openEditor") { me, args, _ in
            let known = args.first?.asInt.flatMap { me.replies.shortcut(Int64($0)) } ?? me.replies.shortcut(me.messageKind)
            me.openRoom(me.replies.room(named: known?.name ?? me.messageKind.name))
        }
        action(libraries, "businessMessage.deleteShortcut") { me, args, _ in
            guard let id = args.first?.asInt, me.replies.shortcut(Int64(id)) != nil else { return }
            me.change(TDObject("deleteQuickReplyShortcut", ["shortcut_id": id]))
        }
        action(libraries, "businessMessage.pickRecipients") { me, args, call in
            guard args.count == 3 else { return }
            let event = args[0].text, mode = args[1].text
            me.pickRecipients(first: mode == "selected" ? "newChats" : "existingChats", Self.ids(args[2])) { call.send(event, [.string(mode), Self.packed($0)]) }
        }
        action(libraries, "businessMessage.save") { me, args, _ in
            guard args.count == 2, let request = Self.request(me.messageKind, args[0], shortcut: args[1].asInt.map(Int64.init)) else { return }
            me.change(request)
        }
    }

    static func ids(_ value: Value?) -> [Int64] { texts(value).compactMap { Int64($0) } }
    static func packed(_ ids: [Int64]) -> Value { .list(ids.map { .string(String($0)) }) }

    // MARK: Settings

    static func saved(_ kind: QuickReplies.Kind, _ info: TDObject?) -> Value {
        let settings = info?.object(kind == .away ? "away_message_settings" : "greeting_message_settings")
        let recipients = BusinessRecipients(settings?.object("recipients")), schedule = settings?.object("schedule")
        let custom = schedule?.type == "businessAwayMessageScheduleCustom"
        return .record([
            "enabled": .bool(settings != nil), "shortcutId": settings?.int("shortcut_id").map { .int(Int($0)) } ?? .null,
            "recipientMode": .string(recipients.excludes ? "all" : "selected"),
            "include": packed(recipients.excludes ? [] : recipients.ids), "exclude": packed(recipients.excludes ? recipients.ids : []),
            "schedule": .string(custom ? "custom" : schedule?.type == "businessAwayMessageScheduleOutsideOfOpeningHours" ? "outside" : "always"),
            "start": custom ? .int(Int(schedule?.int("start_date") ?? 0)) : .null, "end": custom ? .int(Int(schedule?.int("end_date") ?? 0)) : .null,
            "offline": .bool(settings.map { $0.bool("offline_only") } ?? true), "period": .int(Int(settings?.int("inactivity_days") ?? 7)),
        ])
    }

    /// What Done sends; nil when the draft is not whole.
    static func request(_ kind: QuickReplies.Kind, _ draft: Value, shortcut: Int64?) -> TDObject? {
        guard case let .record(draft) = draft else { return nil }
        let name = kind == .away ? "setBusinessAwayMessageSettings" : "setBusinessGreetingMessageSettings", field = kind == .away ? "away_message_settings" : "greeting_message_settings"
        guard draft["enabled"]?.isTruthy == true else { return TDObject(name) }
        guard let shortcut else { return nil }
        let excludes = draft["recipientMode"]?.text == "all"
        var settings: [String: Any] = ["shortcut_id": shortcut, "recipients": BusinessRecipients(excludes: excludes, ids: ids(draft[excludes ? "exclude" : "include"])).td]
        if kind == .away {
            settings["@type"] = "businessAwayMessageSettings"
            settings["offline_only"] = draft["offline"]?.isTruthy == true
            switch draft["schedule"]?.text {
            case "always": settings["schedule"] = ["@type": "businessAwayMessageScheduleAlways"]
            case "outside": settings["schedule"] = ["@type": "businessAwayMessageScheduleOutsideOfOpeningHours"]
            case "custom":
                guard let start = draft["start"]?.asInt, let end = draft["end"]?.asInt else { return nil }
                settings["schedule"] = ["@type": "businessAwayMessageScheduleCustom", "start_date": start, "end_date": end] as [String: Any]
            default: return nil
            }
        } else {
            guard let period = draft["period"]?.asInt else { return nil }
            settings["@type"] = "businessGreetingMessageSettings"
            settings["inactivity_days"] = period
        }
        return TDObject(name, [field: settings])
    }

    private func preview(_ kind: QuickReplies.Kind, _ saved: Value) -> Value {
        var known: QuickReplies.Shortcut?
        if case let .record(fields) = saved, let id = fields["shortcutId"]?.asInt { known = replies.shortcut(Int64(id)) }
        guard let shortcut = known ?? replies.shortcut(kind) else { return .null }
        let me = account.store.myId.flatMap { account.store.users[$0] }
        // One not on the server yet cannot be chosen.
        return .record(["id": shortcut.isOnServer ? .int(Int(shortcut.id)) : .null, "avatar": .string(ownAvatar(50)), "title": .string(me?.name ?? ""),
                        "spans": .list(Self.preview(shortcut)), "count": .int(shortcut.count)])
    }

    /// stringForMediumDate.
    static func dateLabel(_ timestamp: Int, _ strings: Strings, calendar: Calendar = .current, now: Date = Date()) -> String {
        let date = Date(timeIntervalSince1970: Double(timestamp)), time = TimeFormat.time(date, seconds: false)
        if calendar.isDate(date, inSameDayAs: now) { return strings("Time.TodayAt", fallback: "today at %@").replacingFirst("%@", with: time) }
        if let next = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: next) { return strings("Time.TomorrowAt", fallback: "tomorrow at %@").replacingFirst("%@", with: time) }
        let day = calendar.component(.day, from: date), month = calendar.component(.month, from: date)
        return strings("Time.PreciseMediumDate_m\(month)", fallback: "\(month)/%@ at %@").replacingFirst("%@", with: String(day)).replacingFirst("%@", with: time)
    }

    // MARK: Recipients

    /// A chat's or a kind's row.
    func recipient(_ id: Int64) -> Value {
        var fields: [String: Value] = ["id": .string(String(id)), "mark": .string(""), "markWidth": .int(16), "leftMark": .string(""), "trust": .string("")]
        if let category = BusinessRecipients.category(id) {
            fields["title"] = .string(strings(category.key, fallback: category.title))
            fields["avatar"] = .string(Avatars.name(kind: category.glyph, size: 30))
            fields["isContact"] = .null
        } else {
            let user = account.store.users[account.store.chats[id]?.userId ?? id]
            fields["title"] = .string(user?.name ?? account.store.chats[id]?.title ?? "")
            fields["avatar"] = .string(avatars.name(forUser: user, id: id, size: 30))
            fields["isContact"] = .bool(isContact(id))
            let marks = PeerMarks(id, account.store)
            fields["badge"] = .string(marks.badge)
            fields["mark"] = .string(marks.mark)
            fields["leftMark"] = .string(marks.leftMark)
            fields["markWidth"] = .int(marks.width)
        }
        return .record(fields)
    }

    func isContact(_ id: Int64) -> Bool {
        loadContacts()
        let user = account.store.chats[id]?.userId ?? id
        return contacts?.contains(user) ?? false || account.store.users[user]?.raw.bool("is_contact") == true
    }

    private func loadContacts() {
        guard contacts == nil else { return }
        contacts = []
        account.client.send(TDObject("getContacts")) { [weak self] answer in
            self?.contacts = Set(answer.ints("user_ids"))
            self?.setNeedsUpdate()
        }
    }

    /// The Mac's BusinessSelectChatsRequest: kinds of chats and people, 100 at most. `first`: the kind offered before contacts
    /// and the others; "" for people only.
    func pickRecipients(first: String, _ ids: [Int64], title: String? = nil, _ done: @escaping ([Int64]) -> Void) {
        guard let pickers else { return }
        var request = PeerPickerRequest(title: title ?? strings("ChatList.Add.Placeholder", fallback: "Select Chats"), ok: strings("ChatList.Filter.Add.Done", fallback: "Done"), source: .chats, kinds: .users, limit: 100)
        request.selected = ids
        request.limitText = strings("Business.SelectPeers.Limit", fallback: "Limit Reached")
        if !first.isEmpty {
            request.categories = BusinessRecipients.categories.filter { [first, "contacts", "nonContacts"].contains($0.glyph) }
                .map { .init(id: $0.id, title: strings($0.key, fallback: $0.title), avatar: Avatars.name(kind: $0.glyph, size: 32)) }
            request.categoriesTitle = strings("Business.Message.SelectPeers.ChatTypes", fallback: "CHAT TYPES")
            request.peersTitle = strings("Business.Message.SelectPeers.Chats", fallback: "CHAT")
        }
        request.status = { [weak self] in
            guard let self else { return "" }
            return self.isContact($0) ? self.strings("Business.Message.Contact", fallback: "contact") : self.strings("Business.Message.NonContact", fallback: "non contact")
        }
        Task { @MainActor in
            guard let picked = await pickers.pick(request) else { return }
            var chats: [Int64] = []
            // TDLib wants chats; someone never written to has none yet (making one tells nobody).
            for id in picked { if BusinessRecipients.category(id) != nil { chats.append(id) } else if let chat = await pickers.chat(for: id) { chats.append(chat) } }
            done(chats)
            LoomTransaction.flush()
        }
    }
}
