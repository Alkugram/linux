import AlkuCore
import AlkuLoom
import AlkuMCP
import Foundation
import LoomUI

/// What changing AI tools need of the window (docs/mcp.md), by the names McpWriteSettings and McpWriteMedia call. All of it runs only
/// after the user agreed, except `translation` and `doNotTranslate` without languages, which only tell.
@MainActor
struct McpWritingWindow {
    let app: AppContext
    init(_ app: AppContext) { self.app = app }

    var actions: [String: @MainActor ([String: Any]) async throws -> [String: Any]] {
        let app = app, settings = app.settings
        func done(_ result: [String: Any] = [:]) -> [String: Any] { LoomTransaction.flush(); return result }
        func translation(_ chat: Int64) -> [String: Any] {
            guard let state = settings.translation?.state(chat) else { return [:] }
            return ["chat_language": state.from, "translate_to": state.to, "translating": state.isOn, "tone": state.tone, "bar_hidden": state.isBarHidden]
        }
        return [
            "applySettings": { settings.apply($0["values"] as? [String: Any] ?? [:]); return done() },
            "setAppearance": { fields in
                guard settings.apply(look: fields) else { throw McpError("This theme doesn't have that color or theme; app_appearance lists them.") }
                return done()
            },
            "setLanguage": { fields in
                let code = fields["language"] as? String ?? ""
                settings.changeLanguage(code)
                for _ in 0..<150 where app.strings.packId != code { try await Task.sleep(nanoseconds: 100_000_000) }
                guard app.strings.packId == code else { throw McpError("The language didn't load. Try again.") }
                return done(["language": code, "changed": true])
            },
            "translation": { translation($0["chat"] as? Int64 ?? 0) },
            "setTranslation": { fields in
                let chat = fields["chat"] as? Int64 ?? 0
                settings.translation?.set(chat, isOn: fields["enabled"] as? Bool, to: fields["to"] as? String, tone: fields["tone"] as? String, hidesBar: fields["hide_bar"] as? Bool)
                var state = translation(chat)
                // The server's answer about the bar comes later.
                if let hides = fields["hide_bar"] as? Bool, !state.isEmpty { state["bar_hidden"] = hides }
                return done(state)
            },
            "doNotTranslate": { fields in
                guard let translation = settings.translation else { throw McpError("Translation isn't available here.") }
                if let languages = fields["languages"] as? [String] { translation.setIgnored(languages) }
                return done(["languages": translation.ignored])
            },
            "savedMessagesView": { fields in
                savedMessagesByChats?(fields["chats"] as? Bool ?? false)
                return done()
            },
            "exportChat": { fields in
                var export = ChatExport.Settings(media: fields["media"] as? Bool == false ? [] : .all, sizeLimit: fields["size"] as? Int64 ?? .max, folder: MediaViewer.downloadsFolder, from: fields["from"] as? Int, until: fields["until"] as? Int)
                export.last = fields["last"] as? Int
                export.hides = { [account = app.account] in McpWriteExports.hides($0, account) }
                guard exportChatForTools?(fields["chat"] as? Int64 ?? 0, export) == true else { throw McpError("AlkuGram is exporting something else now. Try again when it is done.") }
                return done()
            },
            "player_control": { try player($0) },
        ]
    }

    private func player(_ fields: [String: Any]) throws -> [String: Any] {
        guard let track = voice.track else { throw McpError("Nothing is playing in AlkuGram.") }
        switch fields["command"] as? String {
        case "play": if !voice.isPlaying { voice.togglePause() }
        case "pause": voice.pause()
        case "toggle": voice.togglePause()
        case "next": voice.next()
        case "previous": voice.previous()
        case "seek": if voice.duration > 0 { voice.seek(min(1, (fields["seconds"] as? Double ?? 0) / voice.duration)) }
        case "speed": voice.rate = fields["speed"] as? Double ?? 1
        default: throw McpError("There is no such command.")
        }
        LoomTransaction.flush()
        let now = voice.track ?? track
        return ["chat": now.chatId, "playing": voice.isPlaying, "title": now.title, "position": Int(voice.position), "duration": Int(voice.duration), "speed": voice.rate]
    }
}

/// Shows Saved Messages by the chats they came from, or as one list (Forum+Host.swift).
nonisolated(unsafe) var savedMessagesByChats: ((Bool) -> Void)?
