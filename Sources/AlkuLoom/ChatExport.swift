import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient

/// "Export Chat History", as the Mac's ChatExportManager: the chat's messages, oldest first, as web pages
/// (messages.html, 5000 messages a page) with the media chosen, and the same messages as result.json.
///
/// Everything is read with getChatHistory and downloadFile, which mark nothing as read. TDLib gives history newest
/// first, so the pages wait in a temporary file and are then written in the other order.
@MainActor
public final class ChatExport {
    public struct Media: OptionSet {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let photos = Media(rawValue: 1), videoFiles = Media(rawValue: 2), voiceMessages = Media(rawValue: 4)
        public static let videoMessages = Media(rawValue: 8), stickers = Media(rawValue: 16), gifs = Media(rawValue: 32), files = Media(rawValue: 64)
        public static let all = Media(rawValue: 127)

        /// By the ids of chat.export.loom's rows.
        static let ids: [String: Media] = [
            "_id_export_photos": .photos, "_id_export_video_files": .videoFiles, "_id_export_voice": .voiceMessages,
            "_id_export_video_messages": .videoMessages, "_id_export_stickers": .stickers, "_id_export_gifs": .gifs, "_id_export_files": .files,
        ]
    }

    public struct Settings {
        public var media: Media
        /// Bytes; bigger files are left out.
        public var sizeLimit: Int64
        public var folder: String
        /// The first moment, and the first moment after the last.
        public var from: Int?
        public var until: Int?
        /// Only so many of the newest messages; nil: all.
        public var last: Int?
        /// Messages the export leaves out.
        public var hides: ((TDObject) -> Bool)?
        /// Given: the export becomes one encrypted zip (EncryptedArchive).
        public var password: ExportPassword?

        public init(media: Media = .all, sizeLimit: Int64 = .max, folder: String, from: Int? = nil, until: Int? = nil) {
            self.media = media
            self.sizeLimit = sizeLimit
            self.folder = folder
            self.from = from
            self.until = until
        }
    }

    /// One chat of an account export (AccountExport): where it goes, and the account's own result.json with the path of the
    /// chat's folder in it.
    struct Part {
        var folder: URL
        var html: Bool
        var json: ExportJsonWriter?
        var prefix: String
    }

    public enum Update: Equatable {
        case preparing
        case progress(processed: Int, total: Int, file: String?, fraction: Double)
        case encrypting(Double)
        case completed(URL)
        case failed(String)
    }

    public let chatId: Int64
    public let title: String
    public let settings: Settings
    public private(set) var update = Update.preparing { didSet { for body in observers.values { body(update) } } }
    public private(set) var isCancelled = false
    public private(set) var folder: URL?
    /// The export ended: completed, failed or cancelled.
    public var onEnd: (() -> Void)?

    private let account: Account
    private let colors: ExportThemeColors?
    private var observers: [Int: (Update) -> Void] = [:]
    private var nextObserver = 0
    private let part: Part?
    private var encrypted: EncryptedExport?
    /// Where the messages wait while they are read; nil: the system's temporary folder.
    var spoolFolder: URL?
    private var writer: ChatExportHtmlWriter?
    private var json: ExportJsonWriter?
    private var avatars: [Int64: String] = [:]
    private var chatIsOpen = false
    private(set) var processed = 0
    private var total = 0
    private var file: String?
    private var fraction = 0.0
    private var downloading: Int64?
    /// A download that makes no progress for so long is left out.
    public var patience: TimeInterval = 180

    public convenience init(account: Account, chatId: Int64, settings: Settings, palette: Palette? = nil) {
        self.init(account: account, chatId: chatId, settings: settings, palette: palette, part: nil)
    }

    init(account: Account, chatId: Int64, settings: Settings, palette: Palette?, part: Part?) {
        self.part = part
        self.account = account
        self.chatId = chatId
        self.settings = settings
        title = account.store.chats[chatId]?.title ?? "Chat"
        colors = palette.map(Self.colors)
    }

    static func colors(_ palette: Palette) -> ExportThemeColors {
        func hex(_ name: String) -> String { String(palette[name].hex.prefix(7)) }
        return ExportThemeColors(background: hex("background"), text: hex("text"), secondaryText: hex("grayText"), accent: hex("accent"),
                                 link: hex("link"), surface: hex("grayBackground"), border: hex("border"))
    }

    public func observe(_ body: @escaping (Update) -> Void) -> () -> Void {
        nextObserver += 1
        let id = nextObserver
        observers[id] = body
        body(update)
        return { [weak self] in self?.observers[id] = nil }
    }

    public func start() { Task { @MainActor in await run() } }

    public func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        if let downloading { account.files.cancel(downloading) }
        encrypted?.cancel()
    }

    // MARK: - The run

    struct Stopped: Error {}
    struct Failure: Error { let text: String }

    func run() async {
        do {
            if let password = settings.password { encrypted = try EncryptedExport(password, account: account.config.directory, destination: settings.folder) }
            if let encrypted { spoolFolder = encrypted.staging }
            var page = try await export()
            if let encrypted, let folder {
                update = .encrypting(0)
                page = try await encrypted.pack(folder) { [weak self] in if case .encrypting = self?.update { self?.update = .encrypting($0) } }
                self.folder = nil
            }
            update = .completed(page)
        } catch {
            // What was written so far is not an export: the folder, which this run made, goes.
            if let folder { try? FileManager.default.removeItem(at: folder) }
            folder = nil
            // The account's result.json goes on with the next chat.
            if chatIsOpen, part != nil { json?.endChat() }
            chatIsOpen = false
            if !(error is Stopped), !isCancelled { update = .failed(EncryptedExport.words(error) ?? (error as? Failure)?.text ?? (error as? TDError)?.message ?? error.localizedDescription) }
        }
        encrypted?.end()
        encrypted = nil
        settings.password?.wipe()
        onEnd?()
    }

    private func check() throws { if isCancelled { throw Stopped() } }

    private func export() async throws -> URL {
        guard let chat = account.store.chats[chatId], !account.keepsContent(chatId) else {
            throw Failure(text: Strings.shared("CopyRestricted.Chat", fallback: "Sorry, copying from this chat is disabled."))
        }
        let spool = try Spool(in: spoolFolder)
        defer { spool.remove() }
        try await collect(into: spool)
        total = spool.count
        tell()
        let folder = part?.folder ?? Self.destination(in: encrypted?.staging.path ?? settings.folder, title: title)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        let picture = await avatar(chat.photo, as: "avatar.jpg")
        if part?.html != false { writer = ChatExportHtmlWriter(baseURL: folder, chatName: title, avatarSrc: picture, colorIndex: Self.color(chatId), initials: Avatars.initials(title),
                                      subtitle: subtitle(chat), themeColors: colors) }
        try writer?.begin()
        json = part == nil ? ExportJsonWriter(baseURL: folder) : part?.json
        if part == nil {
            try json?.begin(about: "Machine-readable JSON export of your Telegram data.")
            json?.beginChats(about: "This is the list of all chats from this export.")
        }
        chatIsOpen = true
        json?.beginChat(name: title, type: jsonType(chat), id: chatId)
        for page in (0..<spool.pages).reversed() {
            for message in try spool.page(page) {
                try check()
                try await append(message)
                processed += 1
                if processed % 15 == 0 {
                    tell()
                    // Lets the window draw.
                    try? await Task.sleep(nanoseconds: 1_000_000)
                }
            }
        }
        try check()
        let page = try writer?.finish() ?? folder
        json?.endChat()
        chatIsOpen = false
        if part == nil { json?.finish() }
        if let error = json?.writeError { throw error }
        return page
    }

    private func tell() { update = .progress(processed: processed, total: total, file: file, fraction: fraction) }

    /// Whether the message may leave the chat: not a self-destructing one, nor one its sender protected.
    public static func isExportable(_ message: TDObject) -> Bool {
        if message.object("self_destruct_type") != nil { return false }
        if message.object("content")?.bool("is_secret") == true { return false }
        // Not sent yet, or failed.
        if message.object("sending_state") != nil { return false }
        // TDLib's flag for messages (messageProperties has a finer one); absent in service messages.
        return AlkuGramSwitch.ignoreCopyProtection.isOn || message.fields["can_be_saved"] == nil || message.bool("can_be_saved")
    }

    private func collect(into spool: Spool) async throws {
        var from: Int64 = 0
        if let until = settings.until {
            // The last message before that moment; the chat may have none.
            do { from = try await account.client.request(TDObject("getChatMessageByDate", ["chat_id": chatId, "date": until - 1])).int("id") ?? 0 } catch let error as TDError where error.code == 404 { return }
            if from == 0 { return }
        }
        var includesFirst = true
        while true {
            try check()
            // From a message on: `offset` 0 begins with the messages older than it, -1 with itself.
            let own = from != 0 && includesFirst
            let answer = try await Self.ask(account, TDObject("getChatHistory", ["chat_id": chatId, "from_message_id": from, "offset": own ? -1 : 0, "limit": 100, "only_local": false])) { isCancelled }
            let messages = answer.objects("messages").filter { message in
                guard let id = message.int("id") else { return false }
                return from == 0 || id < from || (own && id == from)
            }.sorted { ($0.int("id") ?? 0) > ($1.int("id") ?? 0) }
            guard let oldest = messages.last?.int("id") else { return }
            var kept = messages.filter(Self.isExportable)
            if let until = settings.until { kept = kept.filter { ($0.int("date") ?? 0) < Int64(until) } }
            if let first = settings.from { kept = kept.filter { ($0.int("date") ?? 0) >= Int64(first) } }
            if let hides = settings.hides { kept = kept.filter { !hides($0) } }
            if let last = settings.last { kept = Array(kept.prefix(last - spool.count)) }
            try spool.add(kept.reversed())
            if let last = settings.last, spool.count >= last { return }
            if let first = settings.from, (messages.last?.int("date") ?? 0) < Int64(first) { return }
            from = oldest
            includesFirst = false
        }
    }

    public static func destination(in folder: String, title: String) -> URL {
        let root = URL(fileURLWithPath: folder, isDirectory: true), base = "ChatExport_" + sanitize(title)
        var url = root.appendingPathComponent(base, isDirectory: true), index = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = root.appendingPathComponent("\(base)_\(index)", isDirectory: true)
            index += 1
        }
        return url
    }

    /// A name for a file: from a chat, so nothing in it may lead out of the folder.
    public static func sanitize(_ name: String) -> String {
        var result = String(String.UnicodeScalarView(name.unicodeScalars.map { "/\\:*?\"<>|".unicodeScalars.contains($0) || $0.value < 32 ? "_" : $0 }))
            .trimmingCharacters(in: .whitespaces)
        while result.hasPrefix(".") { result.removeFirst() }
        // File names on Linux hold 255 bytes.
        if result.utf8.count > 180 {
            let ext = (result as NSString).pathExtension
            var stem = result
            while stem.utf8.count > 160 { stem.removeLast() }
            result = ext.isEmpty || ext.utf8.count > 12 ? stem : stem + "." + ext
        }
        return result.isEmpty ? "chat" : result
    }

    static func color(_ id: Int64) -> Int { Int(UInt64(bitPattern: id) % 8) }
    /// The number links to a message have, which the Mac's exports use.
    static func number(_ id: Int64) -> Int64 { id >> 20 }

    // MARK: - The chat

    /// What a request answers; Telegram asks a long export to wait now and then.
    static func ask(_ account: Account, _ request: TDObject, stopped: () -> Bool) async throws -> TDObject {
        while true {
            do { return try await account.client.request(request) } catch let error as TDError where error.code == 429 {
                let wait = Int(error.message.split(separator: " ").last ?? "") ?? 5
                guard wait <= 900 else { throw error }
                for _ in 0..<(max(1, wait) * 2) { if stopped() { throw Stopped() }; try? await Task.sleep(nanoseconds: 500_000_000) }
            }
        }
    }

    private func subtitle(_ chat: ChatSummary) -> String? {
        let store = account.store
        func count(_ n: Int64, _ word: String) -> String { n == 1 ? "1 \(word)" : "\(n) \(word)s" }
        switch chat.type {
        case "chatTypeBasicGroup":
            let members = chat.raw.object("type")?.int("basic_group_id").flatMap { store.memberCounts["b\($0)"] } ?? 0
            return members > 0 ? count(Int64(members), "member") : "Group"
        case "chatTypeSupergroup":
            let isChannel = chat.raw.object("type")?.bool("is_channel") ?? false
            let members = Int64(chat.raw.object("type")?.int("supergroup_id").flatMap { store.memberCounts["s\($0)"] } ?? 0)
            guard members > 0 else { return isChannel ? "Channel" : "Group" }
            return count(members, isChannel ? "subscriber" : "member")
        default: return chat.userId.flatMap { store.users[$0]?.type } == "userTypeBot" ? "bot" : nil
        }
    }

    private func jsonType(_ chat: ChatSummary) -> String { Self.jsonType(chat, account.store) }
    static func jsonType(_ chat: ChatSummary, _ store: Store) -> String {
        switch chat.type {
        case "chatTypeBasicGroup": return "private_group"
        case "chatTypeSupergroup":
            let group = chat.raw.object("type")?.int("supergroup_id").flatMap { store.supergroups[$0] }
            let isPublic = !(group?.object("usernames")?.fields["active_usernames"] as? [Any] ?? []).isEmpty
            return (isPublic ? "public_" : "private_") + (chat.raw.object("type")?.bool("is_channel") == true ? "channel" : "supergroup")
        default:
            if chat.userId == store.myId { return "saved_messages" }
            return chat.userId.flatMap { store.users[$0]?.type } == "userTypeBot" ? "bot_chat" : "personal_chat"
        }
    }

    private func name(_ id: Int64?) -> String? {
        guard let id else { return nil }
        return account.store.users[id]?.name ?? account.store.chats[id]?.title
    }

    private func avatar(_ photo: TDObject?, as name: String) async -> String? {
        guard let file = photo?.object("big") ?? photo?.object("small") else { return nil }
        return await save(file, "photos", name)
    }

    private func authorAvatar(_ id: Int64?) async -> String? {
        guard let id else { return nil }
        if let known = avatars[id] { return known.isEmpty ? nil : known }
        let photo = account.store.users[id]?.raw.object("profile_photo") ?? account.store.chats[id]?.photo
        let path = await avatar(photo, as: "author_\(UInt64(bitPattern: id)).jpg")
        avatars[id] = path ?? ""
        return path
    }

    // MARK: - A message

    private func append(_ message: TDObject) async throws {
        let id = Self.number(message.int("id") ?? 0), date = Int32(clamping: message.int("date") ?? 0)
        guard let content = message.object("content") else { return }
        if ServiceText.types.contains(content.type) {
            let text = ServiceText.string(message) ?? ""
            if !text.isEmpty { try writer?.appendService(id: id, html: ChatExportHtmlWriter.escapePlain(text, convertNewlines: true), timestamp: date) }
            json?.appendMessage(["id": Int(id), "type": "service", "date": Self.iso(date), "date_unixtime": "\(date)", "action": text])
            return
        }
        let sender = message.object("sender_id").flatMap { $0.int("user_id") ?? $0.int("chat_id") } ?? chatId
        let name = name(sender) ?? "Unknown", color = Self.color(sender)
        let rich = content.type == "messageRichMessage" ? content.object("message")?.objects("blocks") : nil
        let words = content.object("text") ?? content.object("caption")
        let text = words?.string("text") ?? "", entities = (words?.objects("entities") ?? []).compactMap(ExportTextEntity.init)
        let html = rich.map(ChatExportHtmlWriter.render) ?? ChatExportHtmlWriter.renderEntities(text: text, entities: entities)
        let forward = HistoryMessage.Forward(message.object("forward_info"))
        let forwarded = forward.map { self.name($0.userId ?? $0.chatId) ?? $0.hiddenName ?? $0.signature ?? "Unknown" }
        let reply = message.object("reply_to").flatMap { $0.type == "messageReplyToMessage" && [0, chatId].contains($0.int("chat_id") ?? 0) ? $0.int("message_id") : nil }
        let reactions = (message.object("interaction_info")?.object("reactions")?.objects("reactions") ?? []).compactMap { reaction -> (emoji: String, count: Int32)? in
            guard let type = reaction.object("type"), type.type == "reactionTypeEmoji", let emoji = type.string("emoji") else { return nil }
            return (emoji, Int32(clamping: reaction.int("total_count") ?? 0))
        }
        let edited = (message.int("edit_date") ?? 0) > 0
        let media = await media(content, number: id, color: color)
        let picture = await authorAvatar(sender)
        try check()
        let via = message.int("via_bot_user_id").flatMap { $0 == 0 ? nil : account.store.users[$0]?.username }
        try writer?.appendMessage(ExportMessageModel(
            id: id, timestamp: date, authorId: sender, authorName: name, colorIndex: color, initials: Avatars.initials(name), textHtml: html,
            forwardedFrom: forwarded, replyToId: reply.flatMap { $0 == 0 ? nil : Self.number($0) }, viaBot: via, editedSuffix: edited ? "edited" : nil,
            media: media, reactions: reactions, signature: message.string("author_signature"), avatarSrc: picture))

        var object: [String: Any] = ["id": Int(id), "type": "message", "date": Self.iso(date), "date_unixtime": "\(date)", "from": name, "from_id": sender]
        object["forwarded_from"] = forwarded
        if let reply, reply != 0 { object["reply_to_message_id"] = Int(Self.number(reply)) }
        if edited { object["edited"] = true }
        object["text"] = rich.map(ChatExportHtmlWriter.plainText) ?? text
        if !entities.isEmpty { object["text_entities"] = ChatExportHtmlWriter.textEntitiesJSON(text: text, entities: entities) }
        if !reactions.isEmpty { object["reactions"] = reactions.map { ["type": "emoji", "emoji": $0.emoji, "count": Int($0.count)] as [String: Any] } }
        for render in media { object.merge(Self.json(render, prefix: part?.prefix ?? "")) { _, new in new } }
        json?.appendMessage(object)
    }

    private static let isoFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter
    }()
    static func iso(_ date: Int32) -> String { isoFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(date))) }

    // MARK: - Media

    private func media(_ content: TDObject, number id: Int64, color: Int) async -> [ExportMediaRender] {
        func size(_ object: TDObject?) -> (Int?, Int?) { (object?.int("width").map(Int.init), object?.int("height").map(Int.init)) }
        func thumb(_ object: TDObject?, _ index: Int = 0) async -> String? {
            guard let thumbnail = object?.object("thumbnail"), let file = thumbnail.object("file") else { return nil }
            let ext = ["thumbnailFormatPng": "png", "thumbnailFormatWebp": "webp", "thumbnailFormatGif": "gif", "thumbnailFormatWebm": "webm", "thumbnailFormatMpeg4": "mp4", "thumbnailFormatTgs": "tgs"][thumbnail.object("format")?.type ?? ""] ?? "jpg"
            return await save(file, "thumbs", "thumb_\(id)_\(index).\(ext)")
        }
        /// The file itself, under its own name after the message's number.
        func main(_ object: TDObject?, _ key: String, _ folder: String, ext: String, _ index: Int = 0) async -> String? {
            guard let file = object?.object(key) else { return nil }
            let size = max(file.int("size") ?? 0, file.int("expected_size") ?? 0)
            guard size <= settings.sizeLimit else { return nil }
            let own = object?.string("file_name").flatMap { $0.isEmpty ? nil : Self.sanitize($0) } ?? "file_\(id)_\(index)"
            return await save(file, folder, "\(id)_" + (own.contains(".") || ext.isEmpty ? own : own + "." + ext), shown: object?.string("file_name").flatMap { $0.isEmpty ? nil : $0 } ?? own)
        }
        func bytes(_ object: TDObject?, _ key: String) -> String {
            let file = object?.object(key), size = max(file?.int("size") ?? 0, file?.int("expected_size") ?? 0)
            return size > 0 ? SettingsLibrary.size(size) : ""
        }
        func time(_ object: TDObject?) -> String { ChatHistoryLibrary.duration(Int(object?.int("duration") ?? 0)) }
        func photo(_ photo: TDObject?, _ index: Int = 0) async -> ExportMediaRender {
            guard settings.media.contains(.photos), let largest = Self.largest(photo), let file = largest.object("photo") else { return .photo(src: nil, width: nil, height: nil) }
            let (w, h) = size(largest)
            return .photo(src: await save(file, "photos", "photo_\(id)_\(index).jpg"), width: w, height: h)
        }
        func video(_ video: TDObject?, _ index: Int = 0) async -> ExportMediaRender {
            guard settings.media.contains(.videoFiles) else { return .video(thumb: nil, src: nil, duration: nil, width: nil, height: nil) }
            let (w, h) = size(video)
            return .video(thumb: await thumb(video, index), src: await main(video, "video", "video_files", ext: "mp4", index), duration: time(video), width: w, height: h)
        }

        switch content.type {
        case "messageText":
            guard let preview = content.object("link_preview") else { return [] }
            var picture: String?
            if settings.media.contains(.photos), let file = Self.largest(preview.object("type")?.object("photo"))?.object("photo") {
                picture = await save(file, "webpage_thumbs", "webpage_\(id)_0.jpg")
            }
            let accents = ["#ff5555", "#64bf47", "#ffab00", "#4f9cd9", "#9884e8", "#e671a5", "#47bcd1", "#ff8c44"]
            return [.webpage(siteName: preview.string("site_name"), title: preview.string("title"), text: preview.object("description")?.string("text"),
                             url: preview.string("url"), photo: picture, accent: accents[color % 8])]
        case "messagePhoto": return [await photo(content.object("photo"))]
        case "messageVideo": return [await video(content.object("video"))]
        case "messagePaidMedia":
            var result: [ExportMediaRender] = []
            for (index, item) in content.objects("media").enumerated() {
                switch item.type {
                case "paidMediaPhoto": result.append(await photo(item.object("photo"), index))
                case "paidMediaVideo": result.append(await video(item.object("video"), index))
                default: result.append(.unsupported(title: "Paid media", status: "\(content.int("star_count") ?? 0) ⭐️"))
                }
            }
            return result
        case "messageAnimation":
            let gif = content.object("animation")
            guard settings.media.contains(.gifs) else { return [.gif(thumb: nil, src: nil)] }
            return [.gif(thumb: await thumb(gif), src: await main(gif, "animation", "gifs", ext: "mp4"))]
        case "messageVideoNote":
            let note = content.object("video_note")
            guard settings.media.contains(.videoMessages) else { return [.roundVideo(thumb: nil, src: nil, duration: nil)] }
            return [.roundVideo(thumb: await thumb(note), src: await main(note, "video", "round_video_messages", ext: "mp4"), duration: time(note))]
        case "messageVoiceNote":
            let note = content.object("voice_note")
            return [.voice(src: settings.media.contains(.voiceMessages) ? await main(note, "voice", "voice_messages", ext: "ogg") : nil, status: time(note))]
        case "messageSticker", "messageAnimatedEmoji":
            let sticker = content.object("sticker") ?? content.object("animated_emoji")?.object("sticker")
            let emoji = content.string("emoji") ?? sticker?.string("emoji")
            guard settings.media.contains(.stickers), let sticker else { return [.sticker(src: nil, width: nil, height: nil, emoji: emoji)] }
            let (w, h) = size(sticker)
            let ext = ["stickerFormatTgs": "tgs", "stickerFormatWebm": "webm"][sticker.object("format")?.type ?? ""] ?? "webp"
            let preview = await thumb(sticker)
            let source = await main(sticker, "sticker", "stickers", ext: ext)
            // A browser shows no .tgs or .webm in a picture: the still one stands for it, the file is beside.
            return [.sticker(src: ext == "webp" ? source ?? preview : preview ?? source, width: w, height: h, emoji: emoji)]
        case "messageAudio":
            let audio = content.object("audio")
            let title = [audio?.string("performer"), audio?.string("title")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " – ")
            return [.audio(src: settings.media.contains(.files) ? await main(audio, "audio", "files", ext: "mp3") : nil,
                           title: title.isEmpty ? audio?.string("file_name") ?? "Audio" : title, status: bytes(audio, "audio"))]
        case "messageDocument":
            let document = content.object("document"), title = document?.string("file_name").flatMap { $0.isEmpty ? nil : $0 } ?? "File"
            guard settings.media.contains(.files) else { return [.file(src: nil, thumb: nil, title: title, status: bytes(document, "document"))] }
            return [.file(src: await main(document, "document", "files", ext: ""), thumb: await thumb(document), title: title, status: bytes(document, "document"))]
        case "messageContact":
            let contact = content.object("contact"), phone = contact?.string("phone_number") ?? ""
            let name = [contact?.string("first_name"), contact?.string("last_name")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            return [.contact(name: name.isEmpty ? phone : name, phone: phone)]
        case "messageLocation", "messageVenue":
            let venue = content.object("venue"), place = venue?.object("location") ?? content.object("location")
            return [.location(latitude: place?.double("latitude") ?? 0, longitude: place?.double("longitude") ?? 0, title: venue?.string("title") ?? "Location", address: venue?.string("address"))]
        case "messagePoll":
            let poll = content.object("poll")
            return [.poll(question: poll?.object("question")?.string("text") ?? "", options: (poll?.objects("options") ?? []).map { $0.object("text")?.string("text") ?? "" },
                          total: "", closed: poll?.bool("is_closed") ?? false, anonymous: poll?.bool("is_anonymous") ?? false)]
        case "messageChecklist":
            let list = content.object("list")
            let tasks = (list?.objects("tasks") ?? []).map { ($0.int("completion_date") ?? 0 > 0 ? "☑ " : "☐ ") + ($0.object("text")?.string("text") ?? "") }
            return [.unsupported(title: list?.object("title")?.string("text") ?? "Checklist", status: tasks.joined(separator: "\n"))]
        case "messageDice":
            let value = content.int("value") ?? 0
            return [.unsupported(title: content.string("emoji") ?? "🎲", status: value == 0 ? nil : "Value: \(value)")]
        case "messageInvoice":
            let product = content.object("product_info")
            return [.unsupported(title: product?.string("title") ?? "", status: product?.object("description")?.string("text"))]
        case "messageRichMessage": return []
        default:
            // A game, a story, a giveaway: what the chat list would say.
            return [.unsupported(title: MessagePreview.text(TDObject("message", ["content": content.fields])), status: nil)]
        }
    }

    static func largest(_ photo: TDObject?) -> TDObject? {
        photo?.objects("sizes").max { ($0.int("width") ?? 0) * ($0.int("height") ?? 0) < ($1.int("width") ?? 0) * ($1.int("height") ?? 0) }
    }

    /// Downloads a file if need be and copies it into the export; its path there. `shown`: the name for the progress.
    private func save(_ file: TDObject, _ subfolder: String, _ name: String, shown: String? = nil) async -> String? {
        guard !isCancelled, let folder, let id = file.int("id") else { return nil }
        if let shown {
            self.file = shown
            fraction = 0
            tell()
        }
        let local = file.object("local")
        var path = local?.bool("is_downloading_completed") == true ? local?.string("path") : nil
        if path == nil || !FileManager.default.fileExists(atPath: path!) { path = await download(id, shows: shown != nil) }
        if shown != nil {
            // The last file stays at 100% so that the row does not flicker between downloads.
            fraction = 1
            tell()
        }
        guard let path, !isCancelled else { return nil }
        let directory = folder.appendingPathComponent(subfolder, isDirectory: true), safe = Self.sanitize(name)
        let target = directory.appendingPathComponent(safe)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.copyItem(atPath: path, toPath: target.path) }
        } catch { return nil }
        return subfolder + "/" + safe
    }

    private func download(_ id: Int64, shows: Bool) async -> String? {
        let files = account.files
        downloading = id
        defer { downloading = nil }
        let clock = Task { @MainActor [weak self, patience] in
            var seen = 0.0, moved = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, !Task.isCancelled else { return }
                let state = files.state(TDObject("file", ["id": id])), done = state.size > 0 ? Double(state.downloaded) / Double(state.size) : 0
                if done != seen { seen = done; moved = Date() }
                if shows, self.fraction != done { self.fraction = done; self.tell() }
                if Date().timeIntervalSince(moved) > patience { files.cancel(id); return }
            }
        }
        defer { clock.cancel() }
        return await withCheckedContinuation { continuation in files.download(id, priority: 16) { continuation.resume(returning: $0) } }
    }

    /// `prefix`: the folder's path in an account export, for the files named.
    static func json(_ render: ExportMediaRender, prefix: String) -> [String: Any] {
        var object = json(render)
        guard !prefix.isEmpty else { return object }
        for key in ["photo", "file", "thumbnail"] { if let path = object[key] as? String { object[key] = prefix + path } }
        if var page = object["webpage"] as? [String: Any], let path = page["photo"] as? String { page["photo"] = prefix + path; object["webpage"] = page }
        return object
    }

    static func json(_ render: ExportMediaRender) -> [String: Any] {
        func file(_ src: String?, _ more: [String: Any?]) -> [String: Any] {
            guard let src else { return [:] }
            return more.compactMapValues { $0 }.merging(["file": src]) { $1 }
        }
        switch render {
        case let .photo(src, width, height): return src.map { ["photo": $0, "width": width, "height": height].compactMapValues { $0 as Any? } } ?? [:]
        case let .video(thumb, src, duration, width, height):
            return file(src, ["media_type": "video_file", "thumbnail": thumb, "duration": duration, "width": width, "height": height])
        case let .gif(thumb, src): return file(src, ["media_type": "animation", "thumbnail": thumb])
        case let .roundVideo(thumb, src, duration): return file(src, ["media_type": "video_message", "thumbnail": thumb, "duration": duration])
        case let .sticker(src, width, height, emoji): return file(src, ["media_type": "sticker", "sticker_emoji": emoji, "width": width, "height": height])
        case let .voice(src, status): return file(src, ["media_type": "voice_message", "status": status])
        case let .audio(src, title, status): return file(src, ["media_type": "audio_file", "title": title, "status": status])
        case let .file(src, thumb, title, status): return file(src, ["file_name": title, "status": status, "thumbnail": thumb])
        case let .contact(name, phone): return ["contact_information": ["first_name": name, "phone_number": phone]]
        case let .location(latitude, longitude, title, address):
            var place: [String: Any] = ["latitude": latitude, "longitude": longitude]
            if !title.isEmpty { place["title"] = title }
            if let address { place["address"] = address }
            return ["location_information": place]
        case let .poll(question, options, _, closed, _): return ["poll": ["question": question, "closed": closed, "answers": options.map { ["text": $0] }] as [String: Any]]
        case let .webpage(siteName, title, text, url, photo, _):
            let page = ["site_name": siteName, "title": title, "description": text, "url": url, "photo": photo].compactMapValues { $0 }
            return page.isEmpty ? [:] : ["webpage": page]
        case .unsupported: return [:]
        }
    }

    /// Pages of messages in a temporary file, so that a long chat does not have to fit in memory.
    private final class Spool {
        private let url: URL
        private let handle: FileHandle
        private var ranges: [(UInt64, Int)] = []
        private var end: UInt64 = 0
        private(set) var count = 0
        var pages: Int { ranges.count }

        init(in folder: URL?) throws {
            url = (folder ?? FileManager.default.temporaryDirectory).appendingPathComponent("alkugram-export-\(UUID().uuidString)")
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
            handle = try FileHandle(forUpdating: url)
        }

        func add(_ messages: [TDObject]) throws {
            guard !messages.isEmpty else { return }
            let data = try JSONSerialization.data(withJSONObject: messages.map(\.fields))
            try handle.seek(toOffset: end)
            try handle.write(contentsOf: data)
            ranges.append((end, data.count))
            end += UInt64(data.count)
            count += messages.count
        }

        func page(_ index: Int) throws -> [TDObject] {
            try handle.seek(toOffset: ranges[index].0)
            let data = try handle.read(upToCount: ranges[index].1) ?? Data()
            return (try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []).map(TDObject.init)
        }

        func remove() {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
        }
    }
}

// MARK: - The two windows

/// chat.export.loom and chat.export.progress.loom (ChatExportLoomLibrary, ExportProgressLoomLibrary).
@MainActor
public final class ChatExportLibrary {
    static let sizes = [10, 50, 100, 500, 1024, 2048, -1]
    let strings: Strings
    public var pickFolder: ((@escaping (String?) -> Void) -> Void)?
    public var pickDay: ((Date, @escaping (Date) -> Void) -> Void)?
    public var start: ((_ settings: ChatExport.Settings, _ encrypts: Bool) -> Void)?

    public init(strings: Strings) { self.strings = strings }

    static func folder(_ path: String?) -> Value { path.map { .record(["path": .string($0)]) } ?? .null }

    public func state(folder: String) -> [String: Value] { ["folder": Self.folder(folder), "sizes": .list(Self.sizes.map(Value.int))] }

    func day(_ date: Date) -> Value {
        let calendar = Calendar.current, start = calendar.startOfDay(for: date)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: strings.language)
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return .record(["start": .int(Int(start.timeIntervalSince1970)), "title": .string(formatter.string(from: start)),
                        "next": calendar.date(byAdding: .day, value: 1, to: start).map { .int(Int($0.timeIntervalSince1970)) } ?? .null])
    }

    public func installSettings(into libraries: LoomLibraries) {
        libraries.implementAction("chatExport.pickFolder") { [weak self] args, call in
            let event = args.first?.text ?? ""
            self?.pickFolder?({ if let path = $0 { call.send(event, [Self.folder(path)]) } })
            call.reply()
        }
        libraries.implementAction("chatExport.pickDay") { [weak self] args, call in
            defer { call.reply() }
            guard let self, args.count > 2 else { return }
            let event = args[0].text
            self.pickDay?(args[2].asDouble.map { Date(timeIntervalSince1970: $0) } ?? Date(), { call.send(event, [self.day($0)]) })
        }
        libraries.implementAction("chatExport.start") { [weak self] args, call in
            defer { call.reply() }
            guard let self, args.count > 4, let ids = args[0].asList, let size = args[1].asInt, let folder = args[2].asString, !folder.isEmpty else { return }
            let media = ids.reduce(into: ChatExport.Media()) { $0.formUnion(ChatExport.Media.ids[$1.text] ?? []) }
            self.start?(ChatExport.Settings(media: media, sizeLimit: size < 0 ? .max : Int64(size) << 20, folder: folder, from: args[3].asInt, until: args[4].asInt), args.count > 5 && args[5].isTruthy)
        }
    }

    static func state(_ update: ChatExport.Update, title: String, downloads: Bool) -> Value {
        var state: [String: Value] = ["ready": .bool(true), "peerTitle": .string(title), "downloadsMedia": .bool(downloads), "password": .bool(false), "phase": "preparing"]
        switch update {
        case .preparing: break
        case let .progress(processed, total, file, fraction):
            state["phase"] = "progress"
            state["processed"] = .int(processed)
            state["total"] = .int(total)
            state["media"] = file.map { .record(["name": .string($0), "fraction": .double(fraction)]) } ?? .null
        case let .encrypting(fraction):
            state["phase"] = "encrypting"
            state["fraction"] = .double(fraction)
        case .completed: state["phase"] = "completed"
        case .failed: state["phase"] = "failed"
        }
        return .record(LoomRecord(state))
    }

    public static func installProgress(_ export: ChatExport, into libraries: LoomLibraries) {
        libraries.implementSource("exportProgress.state") { _, _, update in
            export.observe { update(Self.state($0, title: export.title, downloads: !export.settings.media.isEmpty)) }
        }
        libraries.implementAction("exportProgress.cancel") { _, call in export.cancel(); call.reply() }
        libraries.implementAction("exportProgress.copyPassword") { _, call in call.reply() }
    }
}
