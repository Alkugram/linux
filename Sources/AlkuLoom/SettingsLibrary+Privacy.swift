import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The privacy rule whose page is open. A page changes this copy; `save` sends what differs when the page goes, as the Mac does.
final class PrivacyEditor {
    let kind: String
    /// "main" and, for calls, "p2p"; for paid messages "main" is who writes for free.
    var rules: [String: PrivacyRules]
    let before: [String: PrivacyRules]
    /// Which exceptions the exceptions page shows: disable, enable, p2p.disable or p2p.enable.
    var list = "enable"
    var changed: (() -> Void)?

    init(kind: String, rules: [String: PrivacyRules]) {
        self.kind = kind
        self.rules = rules
        before = rules
    }

    private var ruleKey: String { list.hasPrefix("p2p.") ? "p2p" : "main" }
    private var allows: Bool { list.hasSuffix("enable") }
    /// The whole group of people this list may hold besides chosen ones.
    var extra: String? { allows && list == "enable" ? ["groupInvitations": "premium", "gifts": "bots"][kind] : nil }

    var ids: [Int64] {
        get { (allows ? rules[ruleKey]?.allowed : rules[ruleKey]?.denied) ?? [] }
        set {
            if allows { rules[ruleKey]?.setAllowed(newValue) } else { rules[ruleKey]?.setDenied(newValue) }
        }
    }

    var hasExtra: Bool {
        get { extra == "premium" ? rules["main"]?.allowsPremium == true : extra == "bots" ? rules["main"]?.allowsBots == true : false }
        set { if extra == "premium" { rules["main"]?.allowsPremium = newValue } else if extra == "bots" { rules["main"]?.allowsBots = newValue } }
    }
}

/// Settings ▸ Privacy: the pages of one rule (settings.privacy.selective), its exceptions, who may write (settings.privacy.messages),
/// blocked users and the default auto-delete timer.
extension SettingsLibrary {
    // MARK: Values

    /// People behind a list of exceptions: a group counts with all its members.
    func peopleCount(_ ids: [Int64]) -> Int { ids.reduce(0) { $0 + (isGroup($1) ? max(1, memberCount($1) ?? 1) : 1) } }

    func isGroup(_ id: Int64) -> Bool {
        guard let type = account.store.chats[id]?.raw.object("type")?.type else { return id < 0 }
        return type == "chatTypeSupergroup" || type == "chatTypeBasicGroup"
    }

    private func memberCount(_ chatId: Int64) -> Int? {
        guard let type = account.store.chats[chatId]?.raw.object("type") else { return nil }
        return account.store.memberCounts[type.type == "chatTypeBasicGroup" ? "b\(type.int("basic_group_id") ?? 0)" : "s\(type.int("supergroup_id") ?? 0)"]
    }

    private func currentRules(_ kind: String) -> PrivacyRules? { server["privacy." + kind].map(PrivacyRules.init) }


    private func readRules(_ kind: String, _ setting: String, _ names: [String]) {
        read("privacy." + kind, TDObject("getUserPrivacySettingRules", ["setting": ["@type": setting]]), inDemo: true, publishing: names)
    }

    private func saveRules(_ kind: String, _ setting: String, _ rules: PrivacyRules) {
        let td = rules.td(isGroup: isGroup)
        serverChange(TDObject("setUserPrivacySettingRules", ["setting": ["@type": setting], "rules": td.fields]), cache: "privacy." + kind, value: td,
                     publishing: ["privacySecurity.state"])
    }

    static let otherRules = ["p2p": "userPrivacySettingAllowPeerToPeerCalls", "discovery": "userPrivacySettingAllowFindingByPhoneNumber",
                             "unpaid": "userPrivacySettingAllowUnpaidMessages"]

    // MARK: One rule

    func openPrivacy(_ kind: String) {
        if kind == "messages" { openMessagesPrivacy(); return }
        guard Self.privacyKeys.contains(where: { $0.key == kind }), let main = currentRules(kind) else { return }
        privacyEditor = PrivacyEditor(kind: kind, rules: ["main": main])
        let names = ["selectivePrivacy.state"]
        switch kind {
        case "voiceCalls": readRules("p2p", Self.otherRules["p2p"]!, names)
        case "phoneNumber": readRules("discovery", Self.otherRules["discovery"]!, names)
        case "presence": read("privacy.readDate", TDObject("getReadDatePrivacySettings"), inDemo: true, publishing: names)
        default: break
        }
        if ["profilePhoto", "birthday", "gifts"].contains(kind), let me = account.store.myId {
            read("privacy.me", TDObject("getUserFullInfo", ["user_id": me]), inDemo: true, publishing: names)
        }
        let titles = ["presence": "LastSeen", "groupInvitations": "Groups"]
        onPush?("settings.privacy.selective", "PrivacySettings." + (titles[kind] ?? kind.prefix(1).uppercased() + kind.dropFirst()), [:])
    }

    /// nil until everything the page starts from is there: it copies `initial` only once.
    func selectivePrivacyData() -> Value {
        guard let editor = privacyEditor, let main = editor.rules["main"] else { return .null }
        let me = server["privacy.me"], photo = me?.object("public_photo")
        var initial: [String: Value] = ["setting": .string(editor.before["main"]!.mode.rawValue), "p2p": .null, "discovery": .null, "hideReadTime": .null,
                                        "gifts": .null, "showGiftButton": .null]
        switch editor.kind {
        case "voiceCalls":
            guard let p2p = currentRules("p2p") else { return .null }
            if editor.rules["p2p"] == nil { editor.rules["p2p"] = p2p }
            initial["p2p"] = .string(p2p.mode.rawValue)
        case "phoneNumber":
            guard let discovery = currentRules("discovery") else { return .null }
            initial["discovery"] = .bool(discovery.mode == .everybody)
        case "presence":
            guard let dates = server["privacy.readDate"] else { return .null }
            initial["hideReadTime"] = .bool(!dates.bool("show_read_date"))
        case "gifts":
            guard let gifts = me?.object("gift_settings") else { return .null }
            let accepted = gifts.object("accepted_gift_types")
            initial["gifts"] = .record(Self.giftTypes.mapValues { .bool(!(accepted?.bool($0) ?? true)) })
            initial["showGiftButton"] = .bool(gifts.bool("show_gift_button"))
        case "profilePhoto", "birthday":
            guard me != nil else { return .null }
        default: break
        }
        let p2p = editor.rules["p2p"]
        return .record([
            "kind": .string(editor.kind), "premium": .bool(isPremium), "initial": .record(initial),
            "counts": .record(["disable": .int(peopleCount(main.denied)), "enable": .int(peopleCount(main.allowed)),
                               "p2pDisable": .int(peopleCount(p2p?.denied ?? [])), "p2pEnable": .int(peopleCount(p2p?.allowed ?? []))]),
            "enableForPremium": .bool(main.allowsPremium), "enableForBots": .bool(main.allowsBots), "disablePeerCount": .int(main.denied.count),
            "hasBirthday": .bool(me?.object("birthdate") != nil), "hasFallbackPhoto": .bool(photo != nil),
            "fallbackAvatar": photo.flatMap(fallbackAvatar).map(Value.string) ?? .null, "uploading": .bool(uploadsPublicPhoto),
        ])
    }

    /// The page's names of the gift types (true: not accepted) and TDLib's.
    static let giftTypes = ["unlimited": "unlimited_gifts", "limited": "limited_gifts", "unique": "upgraded_gifts", "channel": "gifts_from_channels",
                            "premium": "premium_subscription"]

    private func fallbackAvatar(_ photo: TDObject) -> String? {
        guard let file = photo.objects("sizes").first?.object("photo") else { return nil }
        return avatars.photoName(file, size: 30)
    }

    private func setPublicPhoto(_ request: TDObject) {
        uploadsPublicPhoto = true
        publish(["selectivePrivacy.state"])
        account.client.send(request) { [weak self] result in
            guard let self else { return }
            self.uploadsPublicPhoto = false
            if result.type == "error" { self.onError?(self.strings("UnknownError")) }
            self.publish(["selectivePrivacy.state"])
            if let me = self.account.store.myId {
                self.read("privacy.me", TDObject("getUserFullInfo", ["user_id": me]), inDemo: true, publishing: ["selectivePrivacy.state"])
            }
        }
    }

    /// The page is gone: sends what was changed there.
    func savePrivacy(_ record: LoomRecord) {
        guard let editor = privacyEditor, let setting = Self.privacyKeys.first(where: { $0.key == editor.kind })?.setting else { return }
        privacyEditor = nil
        var main = editor.rules["main"]!
        if let mode = record["setting"]?.asString.flatMap(PrivacyRules.Mode.init) { main.mode = mode }
        if main.effective != editor.before["main"]!.effective { saveRules(editor.kind, setting, main) }
        if var p2p = editor.rules["p2p"], let mode = record["p2p"]?.asString.flatMap(PrivacyRules.Mode.init) {
            p2p.mode = mode
            if p2p.effective != currentRules("p2p")?.effective { saveRules("p2p", Self.otherRules["p2p"]!, p2p) }
        }
        // Who finds the account by its number matters only while nobody sees the number.
        if editor.kind == "phoneNumber", main.mode == .nobody, case let .bool(all)? = record["discovery"], let before = currentRules("discovery"), (before.mode == .everybody) != all {
            saveRules("discovery", Self.otherRules["discovery"]!, PrivacyRules(mode: all ? .everybody : .contacts))
        }
        if case let .bool(hide)? = record["hideReadTime"], let before = server["privacy.readDate"], before.bool("show_read_date") == hide {
            let value = TDObject("readDatePrivacySettings", ["show_read_date": !hide])
            serverChange(TDObject("setReadDatePrivacySettings", ["settings": value.fields]), cache: "privacy.readDate", value: value, publishing: [])
        }
        if editor.kind == "gifts", case let .record(gifts)? = record["gifts"], let me = server["privacy.me"], let before = me.object("gift_settings") {
            let types = Dictionary(uniqueKeysWithValues: Self.giftTypes.map { ($1, gifts[$0]?.isTruthy != true) })
            var accepted: [String: Any] = types
            accepted["@type"] = "acceptedGiftTypes"
            let shows = record["showGiftButton"]?.isTruthy == true, old = before.object("accepted_gift_types")
            if shows != before.bool("show_gift_button") || types.contains(where: { old?.bool($0.key) != $0.value }) {
                let value: [String: Any] = ["@type": "giftSettings", "show_gift_button": shows, "accepted_gift_types": accepted]
                var fields = me.fields
                fields["gift_settings"] = value
                serverChange(TDObject("setGiftSettings", ["settings": value]), cache: "privacy.me", value: TDObject(fields), publishing: [])
            }
        }
    }

    // MARK: Exceptions

    func openExceptions(_ list: String, title: String? = nil) {
        guard let editor = privacyEditor else { return }
        editor.list = list
        let allow = ["groupInvitations", "voiceCalls", "voiceMessages", "forwards", "gifts"].contains(editor.kind), enable = list.hasSuffix("enable")
        let key = editor.kind == "savedMusic" ? "SavedMusic." + (enable ? "AlwaysShareWith.Title" : "NeverShareWith.Title")
            : (enable ? "Always" : "Never") + (allow ? "Allow" : "ShareWith")
        onPush?("settings.privacy.exceptions", title ?? "PrivacySettingsController." + key, [:])
    }

    func exceptionsData() -> Value {
        guard let editor = privacyEditor else { return .record(["ready": .bool(false), "items": .list([])]) }
        var items: [Value] = []
        if editor.hasExtra, let extra = editor.extra {
            items.append(.record(["id": .string(extra), "title": .string(extraTitle(extra)), "avatar": .string(Avatars.name(kind: extra == "bots" ? "bots" : "contacts", size: 30)),
                                  "participantCount": .null]))
        }
        for id in editor.ids {
            let chat = account.store.chats[id], user = account.store.users[id]
            items.append(.record([
                "id": .string(String(id)), "title": .string(chat?.title ?? user?.name ?? ""),
                "avatar": .string(chat.map { avatars.name(for: $0, size: 30) } ?? avatars.name(forUser: user, id: id, size: 30)),
                "participantCount": isGroup(id) ? memberCount(id).map(Value.int) ?? .null : .null,
            ]))
        }
        return .record(["ready": .bool(true), "items": .list(items)])
    }

    private func extraTitle(_ extra: String) -> String { strings(extra == "bots" ? "PrivacySettings.Gifts.EnableForBots" : "PrivacySettings.PremiumUsers") }

    private func exceptionsChanged() {
        publish(["privacyExceptions.list", "selectivePrivacy.state"])
        privacyEditor?.changed?()
    }

    private func addExceptions() {
        guard let editor = privacyEditor, let pickers else { return }
        var request = PeerPickerRequest(title: strings("PrivacySettings.PeerSelect.AddUserOrGroup"), source: .contactsAndChats, kinds: [.users, .bots, .groups], limit: 0)
        request.excluded = Set(editor.ids)
        if let extra = editor.extra, !editor.hasExtra {
            request.actions = [.init(title: extraTitle(extra)) { [weak self] in
                editor.hasExtra = true
                self?.exceptionsChanged()
            }]
        }
        Task { @MainActor in
            guard let ids = await pickers.pick(request), !ids.isEmpty else { return }
            editor.ids += ids.filter { !editor.ids.contains($0) }
            self.exceptionsChanged()
        }
    }

    // MARK: Messages

    private func openMessagesPrivacy() {
        guard server["privacy.newChats"] != nil else { return }
        privacyEditor = nil
        readRules("unpaid", Self.otherRules["unpaid"]!, ["messagesPrivacy.initial"])
        onPush?("settings.privacy.messages", "PrivacySettings.Messages", [:])
    }

    func messagesPrivacyData() -> Value {
        guard let settings = server["privacy.newChats"], let free = currentRules("unpaid") else { return .null }
        if privacyEditor?.kind != "messages" { privacyEditor = PrivacyEditor(kind: "messages", rules: ["main": free]) }
        let price = Int(settings.int("incoming_paid_message_star_count") ?? 0), options = account.store.options
        func number(_ key: String, _ fallback: Int) -> Value { .int((options[key] as? Int64).map { Int($0) } ?? fallback) }
        let mode = price > 0 ? "paid" : settings.bool("allow_new_chats_from_unknown_users") ? "everyone" : "contacts"
        return .record([
            "selection": .record(["mode": .string(mode), "price": .int(price), "nanos": .int(0)]), "premium": .bool(isPremium),
            "contactsWithoutPremium": .bool(options["can_set_new_chat_privacy_settings"] as? Bool ?? false),
            "paidAvailable": .bool(options["can_enable_paid_messages"] as? Bool ?? false), "maximum": number("paid_message_star_count_max", 10000),
            "commission": number("paid_message_earnings_per_mille", 850), "exceptionCounts": .list([.int(peopleCount(free.allowed))]),
        ])
    }

    private func saveMessagesPrivacy(_ selection: LoomRecord) {
        guard let editor = privacyEditor, editor.kind == "messages" else { return }
        privacyEditor = nil
        let mode = selection["mode"]?.asString ?? "everyone", price = mode == "paid" ? selection["price"]?.asInt ?? 0 : 0
        let value = TDObject("newChatPrivacySettings", ["allow_new_chats_from_unknown_users": mode != "contacts", "incoming_paid_message_star_count": price])
        let before = server["privacy.newChats"]
        if before?.bool("allow_new_chats_from_unknown_users") != (mode != "contacts") || before?.int("incoming_paid_message_star_count") ?? 0 != Int64(price) {
            serverChange(TDObject("setNewChatPrivacySettings", ["settings": value.fields]), cache: "privacy.newChats", value: value, publishing: ["privacySecurity.state"])
        }
        if editor.rules != editor.before { saveRules("unpaid", Self.otherRules["unpaid"]!, editor.rules["main"]!) }
    }

    // MARK: Blocked users

    func reloadBlocked() {
        let names = ["blockedPeers.state", "privacySecurity.state"]
        read("privacy.blocked", TDObject("getBlockedMessageSenders", ["block_list": ["@type": "blockListMain"], "offset": 0, "limit": 100]), inDemo: true, publishing: names)
    }

    private func loadMoreBlocked() {
        guard let now = server["privacy.blocked"], !loadsMoreBlocked else { return }
        let have = now.objects("senders")
        guard have.count < Int(now.int("total_count") ?? 0) else { return }
        loadsMoreBlocked = true
        account.client.send(TDObject("getBlockedMessageSenders", ["block_list": ["@type": "blockListMain"], "offset": have.count, "limit": 100])) { [weak self] result in
            guard let self else { return }
            self.loadsMoreBlocked = false
            let more = result.objects("senders")
            self.server["privacy.blocked"] = TDObject("messageSenders", ["total_count": more.isEmpty ? have.count : Int(now.int("total_count") ?? 0),
                                                                          "senders": (have + more).map(\.fields)])
            self.publish(["blockedPeers.state"])
        }
    }

    static func senderId(_ sender: TDObject) -> Int64 { sender.int("user_id") ?? sender.int("chat_id") ?? 0 }

    func blockedData() -> Value {
        guard let blocked = server["privacy.blocked"] else { return .record(["loading": .bool(true), "canLoadMore": .bool(false), "ids": .list([]), "removing": .list([])]) }
        let ids = blocked.objects("senders").map(Self.senderId)
        return .record([
            "loading": .bool(loadsMoreBlocked), "canLoadMore": .bool(ids.count < Int(blocked.int("total_count") ?? 0)),
            "ids": .list(ids.map { .string(String($0)) }), "removing": .list([]),
        ])
    }

    private func unblock(_ id: Int64) {
        guard let blocked = server["privacy.blocked"] else { return }
        let left = blocked.objects("senders").filter { Self.senderId($0) != id }
        let sender: [String: Any] = blocked.objects("senders").first { Self.senderId($0) == id }?.type != "messageSenderChat" ? ["@type": "messageSenderUser", "user_id": id] : ["@type": "messageSenderChat", "chat_id": id]
        serverChange(TDObject("setMessageSenderBlockList", ["sender_id": sender, "block_list": NSNull()]), cache: "privacy.blocked",
                     value: TDObject("messageSenders", ["total_count": max(0, Int(blocked.int("total_count") ?? 1) - 1), "senders": left.map(\.fields)]),
                     publishing: ["blockedPeers.state", "privacySecurity.state"])
    }

    // MARK: Auto-delete

    private func duration(_ seconds: Int) -> String {
        let day = 86400
        if seconds < 7 * day { return strings.plural("Timer.Days", max(1, seconds / day)) }
        if seconds < 30 * day { return strings.plural("Timer.Weeks", seconds / (7 * day)) }
        if seconds < 360 * day { return strings.plural("Timer.Months", seconds / (30 * day)) }
        return strings.plural("Timer.Years", max(1, seconds / (365 * day)))
    }

    private func setAutoDelete(_ seconds: Int) {
        let before = Int(server["privacy.autoDelete"]?.int("time") ?? 0)
        guard seconds != before, seconds % 86400 == 0 else { return }
        let set = { [weak self] in
            let value = TDObject("messageAutoDeleteTime", ["time": seconds])
            self?.serverChange(TDObject("setDefaultMessageAutoDeleteTime", ["message_auto_delete_time": value.fields]), cache: "privacy.autoDelete", value: value,
                               publishing: ["globalAutoremove.current", "privacySecurity.state"])
        }
        guard before == 0 else { set(); return }
        modals?.openAlert(title: strings("GlobalTimer.Confirm.Title"), text: strings("GlobalTimer.Confirm.Text").replacingOccurrences(of: "%1$@", with: duration(seconds)),
                          buttons: [.init("ok", strings("GlobalTimer.Confirm.Ok"), .accent), .init("cancel", strings("Alert.Cancel"))]) { button, _ in if button == "ok" { set() } }
    }

    /// "Apply this setting for your existing chats": the picked chats get the timer.
    private func applyAutoDelete() {
        let seconds = Int(server["privacy.autoDelete"]?.int("time") ?? 0)
        guard seconds > 0, let pickers else { return }
        let ok = strings("GlobalTimer.Select.Apply").replacingOccurrences(of: "%@", with: duration(seconds))
        Task { @MainActor in
            guard let ids = await pickers.pick(PeerPickerRequest(title: self.strings("GlobalTimer.Title"), ok: ok, source: .chats, kinds: [.users, .groups, .channels], limit: 0)) else { return }
            var failed = 0
            for id in ids {
                do { _ = try await self.account.client.request(TDObject("setChatMessageAutoDeleteTime", ["chat_id": id, "message_auto_delete_time": seconds])) } catch { failed += 1 }
            }
            if failed > 0 { self.onError?(self.strings("AlkuGram.AutoDelete.Failed").replacingOccurrences(of: "%d", with: String(failed))) }
        }
    }

    // MARK: Library

    func installPrivacyPages(_ libraries: LoomLibraries) {
        func text(_ args: [Value]) -> String { args.first.map { $0.isNull ? "" : $0.text } ?? "" }
        source(libraries, "selectivePrivacy.state") { [weak self] _ in self?.selectivePrivacyData() ?? .null }
        action(libraries, "selectivePrivacy.select") { _ in }
        action(libraries, "selectivePrivacy.exceptions") { [weak self] args in self?.openExceptions(text(args)) }
        action(libraries, "selectivePrivacy.photo") { [weak self] args in
            guard ["customize", "file"].contains(text(args)) else { return }
            self?.choosePhoto(text(args)) { self?.setPublicPhoto(TDObject("setProfilePhoto", ["is_public": true, "photo": $0.input()])) }
        }
        action(libraries, "selectivePrivacy.removePhoto") { [weak self] _ in
            guard let id = self?.server["privacy.me"]?.object("public_photo")?.int("id") else { return }
            self?.setPublicPhoto(TDObject("deleteProfilePhoto", ["profile_photo_id": String(id)]))
        }
        action(libraries, "selectivePrivacy.birthday") { [weak self] _ in
            self?.pickBirthday { date in
                self?.setBirthday(date) { status in
                    guard let self, let me = self.account.store.myId else { return }
                    if status != "saved" { self.onError?(self.strings("UnknownError")) }
                    self.read("privacy.me", TDObject("getUserFullInfo", ["user_id": me]), inDemo: true, publishing: ["selectivePrivacy.state"])
                }
            }
        }
        action(libraries, "selectivePrivacy.save") { [weak self] args in if case let .record(record)? = args.first { self?.savePrivacy(record) } }

        source(libraries, "privacyExceptions.list") { [weak self] _ in self?.exceptionsData() ?? .null }
        action(libraries, "privacyExceptions.add") { [weak self] _ in self?.addExceptions() }
        action(libraries, "privacyExceptions.remove") { [weak self] args in
            guard let editor = self?.privacyEditor else { return }
            if let id = Int64(text(args)) { editor.ids.removeAll { $0 == id } } else { editor.hasExtra = false }
            self?.exceptionsChanged()
        }
        action(libraries, "privacyExceptions.open") { [weak self] args in if let id = Int64(text(args)) { self?.onOpenProfile?(id) } }

        source(libraries, "messagesPrivacy.initial") { [weak self] _ in self?.messagesPrivacyData() ?? .null }
        libraries.implementAction("messagesPrivacy.openExceptions") { [weak self] args, call in
            if let self, let editor = self.privacyEditor {
                let event = text(args)
                editor.changed = { [weak self, weak editor] in
                    guard let self, let editor else { return }
                    call.send(event, [.list([.int(self.peopleCount(editor.ids))]), .bool(editor.rules != editor.before)])
                }
                self.openExceptions("enable", title: "PrivacySettingsController.RemoveFee")
            }
            call.reply()
        }
        libraries.implementAction("messagesPrivacy.editPrice") { [weak self] args, call in
            let event = text(args)
            self?.modals?.open("settings.privacy.messages.price", state: ["maximum": args[1], "commission": args[2]], libraries: ["text"]) { value in
                if let price = value?.asInt, price > 0 { call.send(event, [.int(price)]) }
            }
            call.reply()
        }
        action(libraries, "messagesPrivacy.save") { [weak self] args in if case let .record(record)? = args.first { self?.saveMessagesPrivacy(record) } }
        libraries.implement("messagesPrivacy.groupedStars") { args in .string(Strings.separated(args.first?.asInt ?? 0)) }
        libraries.implement("messagesPrivacy.usdAmount") { args in .string(String(format: "%.2f", args.first?.asDouble ?? 0)) }

        source(libraries, "blockedPeers.state", load: { [weak self] in self?.reloadBlocked() }) { [weak self] _ in self?.blockedData() ?? .null }
        action(libraries, "blockedPeers.loadMore") { [weak self] _ in self?.loadMoreBlocked() }
        action(libraries, "blockedPeers.open") { [weak self] args in if let id = Int64(text(args)) { self?.onOpenProfile?(id) } }
        action(libraries, "blockedPeers.unblock") { [weak self] args in if let id = Int64(text(args)) { self?.unblock(id) } }
        source(libraries, "peers.get") { [weak self] args in
            guard let self else { return .list([]) }
            return .list((args.first?.asList ?? []).compactMap { value in
                guard let id = Int64(value.text) else { return nil }
                let chat = self.account.store.chats[id], user = self.account.store.users[id]
                return .record(["id": .string(String(id)), "title": .string(user?.name ?? chat?.title ?? ""),
                                "avatar": .string(user == nil && chat != nil ? self.avatars.name(for: chat!, size: 32) : self.avatars.name(forUser: user, id: id, size: 32))])
            })
        }

        source(libraries, "globalAutoremove.current", load: { [weak self] in
            self?.read("privacy.autoDelete", TDObject("getDefaultMessageAutoDeleteTime"), inDemo: true, publishing: ["globalAutoremove.current"])
        }) { [weak self] _ in self?.server["privacy.autoDelete"].map { .record(["seconds": .int(Int($0.int("time") ?? 0))]) } ?? .null }
        action(libraries, "globalAutoremove.select") { [weak self] args in if let seconds = Int(text(args)) { self?.setAutoDelete(seconds) } }
        // A pick is sent at once, so closing Settings any other way than Back loses nothing.
        action(libraries, "globalAutoremove.commit") { _ in }
        action(libraries, "globalAutoremove.applyToExisting") { [weak self] _ in self?.applyAutoDelete() }
    }
}
