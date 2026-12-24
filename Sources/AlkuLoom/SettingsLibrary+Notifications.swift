import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// What the sound page (settings.notificationsound) edits.
enum SoundTarget: Equatable {
    case app
    case category(String)
    case reactions
    case chat(Int64, stories: Bool)
}

/// Notifications and Sounds (`notifications`): the account's settings for private chats, groups, channels, stories and
/// reactions, the chats with settings of their own, the saved sounds, and this device's switches (NotificationPolicy,
/// LauncherBadge and TonePlayer obey those).
extension SettingsLibrary {
    static let scopes: [(key: String, scope: String)] = [
        ("privateChats", "notificationSettingsScopePrivateChats"), ("groupChats", "notificationSettingsScopeGroupChats"),
        ("channels", "notificationSettingsScopeChannelChats"),
    ]
    static let notificationNames = ["notifications.preferences", "notifications.category", "notifications.reactions", "notifications.exception", "notifications.sounds"]
    static let forever: Int64 = 2_147_483_647

    func takeNotifications(_ update: TDObject) {
        switch update.type {
        case "updateScopeNotificationSettings":
            guard let key = Self.scopes.first(where: { $0.scope == update.object("scope")?.type })?.key else { return }
            server["notify." + key] = update.object("notification_settings")
        case "updateReactionNotificationSettings": server["notify.reactions"] = update.object("notification_settings")
        case "updateSavedNotificationSounds": readSounds()
        default: break
        }
        publish(Self.notificationNames)
    }

    // MARK: Reading

    private func readNotifications() {
        let names = Self.notificationNames
        for (key, scope) in Self.scopes {
            read("notify." + key, TDObject("getScopeNotificationSettings", ["scope": ["@type": scope]]), inDemo: true, publishing: names)
        }
        // TDLib tells these in an update only (Store keeps it).
        if server["notify.reactions"] == nil { server["notify.reactions"] = account.store.latest["updateReactionNotificationSettings"]?.object("notification_settings") }
        read("notify.exceptions", TDObject("getChatNotificationSettingsExceptions", ["scope": NSNull(), "compare_sound": true]), inDemo: true, publishing: names)
        read("notify.storyExceptions", TDObject("getStoryNotificationSettingsExceptions"), inDemo: true, publishing: names)
        readSounds()
    }

    private func readSounds() { read("notify.sounds", TDObject("getSavedNotificationSounds"), inDemo: true, publishing: Self.notificationNames) }

    /// The scope whose settings a category has: stories have the private chats' (as on the Mac).
    private func scope(_ category: String) -> TDObject? { server["notify." + (category == "stories" ? "privateChats" : category)] }

    private func localTone(_ key: String) -> String? { settings.string(key) }

    private func categoryTone(_ category: String) -> String {
        let id = NotificationTone.id(scope(category)?.int(category == "stories" ? "story_sound_id" : "sound_id") ?? -1)
        return id == "default" ? localTone(NotificationTone.key(category: category)) ?? id : id
    }

    private static func storyMute(_ scope: TDObject?) -> String {
        guard let scope else { return "default" }
        return scope.bool("use_default_mute_stories") ? "default" : scope.bool("mute_stories") ? "muted" : "unmuted"
    }

    var savedSounds: [TDObject] { server["notify.sounds"]?.objects("notification_sounds") ?? [] }

    private func cloudFile(_ sound: TDObject) -> Value {
        let name = sound.string("title") ?? "", id = Value.string("cloud.\(sound.int("id") ?? 0)"), voice = sound.string("data") == "voice"
        guard !name.isEmpty else { return .record(["id": id, "fileName": .null, "voice": .bool(voice), "isVoice": .bool(voice)]) }
        let stem = Value.string((name as NSString).deletingPathExtension)
        return .record(["id": id, "stem": stem, "fileStem": stem])
    }
    private func toneFile(_ tone: String) -> Value { savedSounds.first { "cloud.\($0.int("id") ?? 0)" == tone }.map(cloudFile) ?? .null }
    private var appTone: String { settings.string("notifications.tone") ?? "default" }

    /// A chat's own settings as the Mac's names.
    struct PeerNotifications {
        var mute = "default", previews = "default", hideSender = "default", storyMute = "default", tone = "default", storyTone = "default"
        var until: Int64?
        var messages: Bool { mute != "default" || previews != "default" || tone != "default" }
        var stories: Bool { storyMute != "default" || hideSender != "default" || storyTone != "default" }
    }

    func notifications(of chat: ChatSummary) -> PeerNotifications {
        var result = PeerNotifications()
        result.tone = NotificationTone.own(chat.raw, local: localTone)
        result.storyTone = NotificationTone.own(chat.raw, stories: true, local: localTone)
        guard let own = chat.raw.object("notification_settings") else { return result }
        func follows(_ key: String) -> Bool { own.fields[key] == nil || own.bool(key) }
        let seconds = own.int("mute_for") ?? 0
        if seconds > 0, own.fields["use_default_mute_for"] == nil || !own.bool("use_default_mute_for") {
            result.mute = "muted"
            result.until = seconds > 366 * 86_400 ? Self.forever : Int64(Date().timeIntervalSince1970) + seconds
        } else if !follows("use_default_mute_for") { result.mute = "unmuted" }
        if !follows("use_default_show_preview") { result.previews = own.bool("show_preview") ? "show" : "hide" }
        if !follows("use_default_mute_stories") { result.storyMute = own.bool("mute_stories") ? "muted" : "unmuted" }
        if !follows("use_default_show_story_poster") { result.hideSender = own.bool("show_story_poster") ? "show" : "hide" }
        return result
    }

    /// The chats with settings of their own in a category, by title.
    func notificationExceptions(_ category: String) -> [(chat: ChatSummary, own: PeerNotifications)] {
        let scope = Self.scopes.first { $0.key == category }?.scope
        return account.store.chats.values.compactMap { chat -> (ChatSummary, PeerNotifications)? in
            guard scope == nil || Store.notificationScope(chat.raw) == scope, chat.id != account.store.myId else { return nil }
            let own = notifications(of: chat)
            return (category == "stories" ? own.stories : own.messages) || keptExceptions.contains(chat.id) ? (chat, own) : nil
        }.sorted { $0.0.title.localizedCaseInsensitiveCompare($1.0.title) == .orderedAscending }
    }

    // MARK: Pages

    func notificationsData() -> Value {
        guard !loadsFromServer || server["notify.privateChats"] != nil else { return .record(["loaded": .bool(false)]) }
        let s = settings
        var prefs: [String: Value] = ["loaded": .bool(true), "authorization": .string(notificationAuthorization()), "accountCount": .int(accountCount()), "allAccounts": .bool(settings.bool("notifications.allAccounts"))]
        for (key, _) in Self.scopes { prefs[key + "Enabled"] = .bool((scope(key)?.int("mute_for") ?? 0) == 0) }
        prefs["storiesMute"] = .string(Self.storyMute(scope("stories")))
        prefs["reactionMessages"] = .string(reactionSource)
        prefs["exceptions"] = .list(account.store.chats.values.compactMap { chat in
            let own = notifications(of: chat)
            guard own.messages || own.stories, chat.id != account.store.myId else { return nil }
            let kind = Store.notificationScope(chat.raw) == "notificationSettingsScopeChannelChats" ? "broadcast" : Store.notificationScope(chat.raw) == "notificationSettingsScopeGroupChats" ? "supergroup" : "user"
            return .record(["kind": .string(kind), "mute": .string(own.mute), "sound": .string(own.tone), "storyMute": .string(own.storyMute), "storyHideSender": .string(own.hideSender)])
        })
        prefs["enabled"] = .bool(s.bool("notifications.enabled"))
        prefs["previews"] = .bool(s.bool("notifications.previews"))
        prefs["tone"] = .string(appTone)
        prefs["file"] = toneFile(appTone)
        prefs["attention"] = .bool(s.bool("notifications.attention"))
        prefs["showNotificationsOutOfFocus"] = .bool(!s.bool("notifications.inFocus"))
        prefs["inAppSounds"] = .bool(s.bool("notifications.inAppSounds"))
        prefs["badge"] = .bool(s.bool("notifications.badge"))
        prefs["unreadTags"] = .list((s.bool("notifications.groups") ? [Value.string("group")] : []) + (s.bool("notifications.channels") ? [.string("channel")] : []))
        prefs["unreadCountCategory"] = .string(s.bool("notifications.countMessages") ? "messages" : "chats")
        prefs["contactsJoined"] = .bool(!((account.store.options["disable_contact_registered_notifications"] as? Bool) ?? false))
        prefs["session"] = sessions.first { $0.bool("is_current") }.map {
            .record(["acceptsSecretChats": .bool($0.bool("can_accept_secret_chats")), "acceptsIncomingCalls": .bool($0.bool("can_accept_calls"))])
        } ?? .null
        return .record(LoomRecord(prefs))
    }

    private var reactionSource: String {
        switch server["notify.reactions"]?.object("message_reaction_source")?.type {
        case "reactionNotificationSourceNone": return "nobody"
        case "reactionNotificationSourceContacts": return "contacts"
        default: return "everyone"
        }
    }

    private func categoryData() -> Value {
        let category = notifyCategory, stories = category == "stories"
        guard let scope = scope(category) else { return .record(["ready": .bool(false)]) }
        let now = Int(Date().timeIntervalSince1970), tone = categoryTone(category)
        let formatter = DateFormatter()
        formatter.locale = TimeFormat.locale(language: strings.language)
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return .record([
            "ready": .bool(true), "loaded": .bool(server[stories ? "notify.storyExceptions" : "notify.exceptions"] != nil), "now": .int(now),
            "enabled": .bool((scope.int("mute_for") ?? 0) == 0), "storyMute": .string(Self.storyMute(scope)),
            "hideSender": .string(scope.fields["show_story_poster"] == nil || scope.bool("show_story_poster") ? "show" : "hide"),
            "displayPreviews": .bool(scope.bool("show_preview")), "tone": .string(tone), "appTone": .string(appTone), "defaultCloud": .string("cloud.default"),
            "file": toneFile(tone),
            "exceptions": .list(notificationExceptions(category).map { chat, own in
                let date = own.until.flatMap { $0 < Self.forever ? formatter.string(from: Date(timeIntervalSince1970: Double($0))) : nil }
                return .record(["id": .string(String(chat.id)), "title": .string(chat.title), "mute": .string(own.mute),
                                "muteUntil": .int(Int(own.until ?? 0)), "date": date.map(Value.string) ?? .null, "tone": .string(own.tone),
                                "previews": .string(own.previews), "hideSender": .string(own.hideSender), "storyMute": .string(own.storyMute)])
            }),
            "automatic": .list(stories ? topPeers.map { .record(["id": .string(String($0.id)), "title": .string($0.title)]) } : []),
        ])
    }

    /// The first five frequent chats: their stories notify by default.
    private var topPeers: [ChatSummary] {
        (server["notify.top"]?["chat_ids"] as? [Any] ?? []).compactMap { ($0 as? NSNumber).flatMap { account.store.chats[$0.int64Value] } }
    }

    private func reactionsData() -> Value {
        guard let reactions = server["notify.reactions"] else { return .record(["loaded": .bool(false), "messages": .string("nobody")]) }
        let tone = reactionTone
        return .record(["loaded": .bool(true), "messages": .string(reactionSource), "hideSender": .string(reactions.bool("show_preview") ? "show" : "hide"),
                        "sound": .string(tone), "appTone": .string(appTone), "defaultCloud": .string("cloud.default"), "file": toneFile(tone)])
    }
    private var reactionTone: String {
        let id = NotificationTone.id(server["notify.reactions"]?.int("sound_id") ?? -1)
        return id == "default" ? localTone(NotificationTone.key(category: "reactions")) ?? id : id
    }

    private func exceptionData() -> Value {
        guard let shown = notifyException, let chat = account.store.chats[shown.id] else { return .record(["ready": .bool(false)]) }
        let own = notifications(of: chat)
        let category = shown.stories ? "stories" : NotificationTone.categories[Store.notificationScope(chat.raw)] ?? "privateChats"
        let scope = scope(category)
        return .record([
            "ready": .bool(true), "now": .int(Int(Date().timeIntervalSince1970)), "mute": .string(own.mute), "muteUntil": .int(Int(own.until ?? 0)),
            "storyMute": .string(own.storyMute), "enabled": .bool((scope?.int("mute_for") ?? 0) == 0), "categoryStoryMute": .string(Self.storyMute(scope)),
            "displayPreviews": .string(own.previews), "hideSender": .string(own.hideSender), "categoryDisplayPreviews": .bool(scope?.bool("show_preview") ?? true),
            "categoryHideSender": .string(scope?.bool("show_story_poster") ?? true ? "show" : "hide"), "tone": .string(shown.stories ? own.storyTone : own.tone),
            "categoryTone": .string(categoryTone(category)), "defaultCloud": .string("cloud.default"), "appTone": .string(appTone), "maxSaved": .int(maxSounds),
            "cloud": server["notify.sounds"] == nil ? .null : .list(savedSounds.map(cloudFile)),
        ])
    }

    private var maxSounds: Int { Int(account.store.options["notification_sound_count_max"] as? Int64 ?? 100) }

    private func soundsData() -> Value {
        let tone: String
        switch soundTarget {
        case .app: tone = appTone
        case let .category(category): tone = categoryTone(category)
        case .reactions: tone = reactionTone
        case let .chat(id, stories): tone = account.store.chats[id].map { stories ? notifications(of: $0).storyTone : notifications(of: $0).tone } ?? "default"
        }
        return .record(["ready": .bool(true), "tone": .string(tone), "maxSavedCount": .int(maxSounds),
                        "cloud": server["notify.sounds"] == nil ? .null : .list(savedSounds.map(cloudFile))])
    }

    // MARK: Changes

    private func changeScope(_ category: String, _ change: (inout [String: Any]) -> Void) {
        let key = category == "stories" ? "privateChats" : category
        guard let scope = Self.scopes.first(where: { $0.key == key })?.scope, var fields = server["notify." + key]?.fields else { return }
        change(&fields)
        fields["@type"] = "scopeNotificationSettings"
        serverChange(TDObject("setScopeNotificationSettings", ["scope": ["@type": scope], "notification_settings": fields]), cache: "notify." + key,
                     value: TDObject(fields), publishing: Self.notificationNames)
    }

    private func changeReactions(_ change: (inout [String: Any]) -> Void) {
        guard var fields = server["notify.reactions"]?.fields else { return }
        change(&fields)
        fields["@type"] = "reactionNotificationSettings"
        serverChange(TDObject("setReactionNotificationSettings", ["notification_settings": fields]), cache: "notify.reactions", value: TDObject(fields), publishing: Self.notificationNames)
    }

    /// Changes a chat's settings: shown at once through the same update TDLib will send, taken back when it refuses.
    func changeChat(_ id: Int64, _ change: (inout [String: Any]) -> Void) {
        guard let chat = account.store.chats[id] else { return }
        let before = chat.raw.object("notification_settings")?.fields ?? ["@type": "chatNotificationSettings"]
        var fields = before
        fields["@type"] = "chatNotificationSettings"
        let muted = (fields["mute_for"] as? NSNumber)?.int64Value ?? 0 > 0
        for key in ["use_default_mute_for", "use_default_sound", "use_default_show_preview", "use_default_mute_stories", "use_default_story_sound",
                    "use_default_show_story_poster", "use_default_disable_pinned_message_notifications", "use_default_disable_mention_notifications"] where fields[key] == nil {
            fields[key] = !(key == "use_default_mute_for" && muted)
        }
        change(&fields)
        let tell = { [weak self] (settings: [String: Any]) in
            self?.account.client.onUpdate?(TDObject("updateChatNotificationSettings", ["chat_id": id, "notification_settings": settings]))
            self?.publish(Self.notificationNames)
        }
        serverChange(TDObject("setChatNotificationSettings", ["chat_id": id, "notification_settings": fields]), apply: { tell(fields) }, revert: { tell(before) })
    }

    private func setTone(_ tone: String, chat id: Int64, stories: Bool, in fields: inout [String: Any]) {
        settings.set(NotificationTone.key(chat: id, stories: stories), NotificationTone.isLocal(tone) ? tone : nil)
        let follows = tone == "default" || NotificationTone.isLocal(tone)
        fields[stories ? "use_default_story_sound" : "use_default_sound"] = follows
        fields[stories ? "story_sound_id" : "sound_id"] = follows ? "0" : String(NotificationTone.sound(tone))
    }

    private func setTone(_ tone: String) {
        play(tone)
        switch soundTarget {
        case .app:
            settings.set("notifications.tone", tone)
            publish(Self.notificationNames)
        case let .category(category):
            settings.set(NotificationTone.key(category: category), NotificationTone.isLocal(tone) ? tone : nil)
            changeScope(category) { $0[category == "stories" ? "story_sound_id" : "sound_id"] = String(NotificationTone.sound(tone)) }
        case .reactions:
            settings.set(NotificationTone.key(category: "reactions"), NotificationTone.isLocal(tone) ? tone : nil)
            changeReactions { $0["sound_id"] = String(NotificationTone.sound(tone)) }
        case let .chat(id, stories):
            changeChat(id) { setTone(tone, chat: id, stories: stories, in: &$0) }
        }
    }

    /// Plays a tone once; Default and None play nothing on the pages.
    func play(_ tone: String) {
        guard tone != "default", tone != "none" else { tones.stop(); return }
        playTone(tone)
    }

    /// Plays a tone, Default too (a notification's).
    public func playTone(_ tone: String) {
        tones.play(tone, client: account.client) { [weak self] id in
            if let known = self?.savedSounds.first(where: { $0.int("id") == id }) { return known.object("sound") }
            return try? await self?.account.client.request(TDObject("getSavedNotificationSound", ["notification_sound_id": String(id)])).object("sound")
        }
    }

    public func tonesPlayed(_ body: @escaping (String) -> Void) { tones.onPlay = body }

    public func playSent() { if settings.bool("notifications.inAppSounds") { tones.playSent() } }

    public func playConfetti() { if settings.bool("notifications.inAppSounds") { tones.playConfetti() } }

    private func removeExceptions(_ ids: [Int64], stories: Bool) {
        for id in ids {
            keptExceptions.remove(id)
            changeChat(id) { fields in
                setTone("default", chat: id, stories: stories, in: &fields)
                if stories {
                    fields["use_default_mute_stories"] = true
                    fields["use_default_show_story_poster"] = true
                } else {
                    fields["use_default_mute_for"] = true
                    fields["mute_for"] = 0
                    fields["use_default_show_preview"] = true
                }
            }
        }
    }

    private func editException(_ id: Int64, isNew: Bool = false, automatic: Bool = false) {
        guard let chat = account.store.chats[id] else { return }
        let stories = notifyCategory == "stories"
        notifyException = (id, stories, isNew)
        modals?.open("settings.notificationexception", title: chat.title, state: [
            "peer": .string(String(id)), "stories": .bool(stories), "isNew": .bool(isNew), "automatic": .bool(automatic),
        ], libraries: ["notifications"], implement: { [weak self] in self?.installNotifications($0) }) { [weak self] _ in
            self?.notifyException = nil
            self?.tones.stop()
        }
    }

    private func addException() {
        guard let pickers else { return }
        let category = notifyCategory
        let kinds: [String: PeerPickerRequest.Kinds] = ["privateChats": [.users, .bots], "groupChats": [.groups], "channels": [.channels], "stories": [.users, .channels]]
        var request = PeerPickerRequest(title: strings("NotificationSettings.Exceptions.Add"), kinds: kinds[category] ?? .all)
        request.excluded = Set(notificationExceptions(category).map(\.chat.id))
        Task { @MainActor in
            guard let peer = await pickers.pickOne(request), let id = await pickers.chat(for: peer) else { return }
            self.editException(id, isNew: true, automatic: self.topPeers.contains { $0.id == id })
        }
    }

    private func saveException(mute: String, previews: String, sound: String) {
        guard let (id, stories, _) = notifyException, mute + previews + sound != "" else { return }
        keptExceptions.insert(id)
        changeChat(id) { fields in
            if mute != "" {
                fields[stories ? "use_default_mute_stories" : "use_default_mute_for"] = false
                if stories { fields["mute_stories"] = mute == "off" } else { fields["mute_for"] = mute == "off" ? Self.forever : 0 }
            }
            if previews != "" {
                fields[stories ? "use_default_show_story_poster" : "use_default_show_preview"] = false
                fields[stories ? "show_story_poster" : "show_preview"] = previews == "on"
            }
            if sound != "" { setTone(sound, chat: id, stories: stories, in: &fields) }
        }
    }

    private func upload(_ done: @escaping (String) -> Void) {
        pickSound? { [weak self] path in
            guard let self, let path else { return }
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
            let most = self.account.store.options["notification_sound_size_max"] as? Int64 ?? 307_200
            guard size <= most else {
                self.modals?.info(text: self.strings("NotificationSound.Tones.SizeError", fallback: "The file should be less or equal to %@").replacingOccurrences(of: "%@", with: Self.size(most)))
                return
            }
            Task { @MainActor in
                do {
                    let sound = try await self.account.client.request(TDObject("addSavedNotificationSound", ["sound": ["@type": "inputFileLocal", "path": path]]))
                    self.server["notify.sounds"] = TDObject("notificationSounds", ["notification_sounds": [sound.fields] + self.savedSounds.map(\.fields)])
                    self.publish(Self.notificationNames)
                    done("cloud.\(sound.int("id") ?? 0)")
                } catch {
                    FileHandle.standardError.write(Data("alkugram: addSavedNotificationSound: \(error)\n".utf8))
                    self.onError?(self.strings("UnknownError", fallback: "An error occurred, please try again later."))
                }
            }
        }
    }

    private func resetNotifications() {
        serverChange(TDObject("resetAllNotificationSettings"), apply: {}, revert: {}) { [weak self] done in
            guard let self, done else { return }
            for key in self.settings.keys("notifications.tone.") { self.settings.set(key, nil) }
            self.keptExceptions = []
            self.readNotifications()
        }
    }

    // MARK: Library

    func installNotifications(_ libraries: LoomLibraries) {
        let names = Self.notificationNames
        source(libraries, "notifications.preferences", load: { [weak self] in
            self?.readNotifications()
            self?.reloadSessions()
        }) { [weak self] _ in self?.notificationsData() ?? .null }
        source(libraries, "notifications.category", load: { [weak self] in
            self?.readNotifications()
            if self?.notifyCategory == "stories" {
                self?.read("notify.top", TDObject("getTopChats", ["category": ["@type": "topChatCategoryUsers"], "limit": 5]), inDemo: true, publishing: names)
            }
        }) { [weak self] _ in self?.categoryData() ?? .null }
        source(libraries, "notifications.reactions", load: { [weak self] in self?.readNotifications() }) { [weak self] _ in self?.reactionsData() ?? .null }
        source(libraries, "notifications.exception", load: { [weak self] in self?.readSounds() }) { [weak self] _ in self?.exceptionData() ?? .null }
        source(libraries, "notifications.sounds", load: { [weak self] in self?.readSounds() }) { [weak self] _ in self?.soundsData() ?? .null }

        // This device's switches are kept locally; the others are the account's.
        let local = ["allAccounts", "enabled", "previews", "attention", "inFocus", "inAppSounds", "badge", "groups", "channels", "countMessages"]
        action(libraries, "notifications.toggle") { [weak self] args in
            guard let self, let key = args.first?.asString else { return }
            switch key {
            case _ where local.contains(key):
                self.settings.toggle("notifications." + key)
                self.publish(names)
            case "contactsJoined":
                let name = "disable_contact_registered_notifications", off = self.account.store.options[name] as? Bool ?? false
                let tell = { [weak self] (off: Bool) in
                    self?.account.client.onUpdate?(TDObject("updateOption", ["name": name, "value": ["@type": "optionValueBoolean", "value": off] as [String: Any]]))
                    self?.publish(names)
                }
                self.serverChange(TDObject("setOption", ["name": name, "value": ["@type": "optionValueBoolean", "value": !off] as [String: Any]]),
                                  apply: { tell(!off) }, revert: { tell(off) })
            case "secretChats", "calls":
                guard let session = self.sessions.first(where: { $0.bool("is_current") }), let id = session.int("id") else { return }
                let field = key == "calls" ? "can_accept_calls" : "can_accept_secret_chats", on = session.bool(field)
                let set = { [weak self] (on: Bool) in self?.updateSession(id) { $0[field] = on }; self?.publish(names) }
                self.serverChange(TDObject(key == "calls" ? "toggleSessionCanAcceptCalls" : "toggleSessionCanAcceptSecretChats", ["session_id": String(id), field: !on]),
                                  apply: { set(!on) }, revert: { set(on) })
            default: self.unbuilt("notifications.toggle(\(key))")
            }
        }
        func on(_ name: String, _ body: @escaping (SettingsLibrary, [Value]) -> Void) {
            action(libraries, "notifications." + name) { [weak self] args in if let self { body(self, args) } }
        }
        func pushSound(_ target: SoundTarget) {
            soundTarget = target
            onPush?("settings.notificationsound", "NotificationSound.Title", [:])
        }
        func id(_ args: [Value]) -> Int64 { Int64(args.first?.text ?? "") ?? 0 }
        on("tone") { _, _ in pushSound(.app) }
        on("categorySound") { me, _ in pushSound(.category(me.notifyCategory)) }
        on("reactionSound") { _, _ in pushSound(.reactions) }
        on("exceptionSound") { me, args in
            me.keptExceptions.insert(id(args))
            pushSound(.chat(id(args), stories: me.notifyCategory == "stories"))
        }
        on("openCategory") { me, args in me.openNotifyCategory(args.first?.text ?? "privateChats") }
        on("openReactions") { me, _ in me.openNotifyReactions() }
        on("resetAll") { me, _ in me.resetNotifications() }
        on("openSystemSettings") { me, _ in me.onNotificationSettings?() } // the row shows only when the system refuses notifications
        on("toggleCategory") { me, _ in
            me.changeScope(me.notifyCategory) { fields in
                if me.notifyCategory == "stories" {
                    let all = Self.storyMute(TDObject(fields)) == "unmuted"
                    fields["use_default_mute_stories"] = all
                    fields["mute_stories"] = false
                } else {
                    fields["mute_for"] = (fields["mute_for"] as? NSNumber)?.int64Value ?? 0 > 0 ? 0 : Self.forever
                }
            }
        }
        on("toggleImportant") { me, _ in
            me.changeScope("stories") { fields in
                let important = Self.storyMute(TDObject(fields)) == "default"
                fields["use_default_mute_stories"] = !important
                fields["mute_stories"] = important
            }
        }
        on("toggleCategoryPreviews") { me, _ in
            let key = me.notifyCategory == "stories" ? "show_story_poster" : "show_preview"
            me.changeScope(me.notifyCategory) { $0[key] = !((($0[key] as? NSNumber)?.boolValue) ?? true) }
        }
        on("setReactions") { me, args in
            let source = ["nobody": "None", "contacts": "Contacts"][args.first?.text ?? ""] ?? "All"
            me.changeReactions { $0["message_reaction_source"] = ["@type": "reactionNotificationSource" + source] }
        }
        on("toggleReactionSender") { me, _ in me.changeReactions { $0["show_preview"] = !((($0["show_preview"] as? NSNumber)?.boolValue) ?? true) } }

        on("addException") { me, _ in me.addException() }
        on("editException") { me, args in me.editException(id(args), automatic: args.count > 1 && args[1].isTruthy) }
        on("muteException") { me, args in
            let seconds = args.count > 1 ? args[1].asInt ?? 0 : 0
            me.changeChat(id(args)) { $0["use_default_mute_for"] = false; $0["mute_for"] = seconds }
        }
        on("muteExceptionUntil") { me, args in
            let seconds = (args.count > 1 ? args[1].asInt ?? 0 : 0) - Int(Date().timeIntervalSince1970)
            if seconds > 0 { me.changeChat(id(args)) { $0["use_default_mute_for"] = false; $0["mute_for"] = seconds } }
        }
        on("setExceptionStories") { me, args in
            me.keptExceptions.insert(id(args))
            me.changeChat(id(args)) { $0["use_default_mute_stories"] = false; $0["mute_stories"] = args.count > 1 && args[1].isTruthy }
        }
        on("setExceptionSender") { me, args in
            me.keptExceptions.insert(id(args))
            me.changeChat(id(args)) { $0["use_default_show_story_poster"] = false; $0["show_story_poster"] = !(args.count > 1 && args[1].isTruthy) }
        }
        on("setExceptionPreviews") { me, args in
            me.changeChat(id(args)) { $0["use_default_show_preview"] = false; $0["show_preview"] = args.count > 1 && args[1].isTruthy }
        }
        on("removeExceptions") { me, args in
            me.removeExceptions((args.first?.asList ?? []).compactMap { Int64($0.text) }, stories: me.notifyException?.stories ?? (me.notifyCategory == "stories"))
        }
        on("saveException") { me, args in me.saveException(mute: args.first?.text ?? "", previews: args.count > 1 ? args[1].text : "", sound: args.count > 2 ? args[2].text : "") }
        on("playTone") { me, args in me.play(args.first?.text ?? "") }
        on("setTone") { me, args in me.setTone(args.first?.text ?? "default") }
        libraries.implementAction("notifications.uploadTone") { [weak self] args, call in
            self?.upload { call.send(args.first?.text ?? "uploaded", [.string($0)]) }
            call.reply()
        }
        on("removeTone") { me, args in
            guard let sound = args.first?.text, sound.hasPrefix("cloud.") else { return }
            let left = me.savedSounds.filter { "cloud.\($0.int("id") ?? 0)" != sound }.map(\.fields)
            me.serverChange(TDObject("removeSavedNotificationSound", ["notification_sound_id": String(sound.dropFirst(6))]),
                            cache: "notify.sounds", value: TDObject("notificationSounds", ["notification_sounds": left]), publishing: names)
        }
    }

    func openNotifyCategory(_ category: String, focus: String = "") {
        notifyCategory = category
        keptExceptions = []
        onPush?("settings.notificationcategory", "NotificationSettings." + category.prefix(1).uppercased() + category.dropFirst(), ["stories": .bool(category == "stories"), "focus": .string(focus)])
    }
    func openNotifyReactions(focus: String = "") { onPush?("settings.reactionnotifications", "NotificationSettings.Reactions", ["focus": .string(focus)]) }
}
