import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// Files, stickers, GIFs, downloads and the player.
@MainActor
enum McpWriteMedia {
    nonisolated static let group = McpToolGroup(changes: [
        "send_file": sendFile, "qr_code": qrCode, "send_sticker": sendSticker, "send_custom_emoji": sendCustomEmoji, "saved_stickers": saved, "save_media": save,
        "add_sticker_set": addSet, "remove_sticker_set": removeSet, "reorder_sticker_sets": reorder, "my_sticker_sets": ownSets, "profile_music": music,
        "download_control": download, "player_control": player,
    ])

    // MARK: Files

    static func sendFile(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), file = try change.file(), wanted = change.arguments.text("as")
        let caption = change.arguments.has("caption") ? FormattedText(try change.text("caption", limit: 1024, required: false) ?? "").readingMarkdown.trimmed : FormattedText()
        let (options, more) = try await McpWriteMessages.options(change, chat)
        // Only its header is read, from the file that was checked: what goes is the copy below.
        let isPhoto = ["jpg", "jpeg", "png", "webp"].contains(file.type), isVideo = ["mp4", "m4v", "mov"].contains(file.type)
        switch wanted {
        case "photo": guard isPhoto else { throw McpError("A photo is a JPEG, PNG or WEBP file.") }
        case "video": guard isVideo else { throw McpError("A video is an MP4 or MOV file.") }
        case "voice": guard ["ogg", "oga", "opus"].contains(file.type) else { throw McpError("A voice message is an OGG file with Opus sound.") }
        default: break
        }
        let kind = wanted ?? (isPhoto ? "photo" : isVideo ? "video" : "document")
        let names = ["photo": alkuL("фото", "a photo"), "video": alkuL("видео", "a video"), "voice": alkuL("голосовое сообщение", "a voice message"), "document": alkuL("файл", "a file")]
        let approved = try await change.confirm(alkuL("Отправить файл от вашего имени?", "Send a File as You?"), alkuL("Отправить", "Send"), chats: [chat], [change.to(chat)] + more + change.about(file) + [McpChange.fact("Как", "As", names[kind] ?? "")],
                                                text: change.arguments.text("caption") ?? "", header: alkuL("Подпись", "Caption"), note: caption.isEmpty ? "" : McpWriteMessages.formatting)
        let batches: [[[String: Any]]] = try await mcpInBackground {
            let path = try file.copy()
            guard let ready = OutgoingFile(path: path) else { throw McpError("The file can't be read.") }
            if kind == "voice" {
                guard ready.duration > 0 else { throw McpError("There is no sound in this file.") }
                var content = Account.voiceContent(path: path, duration: Double(ready.duration), waveform: Data())
                if !caption.isEmpty { content["caption"] = caption.td }
                return [[content]]
            }
            if kind == "photo", ready.kind != .photo { throw McpError("This picture can't be sent as a photo: pass as document.") }
            if kind == "video", ready.kind != .video { throw McpError("This video can't be sent as a video: pass as document.") }
            var media = OutgoingMedia([ready])
            media.asMedia = kind != "document"
            media.caption = caption
            return media.batches()
        }
        guard let content = batches.first?.first, batches.count == 1 else { throw McpError("The file can't be sent.") }
        return McpWriteMessages.answer(change, try await approved.deliver(content, to: chat, options), chat, ["sent": file.name, "as": kind, "bytes": file.size])
    }

    static func qrCode(_ change: McpChange) async throws -> Any {
        let chat = change.arguments.has("chat") ? try await change.chat() : try await change.reader.chat("me")
        var link = change.arguments.text("link") ?? "", of: Int64?
        guard link.isEmpty != !change.arguments.has("of") else { throw McpError("Pass either link or of.") }
        if change.arguments.has("of") {
            let id = try await change.chat("of")
            guard let name = change.reader.username(id) else { throw McpError("“\(change.reader.title(id))” has no username. For a private group make a link with invite_link first.") }
            link = "https://t.me/" + name
            of = id
        }
        if link.hasPrefix("@") { link = "https://t.me/" + link.dropFirst() }
        let scheme = link.prefix { $0 != ":" }.lowercased()
        guard ["https", "http", "tg", "mailto"].contains(scheme) || link.hasPrefix("t.me/"), !link.contains(where: \.isWhitespace), link.utf8.count <= 1000 else { throw McpError("link is an https, t.me, tg:// or mailto link, or an @username.") }
        // Whoever scans a sign-in link lets a device into the account.
        guard !link.lowercased().contains("login?token") else { throw McpError("Sign-in links are left to the user.") }
        guard let code = QRCode.encode(link) else { throw McpError("The link is too long for a code.") }
        let caption = FormattedText(try change.text("caption", limit: 1024, required: false) ?? "").readingMarkdown.trimmed, (options, more) = try await McpWriteMessages.options(change, chat)
        let approved = try await change.confirm(alkuL("Отправить QR-код от вашего имени?", "Send a QR Code as You?"), alkuL("Отправить", "Send"), chats: [chat] + (of.map { [$0] } ?? []), [change.to(chat)] + more + [McpChange.fact("Ссылка в коде", "The link in it", link)], text: change.arguments.text("caption") ?? "", header: alkuL("Подпись", "Caption"))
        let content: [String: Any] = try await mcpInBackground {
            guard let path = picture(code), let file = OutgoingFile(path: path) else { throw McpError("The code can't be drawn.") }
            var media = OutgoingMedia([file])
            media.caption = caption
            return media.batches().first?.first ?? [:]
        }
        _ = try await approved.deliver(content, to: chat, options)
        return ["sent": true, "chat": change.reader.json(chat), "link": link]
    }

    /// Black on white with the quiet zone a code needs.
    nonisolated static func picture(_ code: QRCode) -> String? {
        let cells = code.size + 8, cell = max(1, 1000 / cells), side = cells * cell
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side where code[x / cell - 4, y / cell - 4] { for part in 0..<3 { pixels[(y * side + x) * 4 + part] = 0 } }
        }
        return PhotoPicture(pixels: pixels, width: side, height: side).flatMap { OutgoingFile.cover($0, PhotoEdit()) }
    }

    // MARK: Stickers

    private static let regular = ["@type": "stickerTypeRegular"], custom = ["@type": "stickerTypeCustomEmoji"]

    static func content(sticker: TDObject) -> [String: Any] {
        ["@type": "inputMessageSticker", "sticker": ["@type": "inputSticker", "sticker": fileId(sticker.object("sticker")), "width": sticker.int("width") ?? 512, "height": sticker.int("height") ?? 512] as [String: Any], "emoji": sticker.string("emoji") ?? ""]
    }

    private static func fileId(_ file: TDObject?) -> [String: Any] { ["@type": "inputFileId", "id": file?.int("id") ?? 0] }

    static func sendSticker(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), emoji = change.arguments.text("emoji") ?? ""
        var found = try await change.read("getStickers", ["sticker_type": regular, "query": emoji, "limit": 20, "chat_id": chat]).objects("stickers")
        if found.isEmpty { found = try await change.read("searchStickers", ["sticker_type": regular, "emojis": emoji, "query": "", "input_language_codes": [String](), "offset": 0, "limit": 20]).objects("stickers") }
        guard let sticker = found.first else { throw McpError("There is no sticker for \(McpText.line(emoji, limit: 20)).") }
        let set = sticker.string("set_id") ?? sticker.int("set_id").map(String.init) ?? "0", title = try? await change.read("getStickerSet", ["set_id": set]).string("title")
        let approved = try await change.confirm(alkuL("Отправить стикер от вашего имени?", "Send a Sticker as You?"), alkuL("Отправить", "Send"), chats: [chat], [change.to(chat), McpChange.fact("Стикер", "Sticker", [sticker.string("emoji") ?? emoji, title.map { alkuL("из набора «\($0)»", "from “\($0)”") } ?? ""].filter { !$0.isEmpty }.joined(separator: " "))])
        return McpWriteMessages.answer(change, try await approved.deliver(content(sticker: sticker), to: chat), chat, ["sent": sticker.string("emoji") ?? emoji])
    }

    static func setName(_ reference: String) throws -> String {
        let name = reference.split(whereSeparator: { "/?=".contains($0) }).last.map(String.init) ?? ""
        guard name.range(of: "^[A-Za-z0-9_]{1,64}$", options: .regularExpression) != nil else { throw McpError("“\(McpText.line(reference))” isn't a set's short name or link.") }
        return name
    }

    static func set(_ change: McpChange, _ argument: String) async throws -> TDObject {
        guard let reference = change.arguments.text(argument) else { throw McpError("\(argument) is required.") }
        return try await change.read("searchStickerSet", ["name": setName(reference), "ignore_cache": false])
    }

    static func id(_ set: TDObject) -> String { set.string("id") ?? String(set.int("id") ?? 0) }
    static func isEmoji(_ set: TDObject) -> Bool { set.object("sticker_type")?.type == "stickerTypeCustomEmoji" }
    static func link(_ set: TDObject) -> String { "https://t.me/\(isEmoji(set) ? "addemoji" : "addstickers")/\(set.string("name") ?? "")" }
    static func about(_ set: TDObject) -> McpChange.Fact { McpChange.fact("Набор", "Set", "\(set.string("title") ?? "") · \(link(set))") }

    static func sendCustomEmoji(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), set = try await set(change, "set"), wanted = (change.arguments.text("emoji") ?? "").filter { !$0.isWhitespace }
        guard isEmoji(set) else { throw McpError("“\(set.string("title") ?? "")” is a sticker set, not a custom emoji set.") }
        guard (1...50).contains(wanted.count) else { throw McpError("emoji is 1 to 50 emoji.") }
        let stickers = set.objects("stickers"), lead = try change.text("text", limit: 2000, required: false)
        func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{FE0F}", with: "") }
        var text = lead.map { $0 + " " } ?? "", entities: [TDObject] = []
        for emoji in wanted {
            guard let sticker = stickers.first(where: { plain($0.string("emoji") ?? "") == plain(String(emoji)) }), let id = sticker.object("full_type").flatMap({ $0.string("custom_emoji_id") ?? $0.int("custom_emoji_id").map(String.init) }) else {
                throw McpError("The set has no \(emoji). It has: \(Set(stickers.compactMap { $0.string("emoji") }).sorted().prefix(60).joined()).")
            }
            entities.append(TDObject("textEntity", ["offset": text.utf16.count, "length": String(emoji).utf16.count, "type": ["@type": "textEntityTypeCustomEmoji", "custom_emoji_id": id] as [String: Any]]))
            text += String(emoji)
        }
        let approved = try await change.confirm(alkuL("Отправить от вашего имени?", "Send as You?"), alkuL("Отправить", "Send"), chats: [chat], [change.to(chat), about(set)], text: text, header: alkuL("Текст сообщения", "The message"))
        let sent = try await approved.deliver(["@type": "inputMessageText", "text": ["@type": "formattedText", "text": text, "entities": entities.map(\.fields)] as [String: Any]], to: chat)
        return McpWriteMessages.answer(change, sent, chat, ["sent": text, "emoji": wanted.count])
    }

    static func addSet(_ change: McpChange) async throws -> Any {
        let set = try await set(change, "name"), isInstalled = set.bool("is_installed") && !set.bool("is_archived")
        let result: [String: Any] = ["added": set.string("title") ?? "", "name": set.string("name") ?? "", "count": set.objects("stickers").count, "already_installed": isInstalled]
        if isInstalled { return result }
        let approved = try await change.confirm(alkuL("Добавить набор?", "Add the Set?"), alkuL("Добавить", "Add"), chats: [], [about(set), McpChange.fact("Стикеров", "Stickers", String(set.objects("stickers").count))])
        try await approved.send("changeStickerSet", ["set_id": id(set), "is_installed": true, "is_archived": false])
        return result
    }

    static func removeSet(_ change: McpChange) async throws -> Any {
        let set = try await set(change, "name"), isArchiving = change.arguments.flag("archive"), name = set.string("name") ?? ""
        guard set.bool("is_installed") || set.bool("is_archived") else { throw McpError("The user doesn't have this set.") }
        let approved = try await change.confirm(isArchiving ? alkuL("Убрать набор в архив?", "Archive the Set?") : alkuL("Удалить набор?", "Remove the Set?"), isArchiving ? alkuL("В архив", "Archive") : alkuL("Удалить", "Remove"), isDestructive: !isArchiving, chats: [], [about(set)])
        try await approved.send("changeStickerSet", ["set_id": id(set), "is_installed": false, "is_archived": isArchiving])
        return [isArchiving ? "archived" : "removed": name]
    }

    static func reorder(_ change: McpChange) async throws -> Any {
        let type = change.arguments.flag("emoji") ? custom : regular, all = try await change.read("getInstalledStickerSets", ["sticker_type": type]).objects("sets")
        var first: [TDObject] = []
        for reference in change.arguments.texts("order") {
            let plain = McpTitles.plain(reference), name = (try? setName(reference))?.lowercased()
            guard let found = all.first(where: { $0.string("name")?.lowercased() == name || McpTitles.plain($0.string("title") ?? "") == plain }) else { throw McpError("The user has no set “\(McpText.line(reference))”: sticker_sets has them.") }
            if !first.contains(where: { id($0) == id(found) }) { first.append(found) }
        }
        guard !first.isEmpty else { throw McpError("order is a list of sets.") }
        let order = first + all.filter { set in !first.contains { id($0) == id(set) } }
        func listed(_ sets: [TDObject]) -> [[String: Any]] { sets.map { ["title": $0.string("title") ?? "", "name": $0.string("name") ?? ""] } }
        if order.map(id) == all.map(id) { return ["sets": listed(all), "note": "They are already in this order."] }
        let approved = try await change.confirm(alkuL("Переставить наборы?", "Reorder the Sets?"), alkuL("Переставить", "Reorder"), chats: [], [McpChange.fact("Сверху будут", "On top", first.map { $0.string("title") ?? "" }.joined(separator: "\n"))])
        try await approved.send("reorderInstalledStickerSets", ["sticker_type": type, "sticker_set_ids": order.map(id)])
        return ["sets": listed(order)]
    }

    static func ownSets(_ change: McpChange) async throws -> Any {
        let action = change.arguments.text("action") ?? "list", all = try await change.read("getOwnedStickerSets", ["offset_sticker_set_id": 0, "limit": 100]).objects("sets")
        func json(_ set: TDObject) -> [String: Any] { ["title": set.string("title") ?? "", "short_name": set.string("name") ?? "", "stickers": set.int("size") ?? Int64(set.objects("stickers").count), "kind": isEmoji(set) ? "emoji" : "stickers", "link": link(set)] }
        if action == "list" { return ["sets": all.map(json), "note": "create makes a set from one image, add puts more in; images are 512×512 PNG or WEBP for stickers, 100×100 for emoji."] }
        func sticker() throws -> (file: McpFile, emojis: String) {
            let emojis = String((change.arguments.text("emoji") ?? "🙂").filter { !$0.isWhitespace }.prefix(20))
            return (try change.file(types: ["png", "webp"], limit: 512 << 10), emojis)
        }
        func new(_ path: String, _ emojis: String) -> [String: Any] { ["@type": "newSticker", "sticker": ["@type": "inputFileLocal", "path": path], "format": ["@type": "stickerFormatWebp"], "emojis": emojis, "keywords": [String]()] }
        if action == "create" {
            let title = try change.text("title", limit: 64) ?? "", isEmoji = change.arguments.text("kind") == "emoji", (file, emojis) = try sticker()
            let name: String
            if let given = change.arguments.text("short_name") { name = try setName(given) } else { name = try await change.read("getSuggestedStickerSetName", ["title": title]).string("text") ?? "" }
            let approved = try await change.confirm(alkuL("Создать публичный набор?", "Create a Public Set?"), alkuL("Создать", "Create"), isDestructive: false, chats: [], [McpChange.fact("Название", "Title", title), McpChange.fact("Ссылка", "Link", "t.me/\(isEmoji ? "addemoji" : "addstickers")/\(name)")] + change.about(file) + [McpChange.fact("Эмодзи", "Emoji", emojis)])
            let path = try await mcpInBackground { try file.copy() }
            let set = try await approved.send("createNewStickerSet", ["user_id": 0, "title": title, "name": name, "sticker_type": isEmoji ? custom : regular, "needs_repainting": false, "stickers": [new(path, emojis)], "source": ""])
            return json(set)
        }
        let wanted = (change.arguments.text("set") ?? "").lowercased(), short = (try? setName(wanted)) ?? wanted
        guard let set = all.first(where: { $0.string("name")?.lowercased() == short || $0.string("title")?.lowercased() == wanted }) else { throw McpError("set is the short name or title of one of the user's sets: \(all.isEmpty ? "there are none yet" : all.compactMap { $0.string("title") }.joined(separator: ", ")).") }
        let name = set.string("name") ?? ""
        switch action {
        case "add":
            let (file, emojis) = try sticker()
            let approved = try await change.confirm(alkuL("Добавить стикер в набор?", "Add a Sticker to the Set?"), alkuL("Добавить", "Add"), isDestructive: false, chats: [], [about(set)] + change.about(file) + [McpChange.fact("Эмодзи", "Emoji", emojis)])
            let path = try await mcpInBackground { try file.copy() }
            try await approved.send("addStickerToSet", ["user_id": 0, "name": name, "sticker": new(path, emojis)])
            return json(set).merging(["stickers": (set.int("size") ?? 0) + 1]) { $1 }
        case "rename":
            let title = try change.text("title", limit: 64) ?? ""
            let approved = try await change.confirm(alkuL("Переименовать набор?", "Rename the Set?"), alkuL("Переименовать", "Rename"), isDestructive: false, chats: [], [about(set), McpChange.fact("Новое название", "New title", title)])
            try await approved.send("setStickerSetTitle", ["name": name, "title": title])
            return json(set).merging(["title": title]) { $1 }
        default:
            let approved = try await change.confirm(alkuL("Удалить набор навсегда?", "Delete the Set for Good?"), alkuL("Удалить", "Delete"), chats: [], [about(set), McpChange.fact("Стикеров", "Stickers", String(set.int("size") ?? 0))], note: alkuL("Он пропадёт у всех, кто его добавил.", "Everyone who added it loses it."))
            try await approved.send("deleteStickerSet", ["name": name])
            return ["deleted": name]
        }
    }

    // MARK: Favourites and GIFs

    static func saved(_ change: McpChange) async throws -> Any {
        let list = change.arguments.text("list") ?? "favorites"
        if change.arguments.flag("clear") {
            guard list == "recent" else { throw McpError("Only the recent list can be cleared; remove favorites or GIFs one by one.") }
            let approved = try await change.confirm(alkuL("Очистить недавние стикеры?", "Clear Recent Stickers?"), alkuL("Очистить", "Clear"), isDestructive: true, chats: [])
            try await approved.send("clearRecentStickers", ["is_attached": false])
            return ["cleared": "recent"]
        }
        let found: [TDObject]
        switch list {
        case "gifs": found = try await change.read("getSavedAnimations").objects("animations")
        case "recent": found = try await change.read("getRecentStickers", ["is_attached": false]).objects("stickers")
        default: found = try await change.read("getFavoriteStickers").objects("stickers")
        }
        let listed = found.enumerated().map { index, item -> [String: Any] in
            var json: [String: Any] = ["index": index + 1, "animated": list == "gifs" || item.object("format").map { $0.type != "stickerFormatWebp" } ?? false]
            if let emoji = item.string("emoji"), !emoji.isEmpty { json["emoji"] = emoji }
            return json
        }
        let isRemoving = change.arguments.flag("remove"), sends = change.arguments.has("chat")
        guard isRemoving || sends else { return ["list": list, "count": found.count, "items": Array(listed.prefix(change.arguments.number("limit", 50))), "note": "Pass index with chat to send one, or with remove true to take it out of the list."] }
        guard !(isRemoving && sends) else { throw McpError("Pass either chat or remove.") }
        guard let index = change.arguments.number("index"), found.indices.contains(index - 1) else { throw McpError("index is a number from the list, 1 to \(found.count).") }
        let item = found[index - 1], isGif = list == "gifs", what = McpChange.fact(isGif ? "GIF" : "Стикер", isGif ? "GIF" : "Sticker", "№ \(index)" + (item.string("emoji").map { " " + $0 } ?? "") + alkuL(isGif ? " из сохранённых GIF" : list == "recent" ? " из недавних" : " из избранных", isGif ? " of the saved GIFs" : list == "recent" ? " of the recent ones" : " of the favorites"))
        let file = fileId(item.object(isGif ? "animation" : "sticker"))
        if isRemoving {
            let approved = try await change.confirm(alkuL("Убрать из списка?", "Remove from the List?"), alkuL("Убрать", "Remove"), isDestructive: true, chats: [], [what])
            switch list {
            case "gifs": try await approved.send("removeSavedAnimation", ["animation": file])
            case "recent": try await approved.send("removeRecentSticker", ["is_attached": false, "sticker": file])
            default: try await approved.send("removeFavoriteSticker", ["sticker": file])
            }
            return ["removed": listed[index - 1], "list": list]
        }
        let chat = try await change.chat()
        let approved = try await change.confirm(isGif ? alkuL("Отправить GIF от вашего имени?", "Send a GIF as You?") : alkuL("Отправить стикер от вашего имени?", "Send a Sticker as You?"), alkuL("Отправить", "Send"), chats: [chat], [change.to(chat), what])
        let content: [String: Any] = isGif ? ["@type": "inputMessageAnimation", "animation": ["@type": "inputAnimation", "animation": file, "duration": item.int("duration") ?? 0, "width": item.int("width") ?? 0, "height": item.int("height") ?? 0] as [String: Any]] : self.content(sticker: item)
        _ = try await approved.deliver(content, to: chat)
        return ["sent": listed[index - 1], "chat": change.reader.json(chat)]
    }

    static func save(_ change: McpChange) async throws -> Any {
        let (chat, number, _, message) = try await change.target(), isGif = change.arguments.text("as") == "gif", isRemoving = change.arguments.flag("remove"), content = message.object("content")
        guard content?.type == (isGif ? "messageAnimation" : "messageSticker"), let media = isGif ? content?.object("animation")?.object("animation") : content?.object("sticker")?.object("sticker") else { throw McpError("Message \(number) has no \(isGif ? "GIF" : "sticker").") }
        let place = isGif ? "saved GIFs" : "favorite stickers", shown = McpChange.fact("Куда", "Where", isGif ? alkuL("сохранённые GIF", "saved GIFs") : alkuL("избранные стикеры", "favorite stickers"))
        let approved = try await change.confirm(isRemoving ? alkuL("Убрать из сохранённого?", "Remove from Saved?") : alkuL("Сохранить?", "Save It?"), isRemoving ? alkuL("Убрать", "Remove") : alkuL("Сохранить", "Save"), chats: [chat], [change.place(chat), change.about(message), shown])
        try await approved.send((isRemoving ? "remove" : "add") + (isGif ? "SavedAnimation" : "FavoriteSticker"), [isGif ? "animation" : "sticker": fileId(media)])
        return ["message_id": number, isRemoving ? "removed_from" : "saved_to": place]
    }

    static func music(_ change: McpChange) async throws -> Any {
        guard let me = change.store.myId else { throw McpError("AlkuGram is still connecting.") }
        func songs(_ limit: Int) async throws -> TDObject { try await change.read("getUserProfileAudios", ["user_id": me, "offset": 0, "limit": limit]) }
        func name(_ audio: TDObject?) -> String { [audio?.string("performer"), audio?.string("title")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " – ") }
        guard change.arguments.has("chat") || change.arguments.has("message_id") else {
            let found = try await songs(1)
            return ["top": found.objects("audios").first.map(name) as Any? ?? NSNull(), "count": found.int("total_count") ?? 0, "note": "Pass chat and message_id of a music file to add it."]
        }
        let (chat, number, _, message) = try await change.target(), isRemoving = change.arguments.flag("remove")
        guard let audio = message.object("content")?.object("audio"), let file = audio.object("audio")?.int("id") else { throw McpError("Message \(number) has no music.") }
        let approved = try await change.confirm(isRemoving ? alkuL("Убрать музыку из профиля?", "Take the Music off Your Profile?") : alkuL("Добавить музыку в профиль?", "Add the Music to Your Profile?"), isRemoving ? alkuL("Убрать", "Remove") : alkuL("Добавить", "Add"), chats: [chat],
                                                [McpChange.fact("Трек", "Track", name(audio))], note: isRemoving ? "" : alkuL("Его увидят все, кому открыт ваш профиль.", "Everyone who may open your profile sees it."))
        if isRemoving { try await approved.send("removeProfileAudio", ["file_id": file]) } else { try await approved.send("addProfileAudio", ["audio": ["@type": "inputAudio", "audio": ["@type": "inputFileId", "id": file] as [String: Any], "duration": audio.int("duration") ?? 0, "title": audio.string("title") ?? "", "performer": audio.string("performer") ?? ""] as [String: Any]]) }
        return [isRemoving ? "removed" : "added": name(audio)]
    }

    // MARK: Downloads and the player

    static func download(_ change: McpChange) async throws -> Any {
        let (chat, number, id, message) = try await change.target(), command = change.arguments.text("command") ?? ""
        let running = try await change.read("searchFileDownloads", ["query": "", "only_active": true, "only_completed": false, "offset": "", "limit": 100]).objects("files")
        guard let item = running.first(where: { $0.object("message")?.int("id") == id && $0.object("message")?.int("chat_id") == chat }), let file = item.int("file_id") else { throw McpError("Message \(number) isn't downloading: downloads lists what is.") }
        let words = ["pause": (alkuL("Приостановить загрузку?", "Pause the Download?"), alkuL("Приостановить", "Pause")), "resume": (alkuL("Продолжить загрузку?", "Resume the Download?"), alkuL("Продолжить", "Resume")), "cancel": (alkuL("Отменить загрузку?", "Cancel the Download?"), alkuL("Отменить загрузку", "Cancel Download"))][command]!
        let approved = try await change.confirm(words.0, words.1, chats: [chat], [change.place(chat), change.about(message)])
        if command == "cancel" { try await approved.send("removeFileFromDownloads", ["file_id": file, "delete_from_cache": false]) } else { try await approved.send("toggleDownloadIsPaused", ["file_id": file, "is_paused": command == "pause"]) }
        return ["state": ["pause": "paused", "resume": "downloading", "cancel": "cancelled"][command]!]
    }

    static func player(_ change: McpChange) async throws -> Any {
        let command = change.arguments.text("command") ?? ""
        var fields: [String: Any] = ["command": command]
        if command == "seek" { guard let seconds = change.arguments.decimal("seconds"), seconds >= 0 else { throw McpError("seek needs seconds.") }; fields["seconds"] = seconds }
        if command == "speed" { guard let speed = change.arguments.decimal("speed"), [0.5, 1, 1.5, 2].contains(speed) else { throw McpError("speed is 0.5, 1, 1.5 or 2.") }; fields["speed"] = speed }
        let names = ["play": alkuL("играть", "play"), "pause": alkuL("пауза", "pause"), "toggle": alkuL("пауза или дальше", "pause or go on"), "next": alkuL("следующий трек", "the next track"), "previous": alkuL("предыдущий трек", "the previous track"), "seek": alkuL("перейти к \(Int(change.arguments.decimal("seconds") ?? 0)) с", "go to \(Int(change.arguments.decimal("seconds") ?? 0)) s"), "speed": alkuL("скорость \(change.arguments.decimal("speed") ?? 1)", "speed \(change.arguments.decimal("speed") ?? 1)")]
        let approved = try await change.confirm(alkuL("Управлять плеером?", "Control the Player?"), alkuL("Выполнить", "Do It"), chats: [], [McpChange.fact("Команда", "Command", names[command] ?? command)])
        var now = try await approved.perform("player_control", fields)
        // What plays from a closed chat stays unnamed.
        if let chat = now.removeValue(forKey: "chat") as? Int64, change.access.isClosed(chat) { now["title"] = nil }
        return now
    }
}
