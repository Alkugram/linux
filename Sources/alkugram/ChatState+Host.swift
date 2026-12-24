import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// The composer's options beside the text (ChatPaneState.swift has the rules): the send button's menu, scheduled
/// messages and their list, the silent bell, "send as", slow mode's notice and the state bars. Demo mode only:
///   --chat-state <blocked|bot|slow|restricted|restricted-until|no-text|no-stickers|left|kicked|senders|silent|scheduled|member|in-news|gifts|
///                 gigagroup|boost|premium|fee>[,…]   the open chat's state
///   --send-schedule   opens the date picker for the text in the field        --scheduled   opens the scheduled messages
func installChatState(_ app: AppContext, preview: PreviewHost) {
    let host = ChatStateHost(app, preview)
    chatStateHost = host
    app.pane.pickSchedule = { host.pickDate(initial: nil, done: $0) }
    preview.pickSchedule = { host.pickDate(initial: nil, done: $0) }
    preview.refusal = { [unowned app] batches in app.pane.refusal(app.pane.sendDefaults, batches.map { [$0] }) }
    preview.chat = { [unowned app] _ in host.previewChat(app.pane) }
    host.install()
    installChatStateDemo(app, host)
}

private(set) var chatStateHost: ChatStateHost?

final class ChatStateHost {
    let app: AppContext
    let dates: DateSelector
    unowned let preview: PreviewHost
    private var pane: ChatPaneLibrary { app.pane }
    private var strings: Strings { app.strings }
    private var isPremium: Bool { app.account.store.myId.flatMap { app.account.store.users[$0]?.isPremium } ?? false }

    init(_ app: AppContext, _ preview: PreviewHost) {
        self.app = app
        self.preview = preview
        dates = DateSelector(strings: app.strings)
    }

    func install() {
        let app = app, pane = app.pane, account = app.account
        pane.onNotice = { app.modals.toast($0) }
        let raw = account.onRawUpdate
        account.onRawUpdate = { update in
            raw?(update)
            // After the store has taken it.
            DispatchQueue.main.async { pane.handleState(update) }
        }
        account.scheduled.onChange = { chat in
            if chat == pane.writeChatId { pane.update() }
            if app.history.thread?.scheduled == true, chat == app.history.chatId { app.history.setNeedsUpdate() }
        }
        pane.onSent = { [weak self] options in
            if options.schedule != nil, pane.place != .scheduled { self?.openScheduled() }
        }
        app.actions.onScheduledMenu = { [weak self] id, point in self?.openMenu(id, at: point) }
        let more = pane.onMore
        pane.onMore = { [weak self] in
            if pane.place == .scheduled { self?.openListMenu() } else { more?() }
        }
        pane.onDeleteChat = { [unowned app] chat in
            guard let summary = app.account.store.chats[chat] else { return }
            let frame = app.shell.chatFrame
            chatMenu.confirmRemove(chatMenu.describe(summary), chatId: chat, at: CGPoint(x: frame.midX - 100, y: frame.maxY - 160), in: app.shell.bounds.size)
        }
        let emit = inputView.onEmit
        inputView.onEmit = { [weak self] name, args in
            guard let self, name == "composer" else { emit?(name, args); return }
            switch args.first?.asString {
            case "bell" where pane.isSecret: secretChatsHost?.openTimer(at: self.corner("timer") ?? self.corner("silent"))
            case "bell":
                let silent = pane.toggleSilentPosting()
                app.modals.toast(silent ? self.strings("Messages.Silent.Tooltip.Silent", fallback: "subscribers will receive a silent notification.")
                                        : self.strings("Messages.Silent.Tooltip", fallback: "subscribers will be notified when you post."))
            case "sendAs": self.openSenders()
            case "scheduled": self.openScheduled()
            case "gift": if let chat = pane.chatId { starsLibrary?.openCatalogue(for: chat) }
            case let side? where side.hasPrefix("side:"): pane.onState?(String(side.dropFirst(5)))
            case "slow": if let left = pane.slowModeLeft { app.modals.toast(pane.slowModeText(left)) }
            case "sendMenu": self.openSendMenu()
            default: emit?(name, args)
            }
        }
        app.modals.onPickDate = { [weak self] in self?.pickDay($0, title: $1, button: $2, done: $3) }
        // ChatSilentSendShortcut: Ctrl+Shift+Return.
        app.onKey { event in
            guard event.type == .keyDown, [36, 76].contains(event.keyCode), event.modifierFlags.contains(.shift),
                  !event.modifierFlags.isDisjoint(with: [.control, .command]), inputView.focusedFieldId != nil, pane.editing == nil else { return false }
            pane.submit { $0.silent = true }
            return true
        }
    }

    /// What the preview may offer in the open chat.
    func previewChat(_ pane: ChatPaneLibrary) -> PreviewSender.Chat {
        var chat = PreviewSender.Chat()
        chat.isSelf = pane.isSavedMessages
        chat.isSecret = pane.isSecret
        chat.takesPaidMedia = pane.takesPaidMedia
        chat.canSendWhenOnline = pane.canSendWhenOnline
        chat.schedules = pane.place == .scheduled
        chat.slowModeActive = pane.isSlowMode
        chat.slowModeLocked = pane.slowModeLeft != nil
        return chat
    }

    /// The top left corner of an element of the composer, in the window.
    private func corner(_ id: String) -> CGPoint? {
        guard let element = inputView.element(id: id) else { return nil }
        let frame = inputView.convert(inputView.absoluteFrame(element), to: app.shell)
        return CGPoint(x: frame.minX, y: frame.minY)
    }

    // MARK: The send button's menu (sendMessageMenuItems)

    func openSendMenu() {
        guard pane.editing == nil, pane.slowModeLeft == nil, !pane.field.isBlank, pane.room == nil else { return }
        var items: [MenuItem] = []
        if !pane.isSavedMessages { items.append(.init("silent", "Chat.Send.WithoutSound", "Send Without Sound", icon: "menu_mute", shortcut: "")) }
        if pane.place != .scheduled, !pane.isSecret {
            if pane.canSendWhenOnline { items.append(.init("online", "Chat.Send.SendWhenOnline", "Send When Online", icon: "menu_online")) }
            items.append(pane.isSavedMessages ? .init("schedule", "Chat.Send.SetReminder", "Set a Reminder", icon: "menu_schedule_message")
                                              : .init("schedule", "Chat.Send.ScheduledMessage", "Schedule Message", icon: "menu_schedule_message"))
        }
        if let hidden = app.hiddenSendItem { items.append(hidden) } // alku2-cloud
        guard !items.isEmpty, let corner = corner("send") else { return }
        let several = app.repeatSendItem.map { items.append($0) } != nil // alku1-alku
        let place = CGPoint(x: corner.x - 180, y: corner.y - CGFloat(items.count) * 28 - 16)
        app.showMenu(items, at: place, submenu: several ? { [unowned app] in $0.id == "repeat" ? app.repeatSendMenu : nil } : nil) { [weak self] picked in
            guard let self else { return }
            switch picked {
            case "repeat": self.app.showMenu(self.app.repeatSendMenu.items, at: place, pick: self.app.repeatSendMenu.pick)
            case "hidden": self.app.toggleHidden()
            case "silent": self.pane.submit { $0.silent = true }
            case "online": self.pane.submit { $0.schedule = .whenOnline }
            default: self.schedule()
            }
        }
    }

    /// Asks for the date and sends the field's text then.
    func schedule() { pane.askSchedule { [pane] schedule in pane.submit { $0.schedule = schedule } } }

    // MARK: Dates (DateSelectorModalController, .schedule)

    func pickDate(initial: SendOptions.Schedule?, title: String? = nil, online: Bool? = nil, done: @escaping (SendOptions.Schedule?) -> Void) {
        var start = Date().addingTimeInterval(3600), period = 0
        if case let .at(date, every)? = initial { start = date; period = every }
        let title = title ?? (pane.isSavedMessages ? strings("Chat.Send.SetReminder", fallback: "Set a Reminder") : strings("ScheduleController.Title", fallback: "Schedule Message"))
        openPicker(title: title, state: [
            "mode": .string("schedule"), "start": .double(start.timeIntervalSince1970.rounded(.down)), "hasSeconds": .bool(false),
            "period": period == 0 ? .null : .int(period), "info": .string(""), "action": .string(""),
        ], start: start, online: online ?? pane.canSendWhenOnline) { result in
            guard let result else { done(nil); return }
            if result["online"]?.isTruthy == true { done(.whenOnline); return }
            guard let date = result["date"]?.asDouble else { done(nil); return }
            done(.at(Date(timeIntervalSince1970: date), repeatEvery: result["period"]?.asInt ?? 0))
        }
    }

    /// `ui.pickDate`: a date and time for a form.
    func pickDay(_ start: Date, title: String, button: String, done: @escaping (Date) -> Void) {
        openPicker(title: title, button: button, state: [
            "mode": .string("date"), "start": .double(start.timeIntervalSince1970.rounded(.down)), "hasSeconds": .bool(false), "period": .null, "info": .string(""), "action": .string(""),
        ], start: start) { result in
            if let date = result?["date"]?.asDouble { done(Date(timeIntervalSince1970: date)) }
        }
    }

    private func openPicker(title: String, button: String? = nil, state: [String: Value], start: Date, online: Bool = false, done: @escaping (LoomRecord?) -> Void) {
        let app = app, dates = dates
        let modal = app.modals.open("app.date_picker", title: title, button: button, state: state, libraries: ["dateSelector", "account", "navigate"], implement: { libraries in
            dates.installSchedule(into: libraries, online: online, premium: self.isPremium) { day, picked in
                app.modals.open("calendar.picker", state: dates.calendarState(for: day, scale: Double(appTheme.scale)), libraries: ["calendarPicker"],
                                implement: { dates.installMonths(into: $0) }) { value in
                    if let seconds = value?.asDouble { picked(Date(timeIntervalSince1970: seconds)); LoomTransaction.flush() }
                }
            }
        }) { value in
            if case let .record(result)? = value { done(result) } else { done(nil) }
        }
        // The document has started itself with its default date by now.
        modal?.view.runtime.set("time", .record(["hours": .int(0), "minutes": .int(0), "seconds": .null]))
        modal?.view.handle("applyDay", [.double(start.timeIntervalSince1970.rounded(.down))])
        LoomTransaction.flush()
    }

    // MARK: Scheduled messages (ChatScheduleController)

    func openScheduled() {
        topics.openScheduled(title: pane.isSavedMessages ? strings("Chat.Title.Reminder", fallback: "Reminders") : strings("Chat.Title.ScheduledMessages", fallback: "Scheduled Messages"))
        LoomTransaction.flush()
    }

    private func openMenu(_ id: Int64, at point: CGPoint) {
        guard let chat = pane.writeChatId, let item = app.account.scheduled.item(chat, id) else { return }
        let account = app.account
        var items: [MenuItem] = [.init("now", "Chat.Context.Scheduled.SendNow", "Send Now", icon: "menu_send_now"),
                                 .init("time", "Chat.Context.Scheduled.Reschedule", "Re-schedule", icon: "menu_schedule_message")]
        let hasText = !MessageMenu.copyText(item.message).isEmpty
        if hasText {
            items.append(.init("copy", "Chat.Context.CopyText", "Copy Text", icon: "menu_copy"))
            items.append(.init("edit", "Message.Context.Edit", "Edit", icon: "menu_edit"))
        }
        items += [.separator, .init("delete", "Message.Context.Delete", "Delete", destructive: true, icon: "menu_delete")]
        app.showMenu(items, at: point) { [weak self] picked in
            guard let self else { return }
            let failed: (TDObject) -> Void = { [app = self.app] in if $0.type == "error" { app.modals.toast($0.string("message") ?? "") } }
            switch picked {
            case "now": account.reschedule(chat, id, nil, completion: failed)
            case "time":
                self.pickDate(initial: item.date.map { .at($0, repeatEvery: item.repeatEvery) }) { schedule in
                    if let schedule { account.reschedule(chat, id, schedule, completion: failed) }
                }
            case "copy": self.app.actions.copy(MessageMenu.copyText(item.message))
            case "edit": self.pane.setEdit(id)
            case "delete": Task { @MainActor in await self.delete(chat, [id]) }
            default: break
            }
        }
    }

    /// The header's ⋯: Cancel All.
    private func openListMenu() {
        guard let chat = pane.writeChatId, !app.account.scheduled.items(chat, in: pane.scheduledTopic).isEmpty else { return }
        let frame = app.shell.chatFrame
        app.showMenu([.init("clear", "Chat.Context.ClearScheduled", "Cancel All", destructive: true, icon: "menu_clear_history")], at: CGPoint(x: frame.maxX - 180, y: 56)) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                if await self.app.modals.confirm(title: self.strings("Chat.Context.ClearScheduled.Confirm.Header", fallback: "Scheduled Messages"),
                                                 text: self.strings("Chat.Context.ClearScheduled.Confirm.Info", fallback: "Are you sure you want to delete all scheduled messages?"),
                                                 ok: self.strings("Chat.Context.ClearScheduled.Confirm.OK", fallback: "Clear All"), destructive: true) {
                    self.request(chat, self.app.account.scheduled.items(chat, in: self.pane.scheduledTopic).map(\.message.id))
                }
            }
        }
    }

    @MainActor
    private func delete(_ chat: Int64, _ ids: [Int64]) async {
        if await app.modals.confirm(text: strings.plural("Chat.Confirm.DeleteMessages1", ids.count), ok: strings("Confirm.Delete", fallback: "Delete"), destructive: true) { request(chat, ids) }
    }

    private func request(_ chat: Int64, _ ids: [Int64]) {
        app.account.client.send(TDObject("deleteMessages", ["chat_id": chat, "message_ids": ids, "revoke": true])) { [app] result in
            if result.type == "error" { app.modals.toast(result.string("message") ?? "") }
        }
    }

    // MARK: Send as (ChatInputSendAsView's menu)

    func openSenders() {
        let senders = pane.senders, store = app.account.store
        guard !senders.isEmpty, let corner = corner("sendAs") else { return }
        var items = [MenuItem("header", "Chat.SendAs.Header", "SEND MESSAGE AS...", kind: .info)]
        for (index, (sender, _)) in senders.enumerated() {
            let title: String, detail: String, icon: String
            switch sender {
            case .user(let id):
                title = store.users[id]?.name ?? ""
                detail = strings("Chat.SendAs.PersonalAccount", fallback: "personal account")
                icon = app.avatars.name(forUser: store.users[id], id: id, size: 18)
            case .chat(let id):
                let chat = store.chats[id], type = chat?.raw.object("type")
                let count = store.memberCounts["s\(type?.int("supergroup_id") ?? 0)"] ?? 0
                title = chat?.title ?? ""
                detail = id == pane.writeChatId && type?.bool("is_channel") != true ? strings("Chat.SendAs.Anonymous", fallback: "anonymous admin")
                    : strings.plural(type?.bool("is_channel") == true ? "Chat.SendAs.Channel" : "Chat.SendAs.Group", count, separated: true)
                icon = chat.map { app.avatars.name(for: $0, size: 18) } ?? ""
            }
            items.append(MenuItem("\(index)", "", title, icon: icon, shortcut: detail))
        }
        app.menu.open(items, at: CGPoint(x: corner.x, y: corner.y - CGFloat(items.count) * 28 - 16), in: app.shell.bounds.size,
                      title: { [strings] in $0.key.isEmpty ? $0.fallback : strings($0.key, fallback: $0.fallback) }, shortcut: \.shortcut) { [weak self] picked in
            guard let self, let index = Int(picked), senders.indices.contains(index) else { return }
            if senders[index].needsPremium, !self.isPremium {
                openPremiumPage()
            } else {
                self.pane.choose(senders[index].sender)
            }
        }
    }
}

// MARK: - Demo

private func installChatStateDemo(_ app: AppContext, _ host: ChatStateHost) {
    guard let server = app.demo?.server else { return }
    let states = Set((app.option("--chat-state") ?? "").split(separator: ",").map(String.init))
    guard !states.isEmpty || app.flag("--send-schedule") || app.flag("--scheduled") else { return }
    app.after(1) {
        let store = app.account.store
        guard let chat = app.pane.chatId.flatMap({ store.chats[$0] }) else { return }
        let id = chat.id, type = chat.raw.object("type"), group = type?.int("supergroup_id") ?? 0
        func status(_ status: [String: Any]) {
            var fields = store.supergroups[group]?.fields ?? ["@type": "supergroup", "id": group]
            fields["status"] = status
            server.push(TDObject("updateSupergroup", ["supergroup": fields]))
        }
        let none = SendPermissions.Kind.allCases.reduce(into: ["@type": "chatPermissions"] as [String: Any]) { $0[$1.rawValue] = false }
        for state in states {
            switch state {
            case "blocked": server.push(TDObject("updateChatBlockList", ["chat_id": id, "block_list": ["@type": "blockListMain"]]))
            case "bot": server.push(TDObject("updateChatLastMessage", ["chat_id": id, "last_message": NSNull(), "positions": [Any]()]))
            case "slow": server.push(TDObject("updateSupergroupFullInfo", ["supergroup_id": group, "supergroup_full_info": ["@type": "supergroupFullInfo", "slow_mode_delay": 60, "slow_mode_delay_expires_in": 42.0]]))
            case "restricted": server.push(TDObject("updateChatPermissions", ["chat_id": id, "permissions": none]))
            case "no-text":
                var some = none
                some["can_send_photos"] = true
                server.push(TDObject("updateChatPermissions", ["chat_id": id, "permissions": some]))
            case "no-stickers":
                var most = SendPermissions.Kind.allCases.reduce(into: none) { $0[$1.rawValue] = true }
                most["can_send_other_messages"] = false
                server.push(TDObject("updateChatPermissions", ["chat_id": id, "permissions": most]))
            case "restricted-until":
                status(["@type": "chatMemberStatusRestricted", "is_member": true, "restricted_until_date": Int(Date().timeIntervalSince1970) + 86400, "permissions": none])
            case "left": status(["@type": "chatMemberStatusLeft"])
            case "gigagroup":
                var fields = store.supergroups[group]?.fields ?? ["@type": "supergroup", "id": group]
                fields["is_broadcast_group"] = true
                fields["status"] = ["@type": "chatMemberStatusMember"]
                server.push(TDObject("updateSupergroup", ["supergroup": fields]))
            case "member": status(["@type": "chatMemberStatusMember"])
            case "in-news":
                var fields = store.supergroups[group]?.fields ?? ["@type": "supergroup", "id": group]
                fields["is_hidden_from_chat_lists"] = true
                fields["status"] = ["@type": "chatMemberStatusMember"]
                server.push(TDObject("updateSupergroup", ["supergroup": fields]))
            case "gifts": server.push(TDObject("updateSupergroupFullInfo", ["supergroup_id": group, "supergroup_full_info": ["@type": "supergroupFullInfo", "can_send_gift": true]]))
            case "boost":
                status(["@type": "chatMemberStatusMember"])
                server.push(TDObject("updateChatPermissions", ["chat_id": id, "permissions": none]))
                server.push(TDObject("updateSupergroupFullInfo", ["supergroup_id": group, "supergroup_full_info": ["@type": "supergroupFullInfo", "unrestrict_boost_count": 4, "my_boost_count": 0]]))
            case "premium", "fee":
                guard let user = chat.userId, var fields = store.users[user]?.raw.fields else { break }
                fields["restricts_new_chats"] = state == "premium"
                server.on("canSendMessageToUser", TDObject(state == "premium" ? "canSendMessageToUserResultUserRestrictsNewChats" : "canSendMessageToUserResultOk"))
                server.push(TDObject("updateUser", ["user": fields]))
                if state == "fee" { server.push(TDObject("updateUserFullInfo", ["user_id": user, "user_full_info": ["@type": "userFullInfo", "incoming_paid_message_star_count": 50]])) }
                app.pane.reloadState()
            case "kicked": status(["@type": "chatMemberStatusBanned", "banned_until_date": 0])
            case "silent": server.push(TDObject("updateChatDefaultDisableNotification", ["chat_id": id, "default_disable_notification": true]))
            case "senders":
                let me = store.myId ?? 0
                let others = store.chats.values.filter { $0.raw.object("type")?.bool("is_channel") == true && $0.id != id }.sorted { $0.id < $1.id }.prefix(2)
                server.on("getChatAvailableMessageSenders") { _ in
                    TDObject("chatMessageSenders", ["senders": ([["@type": "chatMessageSender", "sender": SendOptions.Sender.user(me).td, "needs_premium": false]] as [[String: Any]])
                        + others.map { ["@type": "chatMessageSender", "sender": SendOptions.Sender.chat($0.id).td, "needs_premium": true] }])
                }
                if var fields = store.supergroups[group]?.fields { // a group with a channel, where one may choose
                    fields["has_linked_chat"] = true
                    server.push(TDObject("updateSupergroup", ["supergroup": fields]))
                }
                server.push(TDObject("updateChatMessageSender", ["chat_id": id, "message_sender_id": SendOptions.Sender.user(me).td]))
                app.pane.reloadState()
            case "scheduled":
                for (text, hours) in [("The build notes, before the meeting", 3), ("Happy New Year!", 24 * 9)] {
                    app.account.send(content: ["@type": "inputMessageText", "text": ["@type": "formattedText", "text": text] as [String: Any]], to: id,
                                     options: SendOptions(schedule: .at(Date().addingTimeInterval(Double(hours) * 3600))))
                }
                app.account.send(content: ["@type": "inputMessageText", "text": ["@type": "formattedText", "text": "Are you there?"] as [String: Any]], to: id, options: SendOptions(schedule: .whenOnline))
            default: print("alkugram: no chat state \(state)")
            }
        }
        if app.flag("--scheduled") { app.after(0.3) { host.openScheduled() } }
        if app.flag("--send-schedule") { host.schedule() }
    }
}
