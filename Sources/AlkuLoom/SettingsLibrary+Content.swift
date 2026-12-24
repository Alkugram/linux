import AlkuCore
import Foundation
import LoomCore
import TDClient

/// Data and Storage, Chat Folders, Stickers and Emoji.
extension SettingsLibrary {
    // MARK: dataStorage

    /// A media kind's automatic download as the Mac's AutoDownloadSettings rows read it.
    static func autoDownload(privateChats: Bool, groups: Bool, channels: Bool, size: Int64?) -> Value {
        .record(["privateChats": .bool(privateChats), "groups": .bool(groups), "channels": .bool(channels),
                 "size": .string(size.map { Self.size($0) } ?? "")])
    }

    func dataStorageData() -> Value {
        let fast = server["data.storage"]
        let storage = fast.map { Self.size(($0.int("files_size") ?? 0) + ($0.int("database_size") ?? 0) + ($0.int("log_size") ?? 0)) } ?? ""
        let entries = server["data.network"]?.objects("entries") ?? []
        let total = entries.reduce(Int64(0)) { $0 + ($1.int("sent_bytes") ?? 0) + ($1.int("received_bytes") ?? 0) }
        let network = total < 1 << 20 ? "" : Self.size(total)
        func rule(_ kind: AutoDownload.Kind) -> Value {
            let rule = AutoDownload.rule(kind, settings)
            return Self.autoDownload(privateChats: rule.privateChats, groups: rule.groups, channels: rule.channels, size: rule.size)
        }
        let proxy = (server["data.proxies"]?.objects("proxies") ?? []).first { $0.bool("is_enabled") }?.object("type")?.type
        let kind = proxy == "proxyTypeSocks5" ? "socks5" : proxy == "proxyTypeMtproto" ? "mtp" : proxy == "proxyTypeHttp" ? "web" : "disabled"
        let options = account.store.options
        return .record([
            "ready": .bool(true), "storage": .string(storage), "network": .string(network),
            "autoDownload": .bool(settings.bool("data.autoDownload")),
            "photo": rule(.photo), "video": rule(.video), "file": rule(.file),
            "resetEnabled": .bool(!AutoDownload.isDefault(settings)), "folder": .string(DownloadFolder.title),
            "autosave": .string(strings(settings.string(MediaAutosave.folderKey) == nil ? "PrivacyAndSecurity.Item.Off" : "PrivacyAndSecurity.Item.On")),
            "autoplayGifs": .bool(settings.bool("data.autoplayGifs")), "autoplayVideos": .bool(settings.bool("data.autoplayVideos")),
            "proxy": .string(kind),
            "canSensitive": .bool((options["can_ignore_sensitive_content_restrictions"] as? Bool) ?? false),
            "sensitive": .bool((options["ignore_sensitive_content_restrictions"] as? Bool) ?? false),
            "exportTitle": .string(onExport == nil ? "" : strings("ExportData.MenuRow")), "exportInfo": .string(strings("ExportData.MenuRowInfo")),
        ])
    }

    func installDataStorage(_ libraries: LoomLibraries) {
        let names = ["dataStorage.state"]
        source(libraries, "dataStorage.state", load: { [weak self] in
            guard let self else { return }
            self.read("data.storage", TDObject("getStorageStatisticsFast"), inDemo: true, publishing: names)
            self.read("data.network", TDObject("getNetworkStatistics", ["only_current": false]), inDemo: true, publishing: names)
            self.read("data.proxies", TDObject("getProxies"), publishing: names)
        }) { [weak self] _ in self?.dataStorageData() ?? .null }
        source(libraries, "dataStorage.speech") { _ in .record(["ready": .bool(true), "available": .bool(false), "rows": .list([])]) }
        for (name, key) in [("setAutoDownload", "data.autoDownload"), ("setAutoplayGifs", "data.autoplayGifs"), ("setAutoplayVideos", "data.autoplayVideos")] {
            action(libraries, "dataStorage." + name) { [weak self] args in
                self?.settings.set(key, args.first?.flag ?? false)
                self?.publish(names)
            }
        }
        action(libraries, "dataStorage.refreshUsage") { [weak self] _ in
            self?.read("data.storage", TDObject("getStorageStatisticsFast"), inDemo: true, publishing: names)
        }
        action(libraries, "dataStorage.open") { [weak self] args in
            guard let self else { return }
            switch args.first?.text ?? "" {
            case "storage": self.openStorage()
            case "network": self.onPush?("settings.network_usage", "NetworkUsage.NetworkUsage", [:])
            case "proxy": self.onPush?("proxy.list", "ProxySettings.Title", [:])
            case "autosave": self.onPush?("alkugram.autosave", "AlkuGram.Autosave.Title", [:])
            case "export": self.onExport?()
            case let page: self.unbuilt("dataStorage.open(\(page))")
            }
        }
        action(libraries, "dataStorage.openCategory") { [weak self] args in
            guard let self, let kind = AutoDownload.Kind(rawValue: args.first?.text ?? "") else { return }
            self.downloadKind = kind
            let titles: [AutoDownload.Kind: String] = [.photo: "Photo", .video: "Video", .file: "Files"]
            self.onPush?("settings.auto_download", "DataAndStorage.AutomaticDownload." + titles[kind]!, [:])
        }
        action(libraries, "dataStorage.reset") { [weak self] _ in
            guard let self else { return }
            AutoDownload.reset(self.settings)
            self.publish(names)
        }
        action(libraries, "dataStorage.selectFolder") { [weak self] _ in
            self?.pickFolder? { path in
                guard let path else { return }
                self?.settings.set("data.folder", path == MediaViewer.downloadsFolder ? nil : path)
                self?.publish(names)
            }
        }
        action(libraries, "dataStorage.setSensitive") { [weak self] args in
            guard let self else { return }
            let name = "ignore_sensitive_content_restrictions", on = args.first?.isTruthy ?? false
            let tell = { [weak self] (on: Bool) in
                self?.account.client.onUpdate?(TDObject("updateOption", ["name": name, "value": ["@type": "optionValueBoolean", "value": on] as [String: Any]]))
                self?.publish(names)
            }
            let change = { [weak self] in
                self?.serverChange(TDObject("setOption", ["name": name, "value": ["@type": "optionValueBoolean", "value": on] as [String: Any]]), apply: { tell(on) }, revert: { tell(!on) })
            }
            guard on, let modals = self.modals else { change(); return }
            Task { @MainActor in
                if await modals.confirm(title: self.strings("DataAndStorage.SensitiveContent.Confirm.Header"),
                                        text: self.strings("DataAndStorage.SensitiveContent.Confirm.Text"),
                                        ok: self.strings("DataAndStorage.SensitiveContent.Confirm.Ok"), destructive: false) { change() }
            }
        }
        action(libraries, "dataStorage.refreshSpeech") { _ in }
        for name in ["setSpeechAutoDetect", "setSpeechVoice", "setSpeechLanguage", "downloadSpeechModel", "deleteSpeechModels"] {
            action(libraries, "dataStorage." + name) { [weak self] args in self?.unbuilt("dataStorage.\(name)(\(args.first?.text ?? ""))") }
        }
    }

    // MARK: folders

    /// Whether the folders sit on the left (the host's `--folders` choice).
    public var foldersOnLeft: Bool {
        get { demoState["foldersOnLeft"] as? Bool ?? true }
        set { demoState["foldersOnLeft"] = newValue }
    }

    func foldersData() -> Value {
        let store = account.store
        let premium = store.myId.flatMap { store.users[$0]?.isPremium } ?? false
        let tags = folderService?.showsTags ?? false
        var rows: [Value] = []
        func row(id: String, all: Bool, title: String, asset: String, count: Int) -> Value {
            let folder = Int64(id) ?? -1, shared = !all && folderService?.isShared(folder) == true, color = tags && !all ? folderService?.color(folder) : nil
            let tag = color == nil && !shared ? "" : "folders:tag:\(color.map(String.init) ?? "none"):\(shared ? 1 : 0)"
            let (width, height) = FolderImages.tagSize(color: color != nil, shared: shared)
            return .record(["id": .string(id), "all": .bool(all), "title": .string(title), "spans": .list([.record(["text": .string(title)])]),
                     "icon": .string("icon.sidebar." + asset), "iconWidth": .int(20), "count": .int(count),
                     "tag": .string(tag), "tagWidth": .int(tag.isEmpty ? 0 : width), "tagHeight": .int(tag.isEmpty ? 0 : height), "shared": .bool(shared)])
        }
        for folder in store.folders {
            rows.append(row(id: String(folder.id), all: false, title: folder.title, asset: FolderSidebarLibrary.asset(folder.icon),
                            count: store.list(.folder(folder.id)).count))
        }
        // All Chats where it stands among the folders (main_chat_list_position), for Premium only.
        if premium { rows.insert(row(id: "-1", all: true, title: strings("ChatList.Filter.AllChats"), asset: "AllChats", count: 0), at: min(max(0, store.mainListPosition), rows.count)) }
        let limit = Int((store.options[premium ? "chat_folder_count_max_premium" : "chat_folder_count_max"] as? Int64) ?? (premium ? 30 : 10))
        return .record([
            "ready": .bool(true), "premium": .bool(premium), "limit": .int(limit),
            "maxLimit": .int(Int((store.options["chat_folder_count_max_premium"] as? Int64) ?? 30)),
            "sidebar": .bool(foldersOnLeft), "showTags": .bool(tags), "filters": .list(rows),
            "suggested": .list(recommendedFolders.enumerated().map { index, folder in
                .record(["index": .int(index), "title": .string(ChatFolderRules(folder.object("folder") ?? TDObject("chatFolder")).title), "text": .string(folder.string("description") ?? "")])
            }),
            "thumbTop": .string("icon.folders.visTop"), "thumbLeft": .string("icon.folders.visLeft"), "thumbWidth": .int(FolderImages.thumb.0), "thumbHeight": .int(FolderImages.thumb.1),
        ])
    }

    /// Telegram's suggestions, without those the user has added since.
    var recommendedFolders: [TDObject] { server["folders.recommended"]?.objects("chat_folders") ?? [] }

    private func readRecommended() { read("folders.recommended", TDObject("getRecommendedChatFolders"), inDemo: true, publishing: ["folders.list"]) }

    func installFolders(_ libraries: LoomLibraries) {
        source(libraries, "folders.list", load: { [weak self] in self?.readRecommended() }) { [weak self] _ in self?.foldersData() ?? .null }
        // The tabs' position is this device's (the host moves them live).
        action(libraries, "folders.setSidebar") { [weak self] args in
            guard let self, let left = args.first?.flag, left != self.foldersOnLeft else { return }
            self.foldersOnLeft = left
            self.onFoldersOnLeft?(left)
            self.publish(["folders.list"])
        }
        // The folders themselves (branch mac4-list): the editor, the chat picker, order and deletion go through the
        // host's ChatFolderService (TDLib on a real account, the invented folders in demo mode).
        action(libraries, "folders.open") { [weak self] args in
            if let id = args.first.flatMap({ Int64($0.text) }) { self?.onFolderEdit?(id) }
        }
        action(libraries, "folders.create") { [weak self] _ in self?.onFolderEdit?(nil) }
        action(libraries, "folders.addChats") { [weak self] args in
            if let id = args.first.flatMap({ Int64($0.text) }) { self?.onFolderAddChats?(id) }
        }
        action(libraries, "folders.remove") { [weak self] args in
            if let id = args.first.flatMap({ Int64($0.text) }) { self?.folderService?.delete(id) }
        }
        action(libraries, "folders.move") { [weak self] args in
            guard let self, let service = self.folderService, args.count == 2, let from = args[0].asDouble.map(Int.init), let to = args[1].asDouble.map(Int.init) else { return }
            let store = self.account.store
            let premium = store.myId.flatMap { store.users[$0]?.isPremium } ?? false
            // The page lists All Chats only for Premium; ChatFolderService.move counts it in every order.
            let shift = premium ? 0 : (store.mainListPosition <= 0 ? 1 : 0)
            service.move(from: from + shift, to: to + shift)
        }
        action(libraries, "folders.limitReached") { [weak self] _ in self?.folderSharing?.showLimit("folders") }
        action(libraries, "folders.addRecommended") { [weak self] args in
            guard let self, let service = self.folderService, let index = args.first?.asInt, self.recommendedFolders.indices.contains(index),
                  let folder = self.recommendedFolders[index].object("folder") else { return }
            guard self.account.store.folders.count < service.folderLimit else { self.folderSharing?.showLimit("folders"); return }
            Task { @MainActor in
                do {
                    _ = try await service.save(ChatFolderRules(folder), id: nil)
                    self.readRecommended()
                } catch { self.onError?((error as? TDError)?.message ?? "\(error)") }
            }
        }
        action(libraries, "folders.setTags") { [weak self] args in self?.folderService?.setTags(args.first?.flag ?? false) }
        action(libraries, "folders.tagsPremium") { [weak self] _ in self?.tagsNeedPremium() }
        action(libraries, "folders.share") { [weak self] args in
            guard let sharing = self?.folderSharing, let id = args.first.flatMap({ Int64($0.text) }) else { return }
            Task { @MainActor in await sharing.share(id) }
        }
        action(libraries, "folders.deleteShared") { [weak self] args in
            guard let sharing = self?.folderSharing, let id = args.first.flatMap({ Int64($0.text) }) else { return }
            Task { @MainActor in await sharing.remove(id) }
        }
    }

    /// The Mac's notice, a way to the Premium page.
    public func tagsNeedPremium() { modals?.toast(strings("ChatList.Folder.PremiumAlert"), link: strings("Alert.LearnMore")) { [weak self] in self?.onPremium() } }

    // MARK: archive (Archive Settings, from the archive's ⋯ menu)

    func archiveData() -> Value {
        var fields: [String: Value] = [:]
        if loadsFromServer {
            if let settings = server["archive.settings"] {
                fields["keepArchivedUnmuted"] = .bool(settings.bool("keep_unmuted_chats_archived"))
                fields["keepArchivedFolders"] = .bool(settings.bool("keep_chats_from_folders_archived"))
                fields["automaticallyArchiveAndMuteNonContacts"] = .bool(settings.bool("archive_and_mute_new_chats_from_unknown_users"))
            }
        } else {
            fields["keepArchivedUnmuted"] = .bool(demoState["archive.unmuted"] as? Bool ?? false)
            fields["keepArchivedFolders"] = .bool(demoState["archive.folders"] as? Bool ?? false)
            fields["automaticallyArchiveAndMuteNonContacts"] = .bool(demoState["archive.newChats"] as? Bool ?? false)
        }
        return .record(fields)
    }

    func installArchive(_ libraries: LoomLibraries) {
        let names = ["archive.settings"]
        source(libraries, "archive.settings", load: { [weak self] in
            self?.read("archive.settings", TDObject("getArchiveChatListSettings"), publishing: names)
        }) { [weak self] _ in self?.archiveData() ?? .null }
        source(libraries, "archive.newChatsAvailable") { [weak self] _ in
            guard let self, self.loadsFromServer else { return .bool(true) }
            return .bool((self.account.store.options["can_archive_and_mute_new_chats_from_unknown_users"] as? Bool) ?? false)
        }
        // setArchiveChatListSettings with the three switches as they are (one changed).
        action(libraries, "archive.set") { [weak self] args in
            guard let self, args.count == 2, let key = args[0].asString else { return }
            let on = args[1].flag ?? false
            guard self.loadsFromServer else {
                self.demoState["archive." + key] = on
                self.publish(names)
                return
            }
            var settings = self.server["archive.settings"]?.fields ?? ["@type": "archiveChatListSettings"]
            settings["@type"] = "archiveChatListSettings"
            switch key {
            case "unmuted": settings["keep_unmuted_chats_archived"] = on
            case "folders": settings["keep_chats_from_folders_archived"] = on
            case "newChats": settings["archive_and_mute_new_chats_from_unknown_users"] = on
            default: return
            }
            self.server["archive.settings"] = TDObject(settings)
            self.publish(names)
            Task { @MainActor in
                do { _ = try await self.account.client.request(TDObject("setArchiveChatListSettings", ["settings": settings])) } catch {
                    self.onError?(self.strings("UnknownError", fallback: "An error occurred, please try again later."))
                }
                self.server["archive.settings"] = nil
                self.read("archive.settings", TDObject("getArchiveChatListSettings"), publishing: names)
            }
        }
    }

    // MARK: installedStickers
}

/// The Devices page's icons: the Mac's `iconForSession` picks a device kind by the platform and the model.
enum SessionIcons {
    /// The colour behind a session's animation (coloredIconForSession).
    static func color(_ kind: String) -> Int {
        switch kind {
        case "chrome", "android": return 0x35C759
        case "firefox": return 0xFF9500
        case "linux": return 0x8E8E93
        default: return 0x0079FF
        }
    }

    static func kind(_ session: TDObject) -> String {
        let platform = (session.string("platform") ?? "").lowercased()
        let device = (session.string("device_model") ?? "").lowercased()
        let system = (session.string("system_version") ?? "").lowercased()
        let app = (session.string("application_name") ?? "").lowercased()
        if device.contains("chrome") || app.contains("chrome") { return "chrome" }
        if device.contains("safari") { return "safari" }
        if device.contains("firefox") { return "firefox" }
        if platform.contains("android") { return "android" }
        if (platform.contains("macos") || system.contains("macos")) && !device.contains("iphone") && !device.contains("ipad") { return "mac" }
        if device.contains("ipad") { return "ipad" }
        if platform.contains("ios") || device.contains("iphone") { return "iphone" }
        if platform.contains("ubuntu") || system.contains("ubuntu") { return "ubuntu" }
        if platform.contains("linux") || system.contains("linux") { return "linux" }
        if platform.contains("windows") || system.contains("windows") { return "windows" }
        return "ipad"
    }
}
