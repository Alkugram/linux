import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient

/// "Export Telegram Data", as the Mac's FullExportRun: the account, contacts, the story archive, sessions, saved GIFs and
/// favourite stickers, and the history of the chats of the kinds chosen (each with ChatExport), as web pages
/// (export_results.html), as result.json, or both. Only reads. TDLib has no takeout sessions, so Telegram may ask a long
/// export to wait; it then does.
@MainActor
public final class AccountExport {
    public struct Sections: OptionSet {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let personal = Sections(rawValue: 1), contacts = Sections(rawValue: 2), sessions = Sections(rawValue: 4), personalChats = Sections(rawValue: 8)
        public static let botChats = Sections(rawValue: 16), privateGroups = Sections(rawValue: 32), privateChannels = Sections(rawValue: 64)
        public static let publicGroups = Sections(rawValue: 128), publicChannels = Sections(rawValue: 256), stories = Sections(rawValue: 512), other = Sections(rawValue: 1024)
        public static let standard: Sections = [.personal, .contacts, .stories, .personalChats, .privateGroups]
        /// By the ids of export.account.loom's rows.
        static let ids: [String: Sections] = [
            "personal": .personal, "contacts": .contacts, "stories": .stories, "personal_chats": .personalChats, "bot_chats": .botChats, "private_groups": .privateGroups,
            "private_channels": .privateChannels, "public_groups": .publicGroups, "public_channels": .publicChannels, "sessions": .sessions, "other": .other,
        ]
    }
    public enum Format: Int { case html, json, both }

    public struct Settings {
        public var sections: Sections
        public var chats: ChatExport.Settings
        public var format: Format
        /// Given: the export becomes one encrypted zip (EncryptedArchive).
        public var password: ExportPassword?
        public init(sections: Sections = .standard, chats: ChatExport.Settings, format: Format = .html) { self.sections = sections; self.chats = chats; self.format = format }
    }

    public struct Progress: Equatable {
        public var stage = ""
        public var chatIndex = 0, chatCount = 0
        public var chatId: Int64?
        public var processed = 0, total = 0
        public var file: String?
        public var fraction = 0.0
    }
    public struct Failure: Equatable { public var chatId: Int64, reason: String }
    public enum Update: Equatable { case preparing, progress(Progress), encrypting(Double), completed(URL), failed(String) }

    public let settings: Settings
    public private(set) var update = Update.preparing { didSet { for body in observers.values { body() } } }
    public private(set) var failed: [Failure] = []
    public private(set) var isCancelled = false
    public private(set) var folder: URL?
    public var onEnd: (() -> Void)?
    /// As ChatExport's.
    public var patience: TimeInterval = 180

    private let account: Account
    private let palette: Palette?
    private var observers: [Int: () -> Void] = [:]
    private var nextObserver = 0
    private var current: ChatExport?
    private var progress = Progress() { didSet { if progress != oldValue { update = .progress(progress) } } }
    private var pages: ExportOverviewWriter?
    private var json: ExportJsonWriter?
    private var menu: [ExportMenuItem] = []
    private var encrypted: EncryptedExport?
    /// Where the plain files are written: the folder chosen, or a private one that goes when the encrypted zip is made.
    private var place: String { encrypted?.staging.path ?? settings.chats.folder }

    public init(account: Account, settings: Settings, palette: Palette? = nil) {
        self.account = account
        self.settings = settings
        self.palette = palette
    }

    public func observe(_ body: @escaping () -> Void) -> () -> Void {
        nextObserver += 1
        let id = nextObserver
        observers[id] = body
        body()
        return { [weak self] in self?.observers[id] = nil }
    }

    public func start() { Task { @MainActor in await run() } }

    public func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        current?.cancel()
        encrypted?.cancel()
        if let downloading { account.files.cancel(downloading) }
    }

    // MARK: The run

    private struct Stopped: Error {}
    private func check() throws { if isCancelled { throw Stopped() } }
    private func ask(_ type: String, _ fields: [String: Any] = [:]) async throws -> TDObject {
        try check()
        let answer = try await ChatExport.ask(account, TDObject(type, fields)) { isCancelled }
        try check()
        return answer
    }
    /// One part of the account may be missing without the rest going with it.
    private func attempt(_ type: String, _ fields: [String: Any] = [:]) async throws -> TDObject? {
        do { return try await ask(type, fields) } catch is TDError { return nil }
    }

    func run() async {
        do {
            if let password = settings.password { encrypted = try EncryptedExport(password, account: account.config.directory, destination: settings.chats.folder) }
            var result = try await export()
            if let encrypted, let folder {
                update = .encrypting(0)
                result = try await encrypted.pack(folder) { [weak self] in if case .encrypting = self?.update { self?.update = .encrypting($0) } }
                self.folder = nil
            }
            update = .completed(result)
        } catch {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            folder = nil
            if !isCancelled { update = .failed(EncryptedExport.words(error) ?? (error as? TDError)?.message ?? error.localizedDescription) }
        }
        encrypted?.end()
        encrypted = nil
        settings.password?.wipe()
        onEnd?()
    }

    private func export() async throws -> URL {
        let folder = Self.destination(in: place)
        // The user's whole account: nobody else on the computer reads it.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        self.folder = folder
        if settings.format != .json { pages = ExportOverviewWriter(baseURL: folder, themeColors: palette.map(ChatExport.colors)) }
        if settings.format != .html { json = ExportJsonWriter(baseURL: folder) }
        try pages?.writeAssets()
        try json?.begin(about: "Machine-readable JSON export of your Telegram data.")
        progress.stage = Strings.shared("ExportData.Preparing", fallback: "Preparing…")
        let chats = try await gatherChats()
        progress.chatCount = chats.count
        if settings.sections.contains(.personal) { try await personal() }
        if settings.sections.contains(.contacts) { try await contacts() }
        if settings.sections.contains(.stories) { try await stories() }
        if settings.sections.contains(.sessions) { try await sessions() }
        if settings.sections.contains(.other) { try await other() }
        let written = try await export(chats, in: folder)
        if !written.isEmpty, let pages {
            pages.writeChatsPane(fileName: "chats.html", title: "Chats", chats: written)
            let item = ExportMenuItem(title: "Chats", counter: "\(written.count)", href: "chats.html")
            menu.insert(item, at: menu.first?.href == "personal_information.html" ? 1 : 0)
        }
        if let pages {
            let me = account.store.myId ?? 0, name = account.store.users[me]?.name ?? ""
            let picture = await save(account.store.users[me]?.raw.object("profile_photo")?.object("small"), "photos", "account_avatar.jpg")
            pages.writeIndex(fileName: "export_results.html", title: "Telegram Data Export", accountName: name, accountAvatarSrc: picture, accountColorIndex: ChatExport.color(me),
                             accountInitials: Avatars.initials(name), menu: menu, chatsHeader: nil, chats: [])
        }
        json?.finish()
        try check()
        if let error = json?.writeError { throw error }
        return folder.appendingPathComponent(pages != nil ? "export_results.html" : "result.json")
    }

    static func destination(in folder: String) -> URL {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let root = URL(fileURLWithPath: folder, isDirectory: true), base = "Telegram_Export_" + day.string(from: Date())
        var url = root.appendingPathComponent(base, isDirectory: true), index = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = root.appendingPathComponent("\(base)_\(index)", isDirectory: true)
            index += 1
        }
        return url
    }

    private func stage(_ name: String) throws {
        try check()
        progress.stage = name
        progress.processed = 0
        progress.total = 0
    }

    // MARK: Chats

    struct Chat { var id: Int64, title: String, label: String, type: String }

    /// The kind of a chat, by what ChatExport calls it in the JSON.
    static let kinds: [String: (Sections, String)] = [
        "saved_messages": (.personalChats, "Saved Messages"), "personal_chat": (.personalChats, "Personal chat"), "bot_chat": (.botChats, "Bot chat"), "private_group": (.privateGroups, "Private group"),
        "private_supergroup": (.privateGroups, "Private group"), "public_supergroup": (.publicGroups, "Public group"), "private_channel": (.privateChannels, "Private channel"), "public_channel": (.publicChannels, "Public channel"),
    ]

    private func gatherChats() async throws -> [Chat] {
        guard !settings.sections.isDisjoint(with: [.personalChats, .botChats, .privateGroups, .privateChannels, .publicGroups, .publicChannels]) else { return [] }
        var ids: [Int64] = []
        for list in [ChatListKind.main, .archive] {
            // Until TDLib says there are no more.
            while try await attempt("loadChats", ["chat_list": list.td, "limit": 100]) != nil { if demoEnds(list) { break } }
            ids += account.store.list(list)
        }
        var seen: Set<Int64> = []
        return ids.compactMap { id in
            guard seen.insert(id).inserted, let chat = account.store.chats[id], chat.type != "chatTypeSecret" else { return nil }
            let type = ChatExport.jsonType(chat, account.store)
            guard let (section, label) = Self.kinds[type], settings.sections.contains(section) else { return nil }
            return Chat(id: id, title: chat.title, label: label, type: type)
        }
    }

    /// A server that never says so (the demo's) is asked no more than its list is long.
    private var loads: [ChatListKind: Int] = [:]
    private func demoEnds(_ list: ChatListKind) -> Bool {
        let count = account.store.list(list).count
        defer { loads[list] = count }
        return loads[list] == count
    }

    private func export(_ chats: [Chat], in folder: URL) async throws -> [ExportChatPaneItem] {
        var written: [ExportChatPaneItem] = []
        json?.beginChats(about: "This is the list of all chats from this export.")
        for (index, chat) in chats.enumerated() {
            try check()
            // Copying is forbidden there: left out, as on the Mac.
            if account.store.chats[chat.id]?.raw.bool("has_protected_content") == true { continue }
            let name = String(format: "%04d_", index) + ChatExport.sanitize(chat.title), prefix = "chats/\(name)/"
            let run = ChatExport(account: account, chatId: chat.id, settings: settings.chats, palette: palette,
                                 part: ChatExport.Part(folder: folder.appendingPathComponent("chats/" + name, isDirectory: true), html: pages != nil, json: json, prefix: prefix))
            run.patience = patience
            run.spoolFolder = encrypted?.staging
            current = run
            progress = Progress(stage: "Chats", chatIndex: index + 1, chatCount: chats.count, chatId: chat.id)
            let stop = run.observe { [weak self] update in
                guard let self, case let .progress(processed, total, file, fraction) = update else { return }
                self.progress = Progress(stage: "Chats", chatIndex: index + 1, chatCount: chats.count, chatId: chat.id, processed: processed, total: total, file: file, fraction: fraction)
            }
            await run.run()
            stop()
            current = nil
            try check()
            if let error = json?.writeError { throw error }
            switch run.update {
            case let .completed(page):
                let picture = prefix + "photos/avatar.jpg"
                written.append(ExportChatPaneItem(colorIndex: ChatExport.color(chat.id), initials: Avatars.initials(chat.title), title: chat.title, subtitle: "\(chat.label) · \(run.processed) messages",
                                                  messagesHref: prefix + page.lastPathComponent, photoSrc: FileManager.default.fileExists(atPath: folder.appendingPathComponent(picture).path) ? picture : nil))
            case let .failed(reason): failed.append(Failure(chatId: chat.id, reason: reason))
            default: break
            }
        }
        return written
    }

    // MARK: The account

    private func personal() async throws {
        try stage("Personal information")
        guard let me = account.store.myId, let user = account.store.users[me] else { return }
        let bio = try await attempt("getUserFullInfo", ["user_id": me])?.object("bio")?.string("text") ?? ""
        let phone = user.raw.string("phone_number").flatMap { $0.isEmpty ? nil : "+" + $0.drop { $0 == "+" } } ?? ""
        var photos: [String] = [], offset = 0
        while let page = try await attempt("getUserProfilePhotos", ["user_id": me, "offset": offset, "limit": 100]) {
            let list = page.objects("photos")
            for (index, photo) in list.enumerated() {
                try check()
                progress.total = Int(page.int("total_count") ?? 0)
                progress.processed = min(progress.total, offset + index + 1)
                if let path = await save(ChatExport.largest(photo)?.object("photo"), "photos", "profile_\(offset + index + 1).jpg") { photos.append(path) }
            }
            offset += list.count
            if list.isEmpty || offset >= Int(page.int("total_count") ?? 0) { break }
        }
        let rows = [("Name", user.name), ("Username", user.username.map { "@" + $0 } ?? ""), ("Phone number", phone), ("Bio", bio)].map { ExportInfoRow(label: $0.0, value: $0.1) }
        page("Personal information", "personal_information.html", nil) {
            $0.writePersonalInfo(fileName: $1, title: $2, name: user.name, colorIndex: ChatExport.color(me), initials: Avatars.initials(user.name), photoSrcs: photos, rows: rows)
        }
        json?.writeSection("personal_information", object: ["user_id": me, "first_name": user.firstName, "last_name": user.lastName, "phone_number": phone, "username": user.username ?? "", "bio": bio] as [String: Any])
        if !photos.isEmpty { json?.writeSection("profile_pictures", object: photos.map { ["photo": $0] }) }
    }

    private func page(_ title: String, _ file: String, _ count: Int?, _ write: (ExportOverviewWriter, String, String) -> String) {
        guard let pages else { return }
        _ = write(pages, file, title)
        menu.append(ExportMenuItem(title: title, counter: count.map(String.init), href: file))
    }

    /// The small picture of a person or chat, only if it is already here: a contact list is not worth hundreds of downloads.
    private func cachedPicture(_ photo: TDObject?, _ name: String) -> String? {
        guard let local = photo?.object("small")?.object("local"), local.bool("is_downloading_completed"), let path = local.string("path") else { return nil }
        return copy(path, "photos", name)
    }

    private func contacts() async throws {
        try stage("Contacts")
        let ids = try await attempt("getContacts")?.ids("user_ids") ?? []
        let people = ids.compactMap { account.store.users[$0] }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        func phone(_ user: UserSummary) -> String { user.raw.string("phone_number") ?? "" }
        page("Contacts", "contacts.html", people.count) { pages, file, title in
            pages.writeListPage(fileName: file, title: title, about: nil, entries: people.map {
                ExportListEntry(colorIndex: ChatExport.color($0.id), initials: Avatars.initials($0.name), title: $0.name, subtitle: phone($0).isEmpty ? nil : "+" + phone($0),
                                photoSrc: cachedPicture($0.raw.object("profile_photo"), "contact_\($0.id).jpg"))
            })
        }
        json?.writeSection("contacts", object: ["about": "If you allow access, contacts are continuously synced with Telegram.",
                                                "list": people.map { ["first_name": $0.firstName, "last_name": $0.lastName, "phone_number": phone($0)] }] as [String: Any])
        // TDLib tells the order, not the rating.
        var frequent: [(name: String, category: String, id: Int64)] = []
        for (type, name) in [("Users", "People"), ("Bots", "Bots"), ("InlineBots", "Inline bots"), ("Groups", "Groups"), ("Channels", "Channels"), ("Calls", "Calls"), ("ForwardChats", "Forwards")] {
            for id in try await attempt("getTopChats", ["category": ["@type": "topChatCategory" + type], "limit": 30])?.ids("chat_ids") ?? [] {
                if let title = account.store.chats[id]?.title { frequent.append((title, name, id)) }
            }
        }
        if !frequent.isEmpty {
            page("Frequent contacts", "frequent_contacts.html", frequent.count) { pages, file, title in
                pages.writeListPage(fileName: file, title: title, about: nil, entries: frequent.map {
                    ExportListEntry(colorIndex: ChatExport.color($0.id), initials: Avatars.initials($0.name), title: $0.name, subtitle: $0.category, photoSrc: cachedPicture(account.store.chats[$0.id]?.photo, "frequent_\(UInt64(bitPattern: $0.id)).jpg"))
                })
            }
        }
        json?.writeSection("frequent_contacts", object: ["about": "People and bots you interact with most often.", "list": frequent.map { ["name": $0.name, "category": $0.category] }] as [String: Any])
    }

    private func stories() async throws {
        try stage("Story archive")
        guard let me = account.store.myId else { return }
        var list: [TDObject] = [], total = 0
        while let answer = try await attempt("getChatArchivedStories", ["chat_id": me, "from_story_id": list.last?.int("id") ?? 0, "limit": 100]) {
            let new = answer.objects("stories").filter { story in !list.contains { $0.int("id") == story.int("id") } }
            total = Int(answer.int("total_count") ?? 0)
            if new.isEmpty { break }
            list += new
        }
        var items: [ExportStoryGridItem] = [], records: [[String: Any]] = []
        let badge = DateFormatter()
        badge.locale = Locale(identifier: "en_US_POSIX")
        badge.dateFormat = "d MMM yyyy"
        for (index, story) in list.enumerated() {
            try check()
            progress.total = max(total, list.count)
            progress.processed = index + 1
            let content = story.object("content"), video = content?.object("video"), isVideo = content?.type == "storyContentVideo"
            let file = isVideo ? video?.object("video") : ChatExport.largest(content?.object("photo"))?.object("photo")
            let name = "story_\(story.int("id") ?? Int64(index))"
            let media = await save(file, "stories", name + (isVideo ? ".mp4" : ".jpg"))
            let thumb = isVideo ? await save(video?.object("thumbnail")?.object("file"), "stories", name + "_thumb.jpg") : media
            let date = Int32(clamping: story.int("date") ?? 0), words = story.object("caption")?.string("text") ?? ""
            items.append(ExportStoryGridItem(mediaSrc: media, thumbSrc: thumb, isVideo: isVideo, caption: words, dateBadge: badge.string(from: Date(timeIntervalSince1970: TimeInterval(date))), colorIndex: index % 8))
            var record: [String: Any] = ["date": ChatExport.iso(date), "date_unixtime": "\(date)", "text": words, "media_type": isVideo ? "video" : content?.type == "storyContentPhoto" ? "photo" : ""]
            record["media"] = media
            records.append(record)
        }
        page("Story archive", "stories.html", items.count) { $0.writeStoriesGrid(fileName: $1, title: $2, about: nil, items: items) }
        json?.writeSection("stories", object: records)
    }

    private func sessions() async throws {
        try stage("Active sessions")
        func line(_ parts: [String?], _ separator: String) -> String? { let text = parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: separator); return text.isEmpty ? nil : text }
        func date(_ object: TDObject, _ key: String) -> Int32 { Int32(clamping: object.int(key) ?? 0) }
        func active(_ object: TDObject) -> String { "Last active: " + ChatExport.iso(date(object, "last_active_date")).replacingOccurrences(of: "T", with: " ") }
        let list = try await attempt("getActiveSessions")?.objects("sessions") ?? []
        page("Active sessions", "sessions.html", list.count) { pages, file, title in
            pages.writeListPage(fileName: file, title: title, about: nil, entries: list.enumerated().map { index, session in
                let name = line([session.string("application_name"), session.string("application_version")], " ") ?? session.string("device_model") ?? ""
                return ExportListEntry(colorIndex: index % 8, initials: Avatars.initials(name), title: session.bool("is_current") ? name + " (current)" : name, subtitle: nil, info: [
                    line([session.string("device_model"), session.string("platform"), session.string("system_version")], ", "), line([session.string("ip_address"), session.string("location")], " — "), active(session)].compactMap { $0 })
            })
        }
        json?.writeSection("sessions", object: ["about": "We may store this to display your connected devices in Settings > Privacy & Security > Show all sessions.", "list": list.map { session in
            ["last_active": ChatExport.iso(date(session, "last_active_date")), "last_active_unixtime": "\(date(session, "last_active_date"))", "last_ip": session.string("ip_address") ?? "", "last_country": session.string("location") ?? "",
             "application_name": session.string("application_name") ?? "", "application_version": session.string("application_version") ?? "", "device_model": session.string("device_model") ?? "",
             "platform": session.string("platform") ?? "", "system_version": session.string("system_version") ?? "", "created": ChatExport.iso(date(session, "log_in_date")), "created_unixtime": "\(date(session, "log_in_date"))"]
        }] as [String: Any])
        let sites = try await attempt("getConnectedWebsites")?.objects("websites") ?? [], about = "Websites and bots you have logged into with Telegram."
        if !sites.isEmpty {
            page("Connected websites", "web_sessions.html", sites.count) { pages, file, title in
                pages.writeListPage(fileName: file, title: title, about: about, entries: sites.enumerated().map { index, site in
                    let name = site.string("domain_name") ?? "Website"
                    return ExportListEntry(colorIndex: index % 8, initials: Avatars.initials(name), title: name, subtitle: nil, info: [
                        line([site.string("browser"), site.string("platform")], ", "), line([site.string("ip_address"), site.string("location")], " — "), active(site)].compactMap { $0 })
                })
            }
        }
        json?.writeSection("web_sessions", object: ["about": about, "list": sites.map { site in
            ["last_active": ChatExport.iso(date(site, "last_active_date")), "last_active_unixtime": "\(date(site, "last_active_date"))", "last_ip": site.string("ip_address") ?? "", "last_region": site.string("location") ?? "",
             "domain_name": site.string("domain_name") ?? "", "browser": site.string("browser") ?? "", "platform": site.string("platform") ?? "", "created": ChatExport.iso(date(site, "log_in_date")), "created_unixtime": "\(date(site, "log_in_date"))"]
        }] as [String: Any])
    }

    private func other() async throws {
        try stage("Miscellaneous data")
        let gifs = try await attempt("getSavedAnimations")?.objects("animations") ?? [], stickers = try await attempt("getFavoriteStickers")?.objects("stickers") ?? []
        var entries: [ExportListEntry] = [], savedGifs: [[String: Any]] = [], favourites: [[String: Any]] = []
        progress.total = gifs.count + stickers.count
        for (index, gif) in gifs.enumerated() {
            progress.processed += 1
            let name = gif.string("file_name").flatMap { $0.isEmpty ? nil : $0 } ?? "animation_\(index + 1).mp4", path = await save(gif.object("animation"), "saved_gifs", "\(index + 1)_" + name)
            try check()
            entries.append(ExportListEntry(colorIndex: index % 8, initials: "GIF", title: name, subtitle: "Saved GIF", href: path))
            savedGifs.append(["file_name": name, "file": path].compactMapValues { $0 })
        }
        for (index, sticker) in stickers.enumerated() {
            progress.processed += 1
            let kind = sticker.object("format")?.type, emoji = sticker.string("emoji") ?? ""
            let path = await save(sticker.object("sticker"), "favorite_stickers", "sticker_\(index + 1)" + (kind == "stickerFormatTgs" ? ".tgs" : kind == "stickerFormatWebm" ? ".webm" : ".webp"))
            try check()
            entries.append(ExportListEntry(colorIndex: index % 8, initials: emoji.isEmpty ? "S" : emoji, title: emoji.isEmpty ? "sticker_\(index + 1)" : emoji, subtitle: "Favorite sticker", href: path))
            favourites.append(["emoji": [emoji], "file": path as Any?].compactMapValues { $0 })
        }
        page("Miscellaneous data", "other_data.html", entries.count) { $0.writeListPage(fileName: $1, title: $2, about: "Other types of data not mentioned above (beta).", entries: entries) }
        json?.writeSection("other_data", object: ["saved_gifs": savedGifs, "favorite_stickers": favourites])
    }

    // MARK: Files

    private var downloading: Int64?

    private func copy(_ path: String, _ subfolder: String, _ name: String) -> String? {
        guard let folder else { return nil }
        let directory = folder.appendingPathComponent(subfolder, isDirectory: true), safe = ChatExport.sanitize(name)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let target = directory.appendingPathComponent(safe)
            if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.copyItem(atPath: path, toPath: target.path) }
        } catch { return nil }
        return subfolder + "/" + safe
    }

    /// Downloads a file if need be and copies it into the export; its path there.
    private func save(_ file: TDObject?, _ subfolder: String, _ name: String) async -> String? {
        guard !isCancelled, let file, let id = file.int("id") else { return nil }
        let size = max(file.int("size") ?? 0, file.int("expected_size") ?? 0)
        guard size <= settings.chats.sizeLimit else { return nil }
        if let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), FileManager.default.fileExists(atPath: path) { return copy(path, subfolder, name) }
        downloading = id
        defer { downloading = nil }
        let files = account.files
        let clock = Task { @MainActor [patience] in
            var seen: Int64 = -1, moved = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if Task.isCancelled { return }
                let now = Int64(files.state(TDObject("file", ["id": id])).downloaded)
                if now != seen { seen = now; moved = Date() }
                if Date().timeIntervalSince(moved) > patience { files.cancel(id); return }
            }
        }
        defer { clock.cancel() }
        let path = await withCheckedContinuation { continuation in files.download(id, priority: 16) { continuation.resume(returning: $0) } }
        return isCancelled ? nil : path.flatMap { copy($0, subfolder, name) }
    }
}

// MARK: - The two windows

/// export.account.loom and export.account.progress.loom (FullExportLoomLibrary, ExportProgressLoomLibrary.full).
@MainActor
public enum AccountExportLibrary {
    public static func state(_ library: ChatExportLibrary, folder: String) -> [String: Value] {
        library.state(folder: folder).merging(["defaultSections": .int(AccountExport.Sections.standard.rawValue)]) { $1 }
    }

    public static func installSettings(into libraries: LoomLibraries, _ library: ChatExportLibrary, start: @escaping (_ settings: AccountExport.Settings, _ encrypts: Bool) -> Void) {
        library.installSettings(into: libraries)
        libraries.implementAction("fullExport.start") { args, call in
            defer { call.reply() }
            guard args.count > 4, let sections = args[0].asList, let media = args[1].asList, let size = args[2].asInt, let folder = args[3].asString, !folder.isEmpty,
                  let format = args[4].asInt.flatMap(AccountExport.Format.init) else { return }
            let chats = ChatExport.Settings(media: media.reduce(into: ChatExport.Media()) { $0.formUnion(ChatExport.Media.ids[$1.text] ?? []) }, sizeLimit: size < 0 ? .max : Int64(size) << 20, folder: folder)
            call.send("started", [])
            start(AccountExport.Settings(sections: sections.reduce(into: AccountExport.Sections()) { $0.formUnion(AccountExport.Sections.ids[$1.text] ?? []) }, chats: chats, format: format), args.count > 5 && args[5].isTruthy)
        }
    }

    static func state(_ export: AccountExport) -> Value {
        var state: LoomRecord = ["ready": .bool(true), "downloadsMedia": .bool(!export.settings.chats.media.isEmpty), "password": .bool(false), "phase": "preparing",
                                 "failed": .list(export.failed.map { .record(["peerId": .string("\($0.chatId)"), "reason": .string($0.reason)]) })]
        switch export.update {
        case .preparing: break
        case let .progress(now):
            state["phase"] = "progress"
            state["stage"] = .string(now.stage)
            state["chatIndex"] = .int(now.chatIndex)
            state["chatCount"] = .int(now.chatCount)
            state["peerId"] = now.chatId.map { .string("\($0)") } ?? .null
            state["processed"] = .int(now.processed)
            state["total"] = .int(now.total)
            state["media"] = now.file.map { .record(["name": .string($0), "fraction": .double(now.fraction)]) } ?? .null
        case let .encrypting(fraction):
            state["phase"] = "encrypting"
            state["fraction"] = .double(fraction)
        case .completed: state["phase"] = "completed"
        case let .failed(reason):
            state["phase"] = "failed"
            state["failure"] = .string(reason)
        }
        return .record(state)
    }

    /// `peer`: a chat's title and picture for `peers.get`.
    public static func installProgress(_ export: AccountExport, into libraries: LoomLibraries, peer: @escaping (Int64) -> (title: String, avatar: String), show: @escaping (URL) -> Void) {
        libraries.implementSource("exportProgress.state") { _, _, update in export.observe { update(state(export)) } }
        libraries.implementAction("exportProgress.cancel") { _, call in export.cancel(); call.reply() }
        libraries.implementAction("exportProgress.copyPassword") { _, call in call.reply() }
        libraries.implementAction("exportProgress.showInFinder") { _, call in
            if case let .completed(page) = export.update { show(page) }
            call.reply()
        }
        libraries.implementSource("peers.get") { args, _, update in
            update(.list((args.first?.asList ?? []).compactMap { Int64($0.text) }.map { id in
                let peer = peer(id)
                return .record(["id": .string("\(id)"), "title": .string(peer.title), "avatar": .string(peer.avatar), "status": .string("")])
            }))
            return {}
        }
    }
}
