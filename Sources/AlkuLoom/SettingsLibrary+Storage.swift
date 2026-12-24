import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Data and Storage's own pages: Storage Usage (`storageUsageScreen`, `storageUsage`, `storageExceptions`), Network Usage
/// (`networkUsage`) and the automatic download rules (`autoDownload`).
extension SettingsLibrary {
    static let storageNames = ["storageUsageScreen.state", "storageUsage.chats", "alkuStorage.media", "storageExceptions.list", "dataStorage.state"]
    static let forever32 = 2_147_483_647

    /// The Mac's storage categories and the TDLib file types in them.
    static let storageTypes: [(id: String, types: [String])] = [
        ("photos", ["Photo", "SelfDestructingPhoto"]),
        ("videos", ["Video", "VideoNote", "Animation", "LivePhotoVideo", "SelfDestructingVideo", "SelfDestructingVideoNote", "SelfDestructingLivePhotoVideo"]),
        ("files", ["Document"]), ("music", ["Audio"]), ("stickers", ["Sticker"]), ("avatars", ["ProfilePhoto"]),
        ("stories", ["PhotoStory", "VideoStory"]),
        ("misc", ["VoiceNote", "SelfDestructingVoiceNote", "Thumbnail", "SecretThumbnail", "Secret", "Secure", "Wallpaper", "NotificationSound", "Unknown", "None"]),
    ]

    /// What the storage page shows and what is marked on it.
    struct StoragePage {
        var peer: Int64?
        var editing = false, cleared = false
        var picked: Set<Int64> = []
        var category = "privateChats"
        /// The tab under the page's figures: "peers", or one of StorageMedia's.
        var tab = "peers"
    }

    /// The tabs that have something, the Mac's `segments`; the chosen one, or the first.
    private var storageTabs: [String] {
        storagePage.cleared ? [] : (storagePage.peer == nil && !storageChats.isEmpty ? ["peers"] : []) + storageMedia.shownTabs
    }
    private var storageTab: String { storageTabs.contains(storagePage.tab) ? storagePage.tab : storageTabs.first ?? "" }

    func installStorageMedia(_ libraries: LoomLibraries) {
        let names = Self.storageNames
        storageMedia.onChange = { [weak self] in self?.publish(names) }
        storageMedia.isEditing = { [weak self] in self?.storagePage.editing ?? false }
        storageMedia.setEditing = { [weak self] in self?.storagePage.editing = $0 }
        storageMedia.onCleared = { [weak self] in self?.readStorage() }
        source(libraries, "alkuStorage.media", load: { [weak self] in if let self { self.storageMedia.load(self.storagePage.peer) } }) { [weak self] _ in
            guard let self else { return .null }
            let tabs = self.storageTabs, tab = self.storageTab
            return .record(["tabs": .list(tabs.map(Value.string)), "tab": .string(tab), "selected": .int(tabs.firstIndex(of: tab) ?? -1), "count": .int(self.storageMedia.items[tab]?.count ?? 0)])
        }
        action(libraries, "alkuStorage.openTab") { [weak self] args in
            guard let self, let index = args.first?.asInt, self.storageTabs.indices.contains(index) else { return }
            self.storagePage.tab = self.storageTabs[index]
            self.publish(names)
        }
    }

    // MARK: Rules

    func installAutoDownload(_ libraries: LoomLibraries) {
        let names = ["autoDownload.state", "dataStorage.state"]
        source(libraries, "autoDownload.state") { [weak self] _ in
            guard let self else { return .null }
            let kind = self.downloadKind, rule = AutoDownload.rule(kind, self.settings)
            return .record(["ready": .bool(true), "privateChats": .bool(rule.privateChats), "groupChats": .bool(rule.groups), "channels": .bool(rule.channels),
                            "isVideo": .bool(kind == .video), "preload": .bool(self.settings.bool("data.preloadVideos")),
                            "sizeLimits": .list(AutoDownload.sizes.map { .int(Int($0)) }), "fileSize": rule.size.map { .int(Int($0)) } ?? .null])
        }
        func change(_ name: String, _ body: @escaping (inout AutoDownload.Rule, Value) -> Void) {
            action(libraries, "autoDownload." + name) { [weak self] args in
                guard let self else { return }
                var rule = AutoDownload.rule(self.downloadKind, self.settings)
                body(&rule, args.first ?? .null)
                AutoDownload.set(self.downloadKind, rule, self.settings)
                self.publish(names)
            }
        }
        change("toggle") { rule, field in
            switch field.text {
            case "privateChats": rule.privateChats.toggle()
            case "groupChats": rule.groups.toggle()
            case "channels": rule.channels.toggle()
            default: break
            }
        }
        change("setSize") { rule, index in
            if let index = index.asInt, AutoDownload.sizes.indices.contains(index) { rule.size = AutoDownload.sizes[index] }
        }
        action(libraries, "autoDownload.setPreload") { [weak self] args in
            self?.settings.set("data.preloadVideos", args.first?.isTruthy ?? false)
            self?.publish(names)
        }
    }

    // MARK: Network

    func installNetworkUsage(_ libraries: LoomLibraries) {
        let names = ["networkUsage.stats", "dataStorage.state"]
        source(libraries, "networkUsage.stats", load: { [weak self] in
            self?.read("data.network", TDObject("getNetworkStatistics", ["only_current": false]), inDemo: true, publishing: names)
        }) { [weak self] _ in self?.networkData() ?? .null }
        action(libraries, "networkUsage.reset") { [weak self] _ in
            let now = Int64(Date().timeIntervalSince1970)
            self?.serverChange(TDObject("resetNetworkStatistics"), cache: "data.network", value: TDObject("networkStatistics", ["since_date": now, "entries": [Any]()]), publishing: names)
        }
    }

    func networkData() -> Value {
        guard let network = server["data.network"] else { return .record(["ready": .bool(false), "since": .string(""), "items": .list([])]) }
        var totals: [String: (Int64, Int64)] = [:]
        for entry in network.objects("entries") {
            let type = entry.object("file_type")?.type.replacingOccurrences(of: "fileType", with: "") ?? ""
            let id: String
            switch type {
            case "Photo", "SelfDestructingPhoto", "PhotoStory", "ProfilePhoto", "Thumbnail", "SecretThumbnail", "Wallpaper": id = "photos"
            case "Video", "VideoNote", "Animation", "VideoStory", "LivePhotoVideo", "SelfDestructingVideo", "SelfDestructingVideoNote", "SelfDestructingLivePhotoVideo": id = "videos"
            case "Audio", "VoiceNote", "SelfDestructingVoiceNote", "NotificationSound": id = "audio"
            case "", "None": id = "messages"
            default: id = "files"
            }
            let old = totals[id] ?? (0, 0)
            totals[id] = (old.0 + (entry.int("received_bytes") ?? 0), old.1 + (entry.int("sent_bytes") ?? 0))
        }
        let formatter = DateFormatter()
        formatter.locale = TimeFormat.locale(language: strings.language)
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let since = network.int("since_date") ?? 0
        return .record([
            "ready": .bool(true), "since": .string(since > 0 ? formatter.string(from: Date(timeIntervalSince1970: Double(since))) : ""),
            "items": .list(["messages", "photos", "videos", "audio", "files"].map { id in
                .record(["id": .string(id), "incoming": .int(Int(totals[id]?.0 ?? 0)), "outgoing": .int(Int(totals[id]?.1 ?? 0))])
            }),
        ])
    }

    // MARK: Storage

    private func readStorage() {
        read("storage", TDObject("getStorageStatistics", ["chat_limit": 200]), inDemo: true, publishing: Self.storageNames)
    }

    /// Cached bytes by category, of one chat or of everything.
    private func storageBytes(_ peer: Int64?) -> [String: Int64] {
        var result: [String: Int64] = [:]
        for chat in server["storage"]?.objects("by_chat") ?? [] where peer == nil || chat.int("chat_id") == peer {
            for entry in chat.objects("by_file_type") {
                let type = entry.object("file_type")?.type.replacingOccurrences(of: "fileType", with: "") ?? ""
                let id = Self.storageTypes.first { $0.types.contains(type) }?.id ?? "misc"
                result[id, default: 0] += entry.int("size") ?? 0
            }
        }
        return result
    }

    private var storageChats: [(chat: ChatSummary, bytes: Int64)] {
        (server["storage"]?.objects("by_chat") ?? []).compactMap { entry in
            guard let id = entry.int("chat_id"), id != 0, let size = entry.int("size"), size > 0, let chat = account.store.chats[id] else { return nil }
            return (chat, size)
        }.sorted { $0.bytes > $1.bytes }
    }

    /// Powers of 1000 with one decimal when it isn't whole.
    static func storageSize(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(max(0, bytes)), unit = 0
        while value >= 1000, unit < units.count - 1 { value /= 1000; unit += 1 }
        let tenths = (value * 10).rounded() / 10
        return (tenths == tenths.rounded() ? String(format: "%.0f", tenths) : String(format: "%.1f", tenths)) + " " + units[unit]
    }

    func keepSeconds(_ category: String) -> Int { settings.number("storage.keep." + category).map { Int($0) } ?? Self.forever32 }
    /// The chats with a period of their own, newest first.
    var keepExceptions: [(id: Int64, seconds: Int)] {
        (settings.value("storage.exceptions") as? [[NSNumber]] ?? []).compactMap { $0.count == 2 ? ($0[0].int64Value, $0[1].intValue) : nil }
    }
    private func setKeepExceptions(_ list: [(id: Int64, seconds: Int)]) {
        settings.set("storage.exceptions", list.isEmpty ? nil : list.map { [NSNumber(value: $0.id), NSNumber(value: $0.seconds)] })
        publish(Self.storageNames)
    }
    static func storageCategory(_ chat: ChatSummary) -> String {
        ["notificationSettingsScopeGroupChats": "groups", "notificationSettingsScopeChannelChats": "channels"][Store.notificationScope(chat.raw)] ?? "privateChats"
    }

    private func storageData() -> Value {
        let page = storagePage, stats = server["storage"]
        let bytes = storageBytes(page.peer), total = bytes.values.reduce(0, +), all = storageBytes(nil).values.reduce(0, +)
        let device = (try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())[.systemSize] as? NSNumber)?.intValue ?? 0
        var exceptions = ["privateChats": 0, "groups": 0, "channels": 0, "stories": 0]
        for (id, _) in keepExceptions { if let chat = account.store.chats[id] { exceptions[Self.storageCategory(chat)]! += 1 } }
        let chat = page.peer.flatMap { account.store.chats[$0] }
        let picked = storageChats.filter { page.picked.contains($0.chat.id) }
        return .record([
            "ready": .bool(stats != nil), "headerAppearance": .int(0), "peer": .string(page.peer.map(String.init) ?? ""),
            "avatar": .string(chat.map { "peer:\($0.id)" } ?? ""), "title": .string(chat?.title ?? ""), "cleared": .bool(page.cleared),
            "hasStats": .bool(total > 0), "total": .int(Int(total)), "allTotal": .int(Int(all)), "device": .int(device),
            "categories": .list(Self.storageTypes.compactMap { type in bytes[type.id].flatMap { $0 > 0 ? .record(["id": .string(type.id), "bytes": .int(Int($0))]) : nil } }),
            "limit": .int(settings.number("storage.limit").map { Int($0) } ?? Self.forever32),
            "keep": .record(LoomRecord(Dictionary(uniqueKeysWithValues: ["privateChats", "groups", "channels", "stories"].map { ($0, Value.int(keepSeconds($0))) }))),
            "exceptions": .record(LoomRecord(exceptions.mapValues { .int($0) })),
            "segments": .bool(!storageTabs.isEmpty), "editing": .bool(page.editing), "selecting": .bool(page.editing && !(picked.isEmpty && storageMedia.picked.isEmpty)),
            "selectedBytes": .int(Int(picked.reduce(0) { $0 + $1.bytes } + storageMedia.pickedBytes)), "hasMessages": .bool(!storageTabs.isEmpty), "hasPeers": .bool(!storageChats.isEmpty),
        ])
    }

    /// optimizeStorage with everything it may delete spelled out; the page's reads follow.
    private func clearStorage(types: [String], chats: [Int64], done: @escaping () -> Void = {}) {
        let request = TDObject("optimizeStorage", [
            "size": 0, "ttl": 0, "count": 0, "immunity_delay": 0, "file_types": types.map { ["@type": "fileType" + $0] }, "chat_ids": chats,
            "exclude_chat_ids": [Int64](), "return_deleted_file_statistics": false, "chat_limit": 200,
        ])
        serverChange(request, apply: {}, revert: {}) { [weak self] sent in
            guard let self else { return }
            self.readStorage()
            self.read("data.storage", TDObject("getStorageStatisticsFast"), inDemo: true, publishing: Self.storageNames)
            if sent { done() }
        }
    }

    /// A chat's page was left: the page under it is the whole storage's again.
    public func storageClosed() {
        guard let page = storagePagesUnder.popLast() else { return }
        storagePage = page
        storageMedia.load(page.peer)
        storageMedia.publish()
    }

    func openStorage(_ peer: Int64? = nil) {
        if peer == nil { storagePagesUnder = [] } else { storagePagesUnder.append(storagePage) }
        storagePage = StoragePage(peer: peer)
        onPush?("storage.usage", "Telegram.StorageUsageController", [:])
    }

    func installStorageUsage(_ libraries: LoomLibraries) {
        let names = Self.storageNames
        source(libraries, "storageUsageScreen.state", load: { [weak self] in self?.readStorage() }) { [weak self] _ in self?.storageData() ?? .null }
        libraries.implement("storageUsageScreen.size") { .string(Self.storageSize($0.first?.asDouble.map { Int64($0) } ?? 0)) }
        func width(_ text: String) -> Double { Double(ChatPaneLibrary.width(text.replacingOccurrences(of: "**", with: ""), LoomShapedFont.systemFont(ofSize: 12, weight: .medium))) }
        libraries.implement("storageUsageScreen.textWidth") { args in
            .double(min(width(args.first?.text ?? ""), args.count > 1 ? args[1].asDouble ?? .infinity : .infinity))
        }
        libraries.implement("storageUsageScreen.headerText") { args in
            let text = args.count > 1 ? args[1].text : "", most = args.count > 2 ? args[2].asDouble ?? .infinity : .infinity
            let spans = text.components(separatedBy: "**").enumerated().filter { !$1.isEmpty }.map { index, part -> Value in
                index % 2 == 1 ? .record(["text": .string(part), "weight": .string("medium")]) : .record(["text": .string(part)])
            }
            return .record(["title": .list([.record(["text": .string(args.first?.text ?? "")])]), "subtitle": .list(spans),
                            "spokenSubtitle": .string(text.replacingOccurrences(of: "**", with: "")), "subtitleWidth": .double(min(width(text), most))])
        }
        action(libraries, "storageUsageScreen.setEditing") { [weak self] args in
            self?.storagePage.editing = args.first?.isTruthy ?? false
            self?.storagePage.picked = []
            self?.storageMedia.picked = []
            self?.storageMedia.publish()
        }
        libraries.implementAction("storageUsageScreen.clearAll") { [weak self] args, call in
            defer { call.reply() }
            guard let self else { return }
            let ids = (args.first?.asList ?? []).map(\.text), all = args.count > 1 && args[1].isTruthy
            let types = Self.storageTypes.filter { ids.contains($0.id) }.flatMap(\.types)
            guard !types.isEmpty else { return }
            self.clearStorage(types: types, chats: self.storagePage.peer.map { [$0] } ?? []) {
                self.storagePage.cleared = all
                self.storagePage.editing = false
                self.storageMedia.forget()
                if !all { self.storageMedia.load(self.storagePage.peer) }
                self.publish(names)
                call.send("refreshed", [.bool(all)])
            }
        }
        action(libraries, "storageUsageScreen.clearSelected") { [weak self] _ in
            guard let self else { return }
            let chats = self.storagePage.picked.sorted()
            self.storageMedia.clear(self.storageMedia.picked)
            guard !chats.isEmpty else { self.storagePage.editing = false; self.storageMedia.publish(); return }
            self.storagePage.picked = []
            self.storagePage.editing = false
            self.clearStorage(types: Self.storageTypes.flatMap(\.types), chats: chats)
            self.storageMedia.publish()
        }
        action(libraries, "storageUsageScreen.scrollTop") { [weak self] _ in self?.onScrollTop?() }
        action(libraries, "storageUsageScreen.limit") { [weak self] args in
            let limit = args.first?.asInt ?? Self.forever32
            self?.settings.set("storage.limit", limit == Self.forever32 ? nil : limit)
            self?.enforceStorage()
            self?.publish(names)
        }
        action(libraries, "storageUsageScreen.keepMedia") { [weak self] args in
            guard args.count > 1, let seconds = args[1].asInt else { return }
            self?.settings.set("storage.keep." + args[0].text, seconds == Self.forever32 ? nil : seconds)
            self?.enforceStorage()
            self?.publish(names)
        }
        action(libraries, "storageUsageScreen.exceptions") { [weak self] args in
            let category = args.first?.text ?? "privateChats"
            self?.storagePage.category = category
            let titles = ["privateChats": "Private", "groups": "Group", "channels": "Channel", "stories": "Stories"]
            self?.onPush?("storage.exceptions", "StorageExceptions.Title." + (titles[category] ?? ""), ["category": .string(category)])
        }

        source(libraries, "storageUsage.chats") { [weak self] _ in
            guard let self else { return .null }
            return .record(["ready": .bool(self.server["storage"] != nil), "editing": .bool(self.storagePage.editing), "peers": .list(self.storageChats.map { chat, bytes in
                .record(["id": .string(String(chat.id)), "title": chat.id == self.account.store.myId ? .null : .string(chat.title), "avatar": .string("peer:\(chat.id)"),
                         "size": .string(Self.storageSize(bytes)), "bytes": .int(Int(bytes)), "picked": .bool(self.storagePage.picked.contains(chat.id))])
            })])
        }
        func chat(_ args: [Value]) -> Int64? { args.first.flatMap { Int64($0.text) } }
        action(libraries, "storageUsage.toggle") { [weak self] args in
            guard let self, let id = chat(args) else { return }
            self.storagePage.editing = true
            self.storagePage.picked.formSymmetricDifference([id])
            self.publish(names)
        }
        action(libraries, "storageUsage.open") { [weak self] args in
            if let id = chat(args) { self?.openStorage(id) }
        }
        action(libraries, "storageUsage.clear") { [weak self] args in
            if let id = chat(args) { self?.clearStorage(types: Self.storageTypes.flatMap(\.types), chats: [id]) }
        }

        source(libraries, "storageExceptions.list") { [weak self] _ in
            guard let self else { return .null }
            let kinds = ["privateChats": "user", "groups": "group", "channels": "channel"]
            return .record(["ready": .bool(true), "items": .list(self.keepExceptions.compactMap { id, seconds in
                guard let chat = self.account.store.chats[id] else { return nil }
                return .record(["id": .string(String(id)), "title": .string(chat.title), "avatar": .string("peer:\(id)"),
                                "kind": .string(kinds[Self.storageCategory(chat)] ?? ""), "timeout": .int(seconds)])
            })])
        }
        action(libraries, "storageExceptions.setTimeout") { [weak self] args in
            guard let self, let id = chat(args), args.count > 1, let seconds = args[1].asInt else { return }
            self.setKeepExceptions(self.keepExceptions.map { $0.id == id ? (id, seconds) : $0 })
            self.enforceStorage()
        }
        action(libraries, "storageExceptions.remove") { [weak self] args in
            guard let self else { return }
            let ids = Set((args.first?.asList ?? []).compactMap { Int64($0.text) })
            self.setKeepExceptions(self.keepExceptions.filter { !ids.contains($0.id) })
            self.enforceStorage()
        }
        action(libraries, "storageExceptions.add") { [weak self] _ in
            guard let self, let pickers = self.pickers else { return }
            let kinds: [String: PeerPickerRequest.Kinds] = ["privateChats": [.users, .bots], "groups": [.groups], "channels": [.channels]]
            var request = PeerPickerRequest(title: self.strings("StorageUsage.KeepMedia.Exceptions.Add", fallback: self.strings("NotificationSettings.Exceptions.Add")), kinds: kinds[self.storagePage.category] ?? .all)
            request.excluded = Set(self.keepExceptions.map(\.id))
            Task { @MainActor in
                guard let peer = await pickers.pickOne(request), let id = await pickers.chat(for: peer) else { return }
                self.setKeepExceptions([(id, Self.forever32)] + self.keepExceptions.filter { $0.id != id })
            }
        }
    }

    // MARK: Keeping to the limits

    /// Deletes cached media older than Keep Media allows and over Maximum Cache Size (the Mac's CacheStorageEnforcement).
    /// Nothing is sent while both are at their defaults, forever and no limit. Run at start, hourly and after a change.
    public func enforceStorage() {
        guard enforcesStorage else { return }
        let media = ["Photo", "Video", "VideoNote", "Animation", "Document", "Audio", "VoiceNote"]
        func trim(size: Int64 = .max, ttl: Int = Self.forever32, types: [String], chats: [Int64] = [], excluded: [Int64] = []) {
            account.client.send(TDObject("optimizeStorage", [
                "size": size, "ttl": ttl, "count": Self.forever32, "immunity_delay": 3600, "file_types": types.map { ["@type": "fileType" + $0] },
                "chat_ids": chats, "exclude_chat_ids": excluded, "return_deleted_file_statistics": true, "chat_limit": 0,
            ]))
        }
        let exceptions = keepExceptions
        var byPeriod: [Int: [Int64]] = [:]
        for (id, seconds) in exceptions where seconds != Self.forever32 { byPeriod[seconds, default: []].append(id) }
        for category in ["privateChats", "groups", "channels"] {
            let seconds = keepSeconds(category)
            guard seconds != Self.forever32 else { continue }
            byPeriod[seconds, default: []] += account.store.chats.values.filter { chat in
                Self.storageCategory(chat) == category && !exceptions.contains { $0.id == chat.id }
            }.map(\.id).sorted()
        }
        for (seconds, chats) in byPeriod.sorted(by: { $0.key < $1.key }) where !chats.isEmpty { trim(ttl: seconds, types: media, chats: chats) }
        if keepSeconds("stories") != Self.forever32 { trim(ttl: keepSeconds("stories"), types: ["PhotoStory", "VideoStory"]) }
        if let limit = settings.number("storage.limit") { trim(size: Int64(limit) * 1_000_000_000, types: media + ["PhotoStory", "VideoStory", "Sticker", "Thumbnail"]) }
    }
}
