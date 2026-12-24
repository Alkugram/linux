import AlkuCalls
import AlkuCore
import AlkuLoom
import AlkuMCP
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import TDClient

/// What the window does for the reading tools of MCP (docs/mcp.md, McpReadWindow.swift): it opens things, tells what is on it and
/// gives its picture. Whether a program may is decided there; here nothing is checked but what only the window knows.
@MainActor
final class McpReadingWindow {
    let app: AppContext
    init(_ app: AppContext) {
        self.app = app
        let watching = reading.isWatching
        reading.isWatching = { !reading.awaitsUser && watching() }
        let key = window.onKey, pointer = window.onPointer
        window.onKey = { event in reading.userActed(); return key?(event) ?? false }
        window.onPointer = { event in
            if [.leftMouseDown, .rightMouseDown, .scrollWheel].contains(event.type) { reading.userActed() }
            pointer?(event)
        }
    }

    /// Before anything is opened: over what was there, and not read.
    private func begin() {
        reading.awaitUser()
        if viewer.isOpen { viewer.close() }
        app.actions.endSelection()
        closeSettings()
    }

    typealias Action = @MainActor ([String: Any]) async throws -> [String: Any]

    var actions: [String: Action] {
        [
            "openChat": { [self] in
                guard let id = $0["chat"] as? Int64 else { return [:] }
                begin()
                if let message = $0["message"] as? Int64, let searchHost { searchHost.openMessage(id, message) } else { alkugram.openChat(id) }
                return done()
            },
            "openProfile": { [self] in
                guard let id = $0["peer"] as? Int64 else { return [:] }
                begin()
                alkugram.openProfile(id)
                if let tab = $0["tab"] as? String { profile.select(tab: tab) }
                return done()
            },
            "openMedia": { [self] in
                guard let chat = $0["chat"] as? Int64, let message = $0["message"] as? Int64 else { return [:] }
                begin()
                viewer.open(chatId: chat, messageId: message)
                return done()
            },
            "selectMessages": { [self] in try await select($0["chat"] as? Int64 ?? 0, $0["messages"] as? [Int64] ?? []) },
            "showSearch": { [self] in
                closeSettings()
                app.openTab("chats")
                chatSearch.activate()
                setSearch($0["query"] as? String ?? "")
                return done()
            },
            "showChatSearch": { [self] in
                guard let chat = $0["chat"] as? Int64 else { return [:] }
                begin()
                if pane.chatId != chat { alkugram.openChat(chat) }
                pane.openSearch()
                let query = $0["query"] as? String ?? ""
                pane.setSearchQuery(query)
                pane.searchField?(query)
                return done()
            },
            "showFolder": { [self] in
                closeSettings()
                app.openTab("chats")
                let kind: ChatListKind = ($0["folder"] as? Int64).map { .folder($0) } ?? ($0["folder"] as? String == "archive" ? .archive : .main)
                if kind == .archive { chatList.list = .archive } else { folders.select(kind) }
                return done()
            },
            "openCheckout": { [self] in
                guard let chat = $0["chat"] as? Int64, let id = $0["message"] as? Int64, let payments else { throw McpError("AlkuGram can't open the checkout here.") }
                let message = try await app.account.client.request(TDObject("getMessage", ["chat_id": chat, "message_id": id]))
                payments.invoices.open(HistoryMessage(message))
                return done()
            },
            "revealFile": { viewer.showInFolder($0["path"] as? String ?? ""); return [:] },
            "openLink": { [self] in
                begin()
                alkugram.openLink($0["link"] as? String ?? "")
                return done()
            },
            "openQR": { [self] in
                guard let id = $0["peer"] as? Int64 else { return [:] }
                begin()
                alkugram.openProfile(id)
                for _ in 0..<30 where profile.shareLink() == nil { try await Task.sleep(nanoseconds: 100_000_000) }
                guard profile.current?.peer == id, profile.shareLink() != nil else { return ["opened": false] }
                _ = peersHost?.perform("qr", id)
                return done(["opened": true])
            },
            "searchSettings": { ["settings": settingsSearch.find($0["query"] as? String ?? "").map { ["id": String($0.id), "title": $0.title, "path": $0.path.joined(separator: " › ")] }] },
            "openSetting": { [self] in app.actions.endSelection(); return done(["opened": settingsSearch.show($0["id"] as? Int64 ?? 0)]) },
            "screen": { [self] _ in screen() },
            "screenshot": { [self] in try picture($0["state"] as? String ?? "") },
            "player": { _ in Self.player() },
            "call": { _ in Self.call() },
            "voiceChat": { _ in Self.voiceChat() },
            "language": { [self] _ in language() },
            "appearance": { [self] _ in appearance() },
        ]
    }

    private func done(_ result: [String: Any] = [:]) -> [String: Any] { LoomTransaction.flush(); return result }

    private func select(_ chat: Int64, _ ids: [Int64]) async throws -> [String: Any] {
        begin()
        if history.chatId != chat { alkugram.openChat(chat) }
        // The messages have to be loaded for the bar to know what can be done with them.
        for _ in 0..<50 where !ids.contains(where: { id in app.account.history.messages(chat).contains { $0.id == id } }) { try await Task.sleep(nanoseconds: 100_000_000) }
        guard history.chatId == chat else { return ["selected": [Int64]()] }
        app.actions.select(ids)
        return done(["selected": app.actions.selected?.filter(ids.contains) ?? []])
    }

    // MARK: What is on the window

    /// Pages of the settings that say nothing private; the others are never in a picture.
    private static let plainPages: Set<String> = ["settings.general", "settings.appearance", "settings.language", "stickers.installed", "settings.data_storage", "settings.litemode", "settings.shortcuts", "settings.auto_download", "settings.autonight", "calls.settings"]
    private static let plainModals: Set<String> = ["qr.studio", "stickers.set", "calendar.modal"]
    /// Tabs of a profile that name other chats and people.
    private static let namingTabs: Set<String> = ["members", "common", "similar", ""]

    private func screen() -> [String: Any] {
        var result: [String: Any] = [:], chats: [Int64] = [], reason: String?
        let page = shell.detail == nil ? nil : settingsDetail.stack.last?.name ?? ""
        let peer = pane.infoShown ? profile.current?.peer : nil, chat = shell.chatIsOpen ? history.chatId : nil
        // The search over the chat lists messages from anywhere in it.
        let messages = historyViewport()?.seen().visible ?? [], found = pane.search?.results.map(\.id) ?? []
        if stories.isOpen { result["screen"] = "stories"; reason = "a story" }
        else if viewer.isOpen { result["screen"] = "media"; result["chat"] = viewer.chatId }
        else if let page { result["screen"] = "settings"; result["title"] = page; if !Self.plainPages.contains(page) { reason = "this page of the settings" } }
        else if let peer { result["screen"] = "profile"; result["chat"] = peer }
        else if let chat { result["screen"] = "chat"; result["chat"] = chat }
        else { result["screen"] = "chat_list" }
        if let modal = app.modals.top?.document {
            result["modal"] = true
            result["title"] = modal
            if !Self.plainModals.contains(modal) { reason = "a window over the chat" }
        }
        if app.actions.modal.isOpen || app.actions.share.isOpen || app.menu.isOpen { reason = "a menu or a window over the chat" }
        if let chat { result["history"] = chat; result["messages"] = messages; result["found"] = found }
        chats += [chat, pane.chatId, peer, history.thread?.channelId, viewer.isOpen ? viewer.chatId : nil, voice.playing?.chatId, calls.state?.userId, groupCallUI?.controller.state?.chatId].compactMap { $0 }.filter { $0 != 0 }
        result["chats"] = chats
        result["profile"] = peer
        result["private"] = reason
        result["pane"] = shell.showsPane && !(chat == nil && peer == nil && page == nil && !viewer.isOpen)
        result["state"] = "\(result["screen"] ?? "") \(result["title"] ?? "") \(chats) \(chat == nil ? [] : messages + found) \(profile.tab)"
        return result
    }

    /// The picture with the list's and folders' columns blank, and the profile's when it names other chats.
    private func picture(_ state: String) throws -> [String: Any] {
        LoomTransaction.flush()
        let now = screen()
        guard now["private"] == nil, now["state"] as? String == state else { return ["changed": true] }
        var settled = false
        shell.afterSlide { settled = true }
        guard settled, let canvas = window.snapshot() else { throw McpError("The window can't be pictured at this moment. Try again.") }
        let scale = Double(canvas.width) / Double(max(1, window.contentSize.width)), height = Double(canvas.height)
        let ground = currentPalette["background"]
        func cover(_ x: Double, _ width: Double) {
            guard width > 0 else { return }
            let path = PathBuilder()
            path.rect(x * scale, 0, width * scale, height)
            canvas.fillPath(path, false, LoomLinux.Color(r: ground.r, g: ground.g, b: ground.b, a: 1))
        }
        if !viewer.isOpen {
            cover(0, Double(shell.chatFrame.minX))
            if pane.infoShown, Self.namingTabs.contains(profile.tab) { cover(Double(shell.bounds.width - shell.infoShownWidth), Double(shell.infoShownWidth)) }
        }
        let bytes = Data(canvas.png()), path = (try McpSocket.path() as NSString).deletingLastPathComponent + "/screenshot.png"
        // The folder is the socket's: only this user's.
        guard FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw McpError("The picture can't be saved.") }
        try bytes.write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        return ["path": path, "mime_type": "image/png", "width": canvas.width, "height": canvas.height, "bytes": bytes.count]
    }

    // MARK: What plays

    private static func player() -> [String: Any] {
        guard let track = voice.track else { return [:] }
        let kinds = ["messageVoiceNote": "voice", "messageVideoNote": "video_message"]
        var state: [String: Any] = ["playing": voice.isPlaying, "kind": kinds[track.type] ?? "music", "position": voice.position.rounded(), "duration": voice.duration.rounded(), "speed": voice.rate, "has_next": voice.queue.nextEnabled,
                                    "has_previous": voice.queue.previousEnabled, "title": track.title, "chat": track.chatId, "message_id": track.messageId]
        if !track.artist.isEmpty { state["performer"] = track.artist }
        return state
    }

    private static func call() -> [String: Any] {
        guard let state = calls.state else { return [:] }
        let status: String
        switch state.phase {
        case .requesting, .ringing: status = "ringing"
        case .connecting: status = "connecting"
        case .active: status = "active"
        case .reconnecting: status = "reconnecting"
        case .ended: status = "ending"
        }
        return ["in_call": true, "status": status, "outgoing": state.outgoing, "muted": state.muted, "video": state.videoOn, "seconds": state.since.map { max(0, Int(Date().timeIntervalSince($0))) } ?? 0, "chat": state.userId]
    }

    private static func voiceChat() -> [String: Any] {
        guard let state = groupCallUI?.controller.state else { return [:] }
        if case .ended = state.phase { return [:] }
        return ["in_voice_chat": true, "title": state.info.title, "muted": state.muted, "can_unmute": state.canUnmute, "raised_hand": state.handRaised, "video": state.videoOn, "participants": state.participants.count, "chat": state.chatId]
    }

    // MARK: How the program looks

    private func language() -> [String: Any] {
        let packs = app.settings.packNames, code = strings.packId
        var result: [String: Any] = ["language": code, "available": packs.map { ["code": $0.code, "title": $0.title, "native": $0.native] }]
        if let now = packs.first(where: { $0.code == code }) { result["title"] = now.title }
        return result
    }

    private func appearance() -> [String: Any] {
        let look = app.settings.appearance, now = app.settings.themeName, palette = currentPalette
        let names = ["dayClassic": "Classic", "day": "Day", "nightAccent": "Night", "monochrome": "Monochrome", "monochromeDark": "Monochrome Dark"]
        let themes = AppearanceSettings.themes.map { ["id": $0, "title": names[$0] ?? $0] } + look.custom.all.map { ["id": $0.id, "title": $0.palette.name] }
        let schedule: String
        switch look.schedule {
        case .off: schedule = "off"
        case .system: schedule = "system"
        case let .hours(from, to): schedule = "\(from):00–\(to):00"
        // Where the user is stays with them.
        case .sunrise: schedule = "sunset to sunrise"
        }
        return ["theme": now, "themes": themes, "dark": palette.isDark, "follows_system": look.schedule == .system, "night_schedule": schedule, "night_theme": look.nightTheme, "accent_color": "#" + palette.accent.rgbHex.replacingOccurrences(of: "#", with: ""),
                "text_size": look.fontSize, "bubbles": look.bubbled]
    }
}
