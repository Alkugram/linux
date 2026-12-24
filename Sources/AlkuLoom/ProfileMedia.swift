import AlkuCore
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// The libraries of the profile's documents: what they draw (their `state` sources) and what their clicks do.
extension ProfileLibrary {
    /// The catalog libraries the profile's documents import.
    public static let libraryNames = ["profile", "peerRows", "peerActions", "peerEdit", "peerIdentity", "peerMediaPhotos", "peerMediaList", "peerMediaGifts", "media", "navigate",
                                      "groupMembers", "groupsInCommon", "similarChannels", "similarBots", "ui", "motion"]

    public func install(into libraries: LoomLibraries) {
        for name in ["profile.state", "peerEdit.state", "peerMediaPhotos.state", "peerMediaList.state", "media.audio", "groupMembers.state",
                     "groupsInCommon.state", "similarChannels.state", "similarBots.state"] {
            libraries.implementSource(name) { [weak self] _, _, emit in
                guard let self else { return {} }
                let id = UUID()
                self.sources[name, default: [:]][id] = emit
                emit(self.record(name))
                return { [weak self] in self?.sources[name]?[id] = nil }
            }
        }
        func action(_ name: String, _ body: @escaping (ProfileLibrary, [Value]) -> Void) {
            libraries.implementAction(name) { [weak self] args, call in
                if let self { body(self, args) }
                call.reply()
            }
        }
        func text(_ args: [Value], _ i: Int = 0) -> String { args.indices.contains(i) ? args[i].asString ?? "" : "" }
        func number(_ args: [Value], _ i: Int = 0) -> Int { args.indices.contains(i) ? args[i].asDouble.map { Int($0) } ?? 0 : 0 }

        action("profile.close") { library, _ in library.close() }
        action("profile.back") { library, _ in if library.onBack?() != true { library.back() } }
        action("profile.action") { library, args in library.perform(text(args)) }
        action("profile.tab") { library, args in library.select(tab: text(args)) }
        action("profile.tabMenu") { library, args in if library.canSetMainTab(text(args)) { library.onTabMenu?(text(args)) } }
        action("profile.search") { library, args in library.search(text(args)) }
        action("profile.searching") { library, args in library.setSearching(args.first?.isTruthy ?? false) }
        action("profile.more") { library, _ in library.loadMore() }
        action("profile.photo") { library, _ in
            if library.hasRing { library.perform("story") } else if let peer = library.current?.peer { library.onPhoto?(peer) }
        }
        action("profile.item") { library, args in
            if library.tab == ProfileModel.giftsTab.id { library.onGiftsMenu?() }
            if library.tab == ProfileModel.storiesTab.id, text(args) == "menu" { library.onStoriesMenu?() }
            else if library.tab == ProfileModel.storiesTab.id, let chat = library.mediaChatId { library.onOpenStory?(chat, library.stories.map(\.id), Int(text(args)) ?? 0) }
        }
        action("peerRows.button") { library, args in library.tapRow(number(args), text(args, 1), text(args, 2)) }
        action("peerRows.link") { library, args in library.openRowLink(text(args)) }
        action("peerActions.tap") { library, args in
            let actions = library.header().actions
            if actions.indices.contains(number(args)) { library.perform(actions[number(args)].id) }
        }
        action("peerActions.menuOpened") { _, _ in }
        action("peerActions.pick") { library, args in
            let more = library.header().more
            if more.indices.contains(number(args)) { library.perform(more[number(args)].id) }
        }
        action("peerIdentity.perform") { library, args in library.perform("identity:" + text(args)) }
        for name in ["input", "tap", "link"] { action("peerEdit." + name) { _, _ in } }

        // Photos and videos, GIFs.
        action("peerMediaPhotos.page") { library, args in if text(args) == "older" { library.loadMore() } }
        action("peerMediaPhotos.searchMore") { library, _ in library.loadMore() }
        action("peerMediaPhotos.open") { library, args in if let m = library.message(text(args)) { library.onOpenMedia?(m) } }
        action("peerMediaPhotos.showMessage") { library, args in if let m = library.message(text(args)) { library.onOpenMessage?(m.chatId, m.id) } }
        for name in ["forward", "save", "delete", "select"] {
            action("peerMediaPhotos." + name) { library, args in if let m = library.message(text(args)) { library.onMessage?(name, m) } }
        }
        libraries.implement("peerMediaPhotos.sensitivity") { _ in .record(["enabled": .bool(true), "canAdjust": .bool(false), "needVerification": .bool(false)]) }

        // Files, links, music, voice.
        action("peerMediaList.page") { library, _ in library.loadMore() }
        action("peerMediaList.resetScroll") { library, _ in library.column?.scrollContentToTop() }
        action("peerMediaList.preview") { library, args in if let m = library.message(text(args)) { library.onMessage?("preview", m) } }
        action("peerMediaList.fetch") { library, args in if let m = library.message(text(args)) { library.fetch(m) } }
        action("peerMediaList.cancel") { library, args in if let m = library.message(text(args)) { library.cancelFetch(m) } }
        action("peerMediaList.startAudio") { library, args in if let m = library.message(text(args)) { library.onPlay?(m) } }
        action("media.playOrPause") { library, args in if let m = library.message(text(args)) { library.onPlay?(m) } }
        action("peerMediaList.openLink") { library, args in library.onOpenLink?(text(args, 1)) }
        action("navigate.link") { library, args in library.onOpenLink?(text(args)) }
        action("peerMediaList.copyLink") { library, args in library.onCopy?(text(args, 1)) }
        action("peerMediaList.messageAction") { library, args in
            guard let m = library.message(text(args)) else { return }
            if text(args, 1) == "goto" { library.onOpenMessage?(m.chatId, m.id) } else { library.onMessage?(text(args, 1), m) }
        }

        action("groupMembers.loadMore") { library, _ in library.loadMore() }
        action("groupMembers.perform") { library, args in
            guard let id = Int64(text(args)) else { return }
            if text(args, 1) == "profile" { library.open(id) } else { library.onAction?("member:" + text(args, 1), id) }
        }
        action("groupsInCommon.loadMore") { library, _ in library.loadMore() }
        action("groupsInCommon.open") { library, args in if let id = Int64(text(args)) { library.onAction?("openChat", id) } }
        action("similarChannels.open") { library, args in if let id = Int64(text(args)) { library.onAction?("openChat", id) } }
        action("similarBots.openChat") { library, args in if let id = Int64(text(args)) { library.onAction?("openChat", id) } }
        action("similarChannels.premium") { library, _ in library.perform("premium") }
        action("similarBots.showPremium") { library, _ in library.perform("premium") }
        libraries.implement("similarBots.markdownRuns") { args in Self.markdownRuns(args.first?.asString ?? "") }
    }

    /// "**bold** [link]()" to runs.
    static func markdownRuns(_ text: String) -> Value {
        guard let pattern = try? NSRegularExpression(pattern: "\\*\\*(.+?)\\*\\*|\\[(.+?)\\]\\(.*?\\)") else { return .list([]) }
        let source = text.replacingOccurrences(of: "[**", with: "[").replacingOccurrences(of: "**]", with: "]") as NSString
        var runs: [Value] = [], at = 0
        func add(_ text: String, bold: Bool = false, linked: Bool = false) {
            if !text.isEmpty { runs.append(.record(["text": .string(text), "bold": .bool(bold), "linked": .bool(linked)])) }
        }
        for match in pattern.matches(in: source as String, range: NSRange(location: 0, length: source.length)) {
            add(source.substring(with: NSRange(location: at, length: match.range.location - at)))
            if match.range(at: 1).location != NSNotFound { add(source.substring(with: match.range(at: 1)), bold: true) }
            else { add(source.substring(with: match.range(at: 2)), linked: true) }
            at = match.range.location + match.range.length
        }
        add(source.substring(from: at))
        return .list(runs)
    }

    /// A row's or tile's message: ids are "<message>" or "pm:<message>:<version>".
    func message(_ id: String) -> HistoryMessage? {
        let parts = id.split(separator: ":")
        guard let number = Int64(parts.count > 1 ? parts[1] : parts.first ?? "") else { return nil }
        return shownMessages?.list.first { $0.id == number }
    }

    // MARK: - Records

    func record(_ source: String) -> Value {
        switch source {
        case "profile.state": return stripRecord()
        case "peerMediaPhotos.state": return photosRecord()
        case "peerMediaList.state": return listRecord()
        case "media.audio":
            guard let now = playing() else { return .record(["id": .string(""), "playing": .bool(false)]) }
            return .record(["id": .string("\(now.messageId)"), "playing": .bool(now.on)])
        case "groupMembers.state": return membersRecord()
        case "groupsInCommon.state":
            return .record([
                "peers": .list(commonGroups.compactMap { account.store.chats[$0] }.map { .record(["id": .string("\($0.id)"), "title": .string($0.title)]) }),
                "hasMore": .bool(!commonDone), "theme": .null,
            ])
        case "similarChannels.state":
            return .record(["channels": .list(similar.compactMap { account.store.chats[$0] }.map { chat in
                let count = account.store.memberCounts["s\(chat.raw.object("type")?.int("supergroup_id") ?? 0)"] ?? 0
                return .record([
                    "id": .string("\(chat.id)"), "avatar": .string(avatars.name(for: chat, size: 36)), "title": .string(chat.title),
                    "status": .string(count == 0 ? strings("Peer.Status.channel") : strings.pluralTemplate("Peer.Status.Subscribers", count).replacingOccurrences(of: "%d", with: Numbers.short(count))), "markWidth": .null, "verificationIcon": .bool(false), "trust": .string(""),
                ])
            }), "isPremium": .bool(premium || similarTotal <= similar.count), "limit": .num(Double(similarTotal)), "hasProfileTheme": .bool(false), "plain": .bool(true)])
        case "similarBots.state":
            return .record(["ready": .bool(true), "bots": .list(similar.compactMap { account.store.users[$0] }.map { bot in
                .record(["id": .string("\(bot.id)"), "user": .bool(true), "avatar": .string(avatars.name(forUser: bot, id: bot.id, size: 36)), "title": .string(bot.name),
                         "status": .null, "markWidth": .null, "verificationIcon": .bool(false), "trust": .string("")])
            }), "isPremium": .bool(premium || similarTotal <= similar.count), "plain": .bool(true), "palette": .null, "limit": .num(Double(similarTotal))])
        default: return .null
        }
    }

    var premium: Bool { account.store.myId.flatMap { account.store.users[$0]?.isPremium } ?? false }

    /// `profile.state`: for our own small documents (the bar, the photo, the tabs, the grid of stories).
    func stripRecord() -> Value {
        guard current != nil else { return .record(["open": .bool(false)]) }
        let tabs = availableTabs
        var cells: [Value] = []
        if tab == ProfileModel.storiesTab.id { cells = stories.map(storyRecord) }
        let columns = 3
        // GlassTabsView: 16 at each side of the title; the Gifts tab has the first gifts after it.
        let icons = tabGifts.compactMap { stickerName?($0) }.filter { !$0.isEmpty }
        var tabWidths: [Double] = []
        let shownTabs: [Value] = tabs.map { tab in
            let title = string(tab.key, tab.fallback), own = tab.id == ProfileModel.giftsTab.id ? icons : []
            let width = measure(title, LoomShapedFont.systemFont(ofSize: 14, weight: .medium)).width.rounded(.up) + 32 + (own.isEmpty ? 0 : 2 + 19 * Double(own.count))
            tabWidths.append(width)
            return .record(["id": .string(tab.id), "title": .string(title), "width": .num(width), "icons": .list(own.map(Value.string))])
        }
        let title = tab == ProfileModel.membersTab.id ? russian ? "Поиск участников" : "Search members" : strings("SearchField.Search", fallback: "Search")
        return .record([
            "open": .bool(true), "back": .bool(stack.count > 1), "canEdit": .bool(editKind?(self) ?? false), "edit": .string(strings("Navigation.Edit", fallback: "Edit")),
            "widget": widgetRecord,
            "avatar": .string(avatarName(hasRing ? 114 : 120)), "photo": .num(hasRing ? 114 : 120), "video": .string(photoVideo.map { "anim:round:" + $0 } ?? ""), "opened": .num(isPhotoOpen ? openedHeight : 0),
            "tabs": .list(shownTabs), "tabsWidth": .num(tabWidths.reduce(6, +)), "contentWidth": .num(cardWidth), "tab": .string(tab),
            "canSearch": .bool(canSearch), "searching": .bool(searching), "query": .string(query), "placeholder": .string(title),
            "hasMenu": .bool(tab == ProfileModel.giftsTab.id || tab == ProfileModel.storiesTab.id),
            "rows": .list(stride(from: 0, to: cells.count, by: columns).map { .record(["id": .num(Double($0)), "cells": .list(Array(cells[$0..<min(cells.count, $0 + columns)]))]) }),
        ])
    }

    private func photosRecord() -> Value {
        let state = shownMessages ?? Messages()
        let (columns, tile) = ProfileModel.grid(width: cardWidth, spacing: 0)
        var rows: [Value] = [], cells: [Value] = [], month = ""
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: strings.language)
        formatter.setLocalizedDateFormatFromTemplate("LLLLy")
        func flush() {
            guard let first = cells.first, case let .record(item) = first else { return }
            rows.append(.record(["id": .string("row:" + (item["message"]?.asString ?? "")), "date": .string(""), "gap": .num(0), "items": .list(cells)]))
            cells = []
        }
        if tab == "media" || tab == "gifs" {
            for message in state.list {
                let title = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(message.date)))
                if title != month {
                    flush()
                    month = title
                    rows.append(.record(["id": .string("date:" + title), "date": .string(title), "gap": .num(0), "items": .list([])]))
                }
                cells.append(tileRecord(message))
                if cells.count == columns { flush() }
            }
            flush()
        }
        return .record([
            "ready": .bool(state.loaded), "loading": .bool(state.loading), "query": .string(query), "external": .bool(false), "selected": .null, "tile": .num(tile),
            "columns": .num(Double(columns)), "embedded": .bool(true), "dateColor": .null, "rows": .list(rows),
        ])
    }

    /// A tile's picture is in its id, so that a thumbnail that arrives gets a new image name.
    private func tileRecord(_ message: HistoryMessage) -> Value {
        let content = message.content
        var image: String?, seconds: Value = .null, version = 0
        switch message.contentType {
        case "messagePhoto":
            let photo = content?.object("photo"), sizes = photo?.objects("sizes") ?? []
            let size = sizes.first(where: { ($0.int("width") ?? 0) >= 160 }) ?? sizes.last
            image = picture(size?.object("photo"))
            if image != nil { version = 2 } else { image = minithumbnail(photo, key: "pp\(message.chatId):\(message.id)"); version = image == nil ? 0 : 1 }
        case "messageVideo", "messageAnimation":
            let media = content?.object(message.contentType == "messageVideo" ? "video" : "animation")
            image = picture(media?.object("thumbnail")?.object("file"))
            if image != nil { version = 2 } else { image = minithumbnail(media, key: "pv\(message.chatId):\(message.id)"); version = image == nil ? 0 : 1 }
            if message.contentType == "messageVideo" { seconds = .num(Double(media?.int("duration") ?? 0)) }
        default: break
        }
        let id = "pm:\(message.id):\(version)"
        tiles[id] = image ?? ""
        return .record([
            "id": .string(id), "message": .string("\(message.id)"), "thumbnail": .bool(true), "seconds": seconds, "video": .bool(message.contentType == "messageVideo"),
            "animated": .bool(message.contentType == "messageAnimation"), "date": .string(dateText(message.date)), "sensitive": .bool(false), "forward": .bool(!HistoryStore.isSecret(message.chatId)),
            "delete": .bool(message.isOutgoing || userId != nil || isAdmin), "media": .null, "copyProtected": .bool(account.keepsContent(message.chatId)), "processing": .bool(false),
        ])
    }

    /// "media:pm:<message>:<version>": a tile's picture, its middle square (the document draws it as given); the rest are
    /// the history's own pictures.
    public func image(_ name: String) -> LoomCGImage? {
        guard name.hasPrefix("media:pm:") else { return history.image(name) }
        guard let source = tiles[String(name.dropFirst(6))], let image = history.image(source) else { return nil }
        return image.middleSquare()
    }

    private func listRecord() -> Value {
        let state = shownMessages ?? Messages()
        let kinds = ["files": "file", "links": "link", "music": "music", "voice": "voice"]
        let kind = kinds[tab] ?? "file"
        let icon = ["file": ("icon.peerMediaEmptyFiles", 103.0, 103.0), "link": ("icon.peerMediaEmptyLinks", 58, 58)][kind] ?? ("icon.peerMediaEmptyMusic", 46, 60)
        let list = kinds[tab] == nil ? [] : state.list
        return .record([
            "ready": .bool(state.loaded), "loading": .bool(state.loading), "mode": .string(query.isEmpty ? "history" : state.loading ? "loading" : "search"), "reset": .num(Double(searchGeneration)),
            "rows": .list(list.enumerated().map { fileRecord($1, border: $0 < list.count - 1) }), "selecting": .bool(false), "kind": .string(kind), "onStage": .bool(false), "unsentFlag": .num(1),
            "background": .string("card"), "emptyBackground": .string("clear"), "dateBackground": .string("card"), "text": .string("text"), "secondary": .string("secondary"),
            "section": .string("listGray"), "link": .string("link"), "fileFinderLink": .string("link"), "fileCaptionTop": .num(22), "border": .string("separator"), "accent": .string("accent"),
            "voiceBackground": .string("accent"), "voiceInk": .string("accentText"), "instantBackground": .string("#00000080"), "hairline": .num(1),
            "emptyIcon": .string(icon.0), "emptyWidth": .num(icon.1), "emptyHeight": .num(icon.2), "searchIcon": .string("icon.emptySearch"), "searchWidth": .num(60), "searchHeight": .num(60),
            "selectedImage": .string("icon.chatToggleSelected"), "unselectedImage": .string("icon.chatToggleUnselected"), "fileDownload": .string("icon.peerMediaDownload"),
            "filePause": .string("icon.peerMediaDownload"), "voicePause": .string("icon.audioPauseOut"), "instantIcon": .string(""),
        ])
    }

    static func file(_ message: HistoryMessage) -> TDObject? {
        let content = message.content
        switch message.contentType {
        case "messageDocument": return content?.object("document")?.object("document")
        case "messageAudio": return content?.object("audio")?.object("audio")
        case "messageVoiceNote": return content?.object("voice_note")?.object("voice")
        case "messageVideoNote": return content?.object("video_note")?.object("video")
        case "messagePhoto": return (content?.object("photo")?.objects("sizes") ?? []).last?.object("photo")
        case "messageVideo": return content?.object("video")?.object("video")
        case "messageAnimation": return content?.object("animation")?.object("animation")
        default: return nil
        }
    }

    /// Where a message's file is on disk, when it is.
    public func path(_ message: HistoryMessage) -> String? {
        let file = Self.file(message)
        return Self.localPath(file) ?? file?.int("id").flatMap { pictures[$0] }
    }

    /// Downloads a row's file (a read), then shows it as local.
    public func fetch(_ message: HistoryMessage, done: ((String) -> Void)? = nil) {
        guard let id = Self.file(message)?.int("id"), id != 0 else { return }
        fetching.insert(id)
        publish()
        account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 32, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
            guard let self else { return }
            self.fetching.remove(id)
            if let path = Self.localPath(file) { self.pictures[id] = path; done?(path) }
            self.publish()
        }
    }

    /// A press on a file that is coming stops it, as on the Mac.
    public func cancelFetch(_ message: HistoryMessage) {
        guard let id = Self.file(message)?.int("id"), fetching.remove(id) != nil else { return }
        account.client.send(TDObject("cancelDownloadFile", ["file_id": id, "only_if_pending": false]))
        publish()
    }

    private func fileRecord(_ message: HistoryMessage, border: Bool) -> Value {
        let content = message.content, file = Self.file(message), date = dateText(message.date)
        let local = path(message) != nil
        var row: [String: Value] = [
            "id": .string("\(message.id)"), "date": .string(date), "border": .bool(border), "thumb": .string(""), "radius": .num(0), "subtitle": .string(""),
            "status": .string(local ? "local" : fetching.contains(file?.int("id") ?? 0) ? "fetching" : "remote"), "progress": .num(0.1), "complete": .bool(local),
            "fileProtected": .bool(account.keepsContent(message.chatId)), "canForward": .bool(!HistoryStore.isSecret(message.chatId) && !(chat?.raw.bool("has_protected_content") ?? false)), "canDelete": .bool(message.isOutgoing || userId != nil || isAdmin),
            "uploadFlags": .num(0), "selected": .bool(false), "topRadius": .num(0), "bottomRadius": .num(0), "hasVideo": .bool(false), "instantVideo": .bool(false),
        ]
        func put(_ key: String, _ value: String) { row[key] = .string(value) }
        let unknown = strings("Media.UnknownFileName", fallback: "Unknown")
        switch message.contentType {
        case "messageDocument":
            let document = content?.object("document"), name = document?.string("file_name").flatMap { $0.isEmpty ? nil : $0 } ?? unknown
            put("kind", "file"); put("title", name); put("sizeText", ProfileModel.size(Int(file?.int("size") ?? file?.int("expected_size") ?? 0)))
            put("thumb", picture(document?.object("thumbnail")?.object("file")) ?? Self.tile((name as NSString).pathExtension.lowercased()))
            row["radius"] = .num(8)
        case "messageAudio":
            let audio = content?.object("audio")
            put("kind", "music"); put("title", audio?.string("title").flatMap { $0.isEmpty ? nil : $0 } ?? audio?.string("file_name") ?? unknown)
            put("subtitle", [audio?.string("performer").flatMap { $0.isEmpty ? nil : $0 }, ProfileModel.duration(Int(audio?.int("duration") ?? 0))].compactMap { $0 }.joined(separator: " • "))
            put("thumb", picture(audio?.object("album_cover_thumbnail")?.object("file")) ?? Self.tile("♪"))
            row["radius"] = .num(8)
        case "messageVoiceNote", "messageVideoNote":
            let media = content?.object(message.contentType == "messageVoiceNote" ? "voice_note" : "video_note")
            put("kind", "voice"); put("title", senderName(message)); put("subtitle", date); put("durationText", ProfileModel.duration(Int(media?.int("duration") ?? 0)))
            row["consumed"] = .bool(message.isOutgoing || content?.bool("is_listened") == true || content?.bool("is_viewed") == true)
            if message.contentType == "messageVideoNote" {
                row["instantVideo"] = .bool(true)
                put("thumb", picture(media?.object("thumbnail")?.object("file")) ?? "")
                row["radius"] = .num(20)
            }
        default:
            // A link: the preview's title and text, then the addresses.
            let preview = content?.object("link_preview")
            let urls = Self.urls(content, text: message.text)
            let first = preview?.string("url") ?? urls.first ?? ""
            let host = URL(string: first)?.host?.replacingOccurrences(of: "www.", with: "") ?? first
            let title = preview?.string("title").flatMap { $0.isEmpty ? nil : $0 } ?? host
            put("kind", "link"); put("status", "")
            let about = preview?.object("description")?.string("text").flatMap { $0.isEmpty ? nil : $0 }
            row["spans"] = .list([.record(["text": .string(title), "size": .num(13), "weight": .string("medium")])]
                + (about.map { [.record(["text": .string("\n" + String($0.prefix(140))), "size": .num(13)])] } ?? []))
            row["links"] = .list((urls.isEmpty ? [first] : urls).enumerated().map { .record(["id": .num(Double($0.offset)), "url": .string($0.element), "webURL": .string($0.element)]) })
            put("thumb", Self.tile(String(host.prefix(1)).uppercased()))
            row["radius"] = .num(8); row["instant"] = .bool(false)
        }
        return .record(row)
    }

    /// Every address in a message's text or caption: text links and plain addresses.
    static func urls(_ content: TDObject?, text: String) -> [String] {
        let formatted = content?.object("text") ?? content?.object("caption")
        let utf16 = Array((formatted?.string("text") ?? text).utf16)
        var result: [String] = []
        for entity in formatted?.objects("entities") ?? [] {
            let type = entity.object("type")
            if type?.type == "textEntityTypeTextUrl", let url = type?.string("url"), !url.isEmpty { result.append(url) }
            if type?.type == "textEntityTypeUrl", let offset = entity.int("offset"), let length = entity.int("length"), offset >= 0, length > 0, Int(offset + length) <= utf16.count {
                let raw = String(decoding: utf16[Int(offset)..<Int(offset + length)], as: UTF16.self)
                result.append(raw.contains("://") ? raw : "https://" + raw)
            }
        }
        if result.isEmpty, let match = text.range(of: "https?://[^\\s]+", options: .regularExpression) { result.append(String(text[match])) }
        return result.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// A coloured square with a file's extension or a site's letter.
    static func tile(_ text: String) -> String { "avatar:tile:40:\((text.unicodeScalars.first.map { Int($0.value) } ?? 0) % 7):\(text.prefix(4))" }

    func senderName(_ message: HistoryMessage) -> String {
        if let user = message.senderUserId.flatMap({ account.store.users[$0] }) { return user.name }
        return message.senderChatId.flatMap { account.store.chats[$0]?.title } ?? ""
    }

    private func membersRecord() -> Value {
        let list = query.isEmpty ? members : found, p = palette()
        let count = max(members.count, Int(fullInfo?.int("member_count") ?? 0))
        return .record([
            "rows": .list(list.map(memberRecord)), "editing": .bool(false), "radius": .num(0), "memberCount": .num(query.isEmpty ? Double(count) : 0), "isAdmin": .bool(isAdmin),
            "membersHidden": .bool(fullInfo?.bool("has_hidden_members") ?? false), "basicGroup": .bool(false), "basicRole": .string("member"),
            "channelRights": .record(["manageRanks": .bool(false), "editRank": .bool(false), "banMembers": .bool(false), "addAdmins": .bool(false), "isCreator": .bool(false)]),
            "removing": .record([:]), "highlightAdmins": .bool(true), "text": .string(p["text"].hex), "secondary": .string(p["grayText"].hex), "accent": .string(p["accent"].hex),
            "border": .string("separator"), "background": .string("card"), "ownerColor": .string(p["accent"].hex), "adminColor": .string(p["greenUI"].hex), "horizontalInset": .num(0),
            "maxWidth": .num(cardWidth), "accountId": .string("\(account.store.myId ?? 0)"),
        ])
    }

    private func memberRecord(_ member: Member) -> Value {
        let user = account.store.users[member.id], bot = user?.type == "userTypeBot"
        let marks = PeerMarks(member.id, account.store)
        let status: (String, Bool) = bot ? (strings("Presence.bot"), false) : member.id == account.store.myId ? (strings("Peer.Status.online"), true)
            : PeerStatus.presence(account.store.statuses[member.id], strings: strings)
        return .record([
            "id": .string("\(member.id)"), "title": .string(user?.name ?? "\(member.id)"), "avatar": .string(avatars.name(forUser: user, id: member.id, size: 36)),
            "presenceText": .string(status.0), "presenceColor": .string((status.1 ? palette()["accent"] : palette()["grayText"]).hex), "role": .string(member.role),
            "rank": member.rank.isEmpty ? .null : .string(member.rank), "joinedAt": .num(Double(member.joined)), "invitedBy": .string("\(member.invitedBy)"),
            "story": .bool(false), "deletable": .bool(false), "channelParticipant": .bool(false), "activity": .bool(false), "verified": .bool(marks.isVerified),
            "scam": .bool(marks.isScam), "fake": .bool(marks.isFake), "markWidth": .int(marks.any.isEmpty ? 0 : marks.width), "leftMarkWidth": .int(marks.verifier == 0 ? 0 : 16),
        ])
    }

    private func storyRecord(_ story: StoryItem) -> Value {
        let content = account.stories.story(story.chatId, story.id)?.object("content")
        var image = "", duration = ""
        switch story.media {
        case .photo:
            let photo = content?.object("photo"), sizes = photo?.objects("sizes") ?? []
            let size = sizes.first { ($0.int("width") ?? 0) >= 300 } ?? sizes.last
            if let path = size?.object("photo")?.object("local")?.string("path"), path.hasPrefix("demo:story:") { image = "media:viewer:" + path }
            else { image = picture(size?.object("photo")) ?? minithumbnail(photo, key: "ps\(story.chatId):\(story.id)") ?? "" }
        case .video:
            let video = content?.object("video")
            image = picture(video?.object("thumbnail")?.object("file")) ?? minithumbnail(video, key: "ps\(story.chatId):\(story.id)") ?? ""
            duration = ProfileModel.duration(Int(story.duration))
        case .other: break
        }
        return .record(["id": .string("\(story.id)"), "image": .string(image), "note": .string(duration), "avatar": .string(""), "title": .string("")])
    }
}
