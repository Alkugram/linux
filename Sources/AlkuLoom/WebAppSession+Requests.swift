import AlkuCore
import Foundation
import TDClient

/// What a mini app asks for beyond its window (docs/bots.md): each of these is asked about in the app's own dialog, one
/// at a time, and nothing leaves this computer before that click.
extension WebAppSession {
    /// Runs a request with its dialogs; false when another one is open.
    private func alone(_ body: @escaping @MainActor () async -> Void) -> Bool {
        guard !busy else { return false }
        busy = true
        Task { @MainActor in
            await body()
            busy = false
        }
        return true
    }

    private var isGone: Bool { ended || apps.isLocked }

    /// Events of a page that is not a game; false when it is none of these.
    func request(_ event: String, _ data: [String: Any], _ sender: String) -> Bool {
        let id = data["req_id"] as? String
        func run(_ body: @escaping @MainActor () async -> Void) { if !alone(body) { refuse(event, data, to: sender) } }
        switch event {
        case "web_app_check_location": send("location_checked", ["available": apps.bots.openPlace != nil, "access_requested": false, "access_granted": false], to: sender)
        case "web_app_request_location": run { await self.location(sender) }
        case "web_app_read_text_from_clipboard": if let id { run { await self.clipboard(id, sender) } }
        case "web_app_request_file_download": run { await self.download(data, sender) }
        case "web_app_request_fullscreen": run { await self.fullscreen(sender) }
        case "web_app_exit_fullscreen": window.setFullscreen(false)
        case "web_app_share_to_story": run { await self.story(data) }
        case "web_app_set_emoji_status": run { await self.emojiStatus(data, sender) }
        case "web_app_request_emoji_status_access": run { await self.emojiAccess(sender) }
        case "web_app_send_prepared_message": run { await self.prepared(data, sender) }
        case "web_app_request_chat": if let id { run { await self.chat(id, sender) } }
        case "web_app_open_invoice":
            guard let slug = data["slug"] as? String, !slug.isEmpty else { return true }
            // The payment is Telegram's own window over the chats: the page learns how it ended, nothing else.
            guard let openInvoice = apps.openInvoice, !isPaying, !apps.isLocked else { send("invoice_closed", ["slug": slug, "status": "cancelled"], to: sender); return true }
            isPaying = true
            apps.showMain()
            openInvoice(slug) { [weak self] status in
                guard let self else { return }
                self.isPaying = false
                guard !self.ended else { return }
                self.send("invoice_closed", ["slug": slug, "status": status.rawValue], to: sender)
            }
        case "web_app_device_storage_save_key", "web_app_device_storage_get_key", "web_app_device_storage_clear": if let id { storage(event, data, id, sender) }
        case let name where name.hasPrefix("web_app_secure_storage_"): if let id { secrets(event, data, id, sender) }
        case "web_app_open_scan_qr_popup": run { await self.scan(data, sender) }
        case "web_app_close_scan_qr_popup": if scanning { scanning = false; apps.stopScan() }
        default: return false
        }
        return true
    }

    // MARK: Place, clipboard, files, screen

    /// There is no location service: the user picks the place on the map, then confirms that this bot gets it.
    private func location(_ sender: String) async {
        guard await ask(name, strings.filled("AlkuGram.Bot.App.Location", [name], fallback: "%@ asks where you are. You choose the place on the map."), ok: strings("AlkuGram.Bot.App.OpenMap", fallback: "Open Map")) else {
            send("location_requested", ["available": false], to: sender)
            return
        }
        apps.showMain()
        guard let place = await apps.bots.askLocation(name), !isGone else { send("location_requested", ["available": false], to: sender); return }
        send("location_requested", ["available": true, "latitude": place.latitude, "longitude": place.longitude, "altitude": NSNull(), "course": NSNull(), "speed": NSNull(), "horizontal_accuracy": NSNull(),
                                    "vertical_accuracy": NSNull(), "course_accuracy": NSNull(), "speed_accuracy": NSNull()], to: sender)
    }

    /// Asked every time: passwords go through the clipboard.
    private func clipboard(_ id: String, _ sender: String) async {
        guard await ask(name, strings.filled("AlkuGram.Bot.App.Clipboard", [name], fallback: "Give %@ the text you copied last?"), ok: strings("WebApp.Access.Allow", fallback: "Allow")) else {
            send("clipboard_text_received", ["req_id": id], to: sender)
            return
        }
        let text = await withCheckedContinuation { next in apps.readClipboard { next.resume(returning: $0) } }
        send("clipboard_text_received", ["req_id": id, "data": text ?? ""], to: sender)
    }

    private func download(_ data: [String: Any], _ sender: String) async {
        func answer(_ status: String) { send("file_download_requested", ["status": status], to: sender) }
        if Lockdown.rule(.riskyFiles) == .never { answer("cancelled"); Lockdown.tell?(strings("Lockdown.Blocked.FileDownloads")); return }
        guard let url = data["url"] as? String, let named = data["file_name"] as? String, let address = LinkAction.external(url), WebAppBridge.origin(address) != nil,
              let file = WebAppBridge.fileName(named),
              await apps.bots.request(TDObject("checkWebAppFileDownload", ["bot_user_id": request.bot, "file_name": named, "url": url])) != nil else { answer("cancelled"); return }
        let text = strings.filled("Webpage.ModalController.DownloadFileInfo", [name, file], fallback: "%1$@ wants to download %2$@. Files from Mini Apps can contain unsafe content.") + "\n\n" + BotActions.host(address)
        guard await ask(strings("Webpage.ModalController.DownloadFileFromMiniAppTitle", fallback: "Download File from Mini App?"), text, ok: strings("Webapp.Document.Download.OK", fallback: "Download")) else { answer("cancelled"); return }
        answer("downloading")
        guard let path = await window.download(address) else { apps.failedDownload(); return }
        defer { try? FileManager.default.removeItem(atPath: path) }
        if let saved = try? MediaViewer.saveToDownloads(path, name: file) { apps.saved(saved) } else { apps.failedDownload() }
    }

    /// A page over the whole screen could look like anything, so the first time is asked about; Escape leaves it.
    private func fullscreen(_ sender: String) async {
        if !mayFill { mayFill = await ask(name, strings.filled("AlkuGram.Bot.App.Fullscreen", [name], fallback: "Show %@ on the whole screen? Escape brings the window back."), ok: strings("WebApp.Fullscreen", fallback: "Fullscreen")) }
        guard mayFill, !isGone else { send("fullscreen_failed", ["error": "UNSUPPORTED"], to: sender); return }
        window.setFullscreen(true)
    }

    /// The picture or video opens in the story editor; the user posts it from there.
    private func story(_ data: [String: Any]) async {
        guard let compose = apps.composeStory, let url = data["media_url"] as? String, let address = LinkAction.external(url), WebAppBridge.origin(address) != nil,
              await ask(name, strings.filled("AlkuGram.Bot.App.Story", [name, BotActions.host(address)], fallback: "Open a picture or video from %2$@ in the story editor for %1$@? Nothing is posted yet."),
                        ok: strings("AlkuGram.Bot.App.Open", fallback: "Open")) else { return }
        guard let path = await window.download(address) else { apps.failedDownload(); return }
        guard let kind = WebAppBridge.mediaKind(path), !isGone else { try? FileManager.default.removeItem(atPath: path); apps.failedDownload(); return }
        // The editor goes by the ending; the file stays until the system clears its temporary folder.
        let named = path + "." + kind
        try? FileManager.default.moveItem(atPath: path, toPath: named)
        apps.showMain()
        compose(named, String((data["text"] as? String ?? "").prefix(2048)))
    }

    // MARK: The emoji status

    private func emojiStatus(_ data: [String: Any], _ sender: String) async {
        func failed(_ error: String) { send("emoji_status_failed", ["error": error], to: sender) }
        guard let emoji = (data["custom_emoji_id"] as? String).flatMap({ Int64($0) }), emoji != 0 else { failed("SUGGESTED_EMOJI_INVALID"); return }
        var until = 0
        if let value = data["duration"], !(value is NSNull) {
            guard let seconds = (value as? NSNumber)?.int64Value ?? (value as? String).flatMap({ Int64($0) }), seconds >= 0, seconds <= Int64(Int32.max) else { failed("DURATION_INVALID"); return }
            if seconds > 0 { until = Int(Date().timeIntervalSince1970) + Int(seconds) }
            if until > Int(Int32.max) { failed("DURATION_INVALID"); return }
        }
        guard let sticker = await apps.bots.request(TDObject("getCustomEmojiStickers", ["custom_emoji_ids": [String(emoji)]]))?.objects("stickers").first else { failed("SUGGESTED_EMOJI_INVALID"); return }
        let store = apps.account.store
        guard store.myId.flatMap({ store.users[$0]?.isPremium }) == true else {
            _ = await window.ask(name, strings("AlkuGram.Bot.App.EmojiPremium", fallback: "An emoji status needs Telegram Premium."), [strings("Modal.OK", fallback: "OK")])
            failed("USER_DECLINED")
            return
        }
        guard await ask(name, strings.filled("AlkuGram.Bot.App.Emoji", [name, sticker.string("emoji") ?? ""], fallback: "Set the emoji status %2$@ that %1$@ suggests?"), ok: strings("AlkuGram.Bot.App.Set", fallback: "Set")) else { failed("USER_DECLINED"); return }
        let status: [String: Any] = ["@type": "emojiStatus", "type": ["@type": "emojiStatusTypeCustomEmoji", "custom_emoji_id": String(emoji)] as [String: Any], "expiration_date": until]
        if await apps.bots.request(TDObject("setEmojiStatus", ["emoji_status": status])) != nil { send("emoji_status_set", nil, to: sender) } else { failed("SERVER_ERROR") }
    }

    private func emojiAccess(_ sender: String) async {
        let text = strings.filled("AlkuGram.Bot.App.EmojiAccess", [name], fallback: "Let %@ change your emoji status at any time, also when its app is closed?")
        var allowed = await ask(name, text, ok: strings("Webapp.EmojiStatus.Requested.Allow", fallback: "Allow"))
        if allowed { allowed = await apps.bots.request(TDObject("toggleBotCanManageEmojiStatus", ["bot_user_id": request.bot, "can_manage_emoji_status": true])) != nil }
        send("emoji_status_access_requested", ["status": allowed ? "allowed" : "cancelled"], to: sender)
    }

    // MARK: Messages and chats

    /// A message the bot prepared: the user chooses where it goes, and that choice sends it.
    private func prepared(_ data: [String: Any], _ sender: String) async {
        func failed(_ error: String) { send("prepared_message_failed", ["error": error], to: sender) }
        guard let id = data["id"] as? String, let message = await apps.bots.request(TDObject("getPreparedInlineMessage", ["bot_user_id": request.bot, "prepared_message_id": id])),
              let query = message.int("inline_query_id"), let result = message.object("result"), let resultId = result.string("id") else { failed("MESSAGE_EXPIRED"); return }
        let types = message.object("chat_types"), about = [result.string("title"), result.string("description")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        let text = strings.filled("AlkuGram.Bot.App.Prepared", [name], fallback: "%@ prepared a message for you to send. The chat you choose gets it at once.") + (about.isEmpty ? "" : "\n\n" + about.prefix(300))
        guard await ask(name, text, ok: strings("AlkuGram.Bot.App.ChooseChat", fallback: "Choose a Chat")) else { failed("USER_DECLINED"); return }
        var kinds: PeerPickerRequest.Kinds = []
        if types?.bool("allow_user_chats") == true { kinds.formUnion([.users, .me]) }
        if types?.bool("allow_bot_chats") == true { kinds.insert(.bots) }
        if types?.bool("allow_group_chats") == true { kinds.insert(.groups) }
        if types?.bool("allow_channel_chats") == true { kinds.insert(.channels) }
        var pick = PeerPickerRequest(source: .chats, kinds: kinds)
        pick.canPost = true
        apps.showMain()
        guard let peer = await apps.bots.pickers.pickOne(pick), !isGone, let chat = await apps.bots.pickers.chat(for: peer) else { failed("USER_DECLINED"); return }
        var sending = TDObject("sendInlineQueryResultMessage", ["chat_id": chat, "query_id": String(query), "result_id": resultId, "hide_via_bot": false])
        SendOptions().apply(to: &sending)
        if await apps.bots.request(sending) != nil { send("prepared_message_sent", nil, to: sender) } else { failed("MESSAGE_SEND_FAILED") }
    }

    /// The same as the keys of a keyboard that ask for people, a chat or a new bot, with the same dialogs.
    private func chat(_ id: String, _ sender: String) async {
        var shared = false
        if let object = await apps.bots.request(TDObject("getPreparedKeyboardButton", ["bot_user_id": request.bot, "prepared_button_id": id])) {
            apps.showMain()
            shared = await apps.bots.answerRequest(ReplyMarkup.Button(object).action, source: ["@type": "keyboardButtonSourceWebApp", "bot_user_id": request.bot, "prepared_button_id": id], bot: request.bot, name: name) ?? false
        }
        send(shared ? "requested_chat_sent" : "requested_chat_failed", ["req_id": id], to: sender)
    }

    // MARK: DeviceStorage

    /// The app's own texts in this bot's folder, at most 5 MB, gone with the account.
    private func storage(_ event: String, _ data: [String: Any], _ id: String, _ sender: String) {
        func failed(_ error: String) { send("device_storage_failed", ["req_id": id, "error": error], to: sender) }
        let file = apps.folder.appendingPathComponent(String(request.bot), isDirectory: true).appendingPathComponent("storage.json")
        if event == "web_app_device_storage_clear" {
            try? FileManager.default.removeItem(at: file)
            send("device_storage_cleared", ["req_id": id], to: sender)
            return
        }
        guard let key = data["key"] as? String, !key.isEmpty else { failed("KEY_INVALID"); return }
        var kept = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))) ?? [:]
        if event == "web_app_device_storage_get_key" {
            send("device_storage_key_received", ["req_id": id, "value": kept[key] ?? NSNull()], to: sender)
            return
        }
        guard let value = data["value"], value is String || value is NSNull else { failed("VALUE_INVALID"); return }
        kept[key] = value as? String
        guard kept.reduce(0, { $0 + $1.key.utf8.count + $1.value.utf8.count }) <= 5 << 20 else { failed("QUOTA_EXCEEDED"); return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(kept).write(to: file, options: .atomic)
            send("device_storage_key_saved", ["req_id": id], to: sender)
        } catch { failed("UNKNOWN_ERROR") }
    }

    // MARK: Games

    /// "share_score": the game's message goes on to the chosen chats with the user's score; "share_game": its link.
    func game(_ event: String) {
        _ = alone { [self] in
            let bots = apps.bots
            var pick = PeerPickerRequest(ok: strings("Modal.Send", fallback: "Send"), source: .chats)
            pick.canPost = true
            pick.limit = event == "share_score" ? 0 : 1
            switch event {
            case "share_score":
                guard request.message != 0 else { return }
                guard await ask(name, strings.filled("AlkuGram.Bot.App.Score", [request.title], fallback: "Share your score in “%@”? You choose the chats."), ok: strings("AlkuGram.Bot.App.ChooseChat", fallback: "Choose a Chat")) else { return }
                apps.showMain()
                for peer in await bots.pickers.pick(pick) ?? [] {
                    guard !apps.isLocked, let chat = await bots.pickers.chat(for: peer) else { continue }
                    let content: [String: Any] = ["@type": "inputMessageForwarded", "from_chat_id": request.chat, "message_id": request.message, "in_game_share": true, "replace_video_start_timestamp": false, "new_video_start_timestamp": 0]
                    if await bots.request(SendOptions().message(content, to: chat)) == nil { apps.modals.toast(strings("UnknownError", fallback: "An error occurred, please try again later.")) }
                }
            default:
                guard let user = apps.account.store.users[request.bot]?.username, !user.isEmpty, !request.app.isEmpty else { return }
                apps.showMain()
                guard let peer = await bots.pickers.pickOne(pick), let chat = await bots.pickers.chat(for: peer) else { return }
                // Only fills the field; the user sends.
                bots.openChat(chat, "https://t.me/\(user)?game=\(request.app)")
            }
        }
    }
}

extension WebAppBridge {
    /// The last part of a page's file name, without what hides its ending or leaves the folder.
    static func fileName(_ name: String) -> String? {
        let hidden = CharacterSet.controlCharacters.union(.init(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}/\\"))
        let last = name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        var safe = String(String.UnicodeScalarView(last.unicodeScalars.filter { !hidden.contains($0) })).trimmingCharacters(in: .whitespaces)
        while safe.first == "." { safe.removeFirst() }
        guard !safe.isEmpty else { return nil }
        guard safe.utf8.count > 200 else { return safe }
        let ending = (safe as NSString).pathExtension
        return safe.prefix(40) + (ending.isEmpty ? "" : "." + ending.prefix(10))
    }

    /// "jpg", "png", "webp" or "mp4" by a file's first bytes.
    static func mediaKind(_ path: String) -> String? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        let head = [UInt8]((try? file.read(upToCount: 12)) ?? Data())
        guard head.count == 12 else { return nil }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if head[0..<4].elementsEqual("RIFF".utf8), head[8..<12].elementsEqual("WEBP".utf8) { return "webp" }
        return head[4..<8].elementsEqual("ftyp".utf8) ? "mp4" : nil
    }
}
