import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// The panel's own images; before its view is made, which keeps the theme it finds.
func installSuggestionImages(_ app: AppContext) {
    let images = SuggestionImages(palette: app.palette, scale: scale)
    appTheme.generated["inputContext"] = { images.image($0) }
    app.onTheme { images.setPalette($0) }
}

/// Mentions, hashtags, emoji and stickers over the composer, in the panel bots' commands use (chat.inputcontext.loom).
/// Command line, demo mode: `--type "@"`, `--type "#li"`, `--type ":star"`, `--type "⭐️"`.
@MainActor
func installSuggestions(_ app: AppContext, panel: BotSuggestions) {
    if let demo = app.demo { DemoComposer.install(demo, account: app.account) }
    let host = SuggestionsHost(app, panel: panel)
    suggestionsHost = host
}
private var suggestionsHost: SuggestionsHost?

@MainActor
final class SuggestionsHost {
    let app: AppContext
    let panel: BotSuggestions
    let model: ComposerSuggestions
    private var free = false
    private var stickerWidth = 0.0
    private var context: InputContext { panel.context }
    private var pane: ChatPaneLibrary { app.pane }

    init(_ app: AppContext, panel: BotSuggestions) {
        self.app = app
        self.panel = panel
        model = ComposerSuggestions(account: app.account, entertainment: entertainment, language: app.strings.language)
        panel.onFree = { [weak self] free in MainActor.assumeIsolated { self?.update(free) } }
        model.onChange = { [weak self] in MainActor.assumeIsolated { self?.show() } }
        // The word at the caret is another after a click or an arrow key.
        app.pane.field.onSelection { [weak self] in MainActor.assumeIsolated { if let self, self.free { self.update(true) } } }
        context.onCellMenu = { [weak self] key in MainActor.assumeIsolated { self?.stickerMenu(key) } }
        let sized = context.onLayout
        context.onLayout = { [weak self] in
            sized?()
            MainActor.assumeIsolated {
                // Stickers fill the panel's width.
                guard let self, self.context.kind == "stickers", self.width != self.stickerWidth else { return }
                app.after(0) { [weak self] in self?.show(again: true) }
            }
        }
    }

    private var width: Double { Double(panel.input.element(id: "glass.text").map { panel.input.absoluteFrame($0).width } ?? 320) }
    private static let kinds: Set<String> = ["mentions", "hashtags", "emoji", "stickers"]

    private func update(_ free: Bool) {
        self.free = free
        guard free, pane.canWrite else { return model.stop() }
        let content = pane.field.content
        guard pane.field.selection.isEmpty else { model.stop(); return clear() }
        model.update(content, caret: pane.field.caret, chat: pane.writeChatId, editing: pane.editing != nil)
        if model.found == nil { clear() }
    }

    private func clear() { if Self.kinds.contains(context.kind) { context.clear() } }

    private func show(again: Bool = false) {
        guard free else { return }
        let list = context.isEscaped(pane.field.text) ? [] : rows()
        guard let kind = list.isEmpty ? nil : kind else {
            return clear()
        }
        context.show(list, kind: kind, keepsPlace: again)
        LoomTransaction.flush()
    }

    private var kind: String? {
        switch model.found {
        case .members: return "mentions"
        case .hashtags: return "hashtags"
        case .emoji: return "emoji"
        case .stickers: return "stickers"
        case nil: return nil
        }
    }

    /// Puts a choice in place of what was typed for it.
    private func insert(_ text: FormattedText) {
        guard let query = model.query else { return }
        let field = pane.field
        field.replace(query.replaced(in: field.text), with: text)
    }

    private func rows() -> [InputContext.Row] {
        switch model.found {
        case let .members(users):
            return users.map { user in
                let choose: (String) -> Void = { [weak self] _ in self?.insert(ComposerSuggestions.mention(user)) }
                return InputContext.Row("peer.\(user.id)", kind: "peer", height: 42, title: user.name, detail: user.username.map { "@" + $0 } ?? "",
                                        fields: ["avatar": .string(app.avatars.name(forUser: user, id: user.id, size: 30)), "titleInset": .int(0)], complete: choose, activate: choose)
            }
        case let .hashtags(tags):
            func row(_ id: String, kind: String, height: CGFloat, _ tag: String, title: String, detail: String = "", fields: [String: Value] = [:]) -> InputContext.Row {
                let choose: (String) -> Void = { [weak self] _ in self?.insert(FormattedText(tag + " ")) }
                return InputContext.Row(id, kind: kind, height: height, title: title, detail: detail, fields: fields, complete: choose, activate: choose)
            }
            var rows: [InputContext.Row] = []
            if let query = model.query?.text, query.count >= 4, let chat = pane.writeChatId.flatMap({ app.account.store.chats[$0] }), let name = publicName(chat) {
                let use = app.strings("InputContext.HashtashHelp.Use", fallback: "Use %@")
                let plain: [String: Value] = ["badge": .bool(false), "background": .string("clear")]
                rows.append(row("quick.0", kind: "quickHashtag", height: 44, "#" + query, title: use.replacingFirst("%@", with: "#" + query),
                                detail: app.strings("InputContext.HashtashHelp.Basic", fallback: "searches posts from all channels"),
                                fields: plain.merging(["avatar": .string("inputContext:hash")]) { $1 }))
                rows.append(row("quick.1", kind: "quickHashtag", height: 44, "#\(query)@\(name)", title: use.replacingFirst("%@", with: "#\(query)@\(name)"),
                                detail: app.strings("InputContext.HashtashHelp.Channel", fallback: "searches only posts from this channel"),
                                fields: plain.merging(["avatar": .string(app.avatars.name(for: chat, size: 28))]) { $1 }))
            }
            return rows + tags.enumerated().map { row("tag.\($0)", kind: "hashtag", height: 40, "#" + $1, title: "#" + $1) }
        case let .emoji(clues):
            var predicted = false
            if case .emoji(true)? = model.query?.kind { predicted = true }
            let choose: (String) -> Void = { [weak self] key in
                if key.hasSuffix(":disable") { self?.disablePrediction(); return }
                // Tab without a chosen one takes the first.
                let index = max(0, key.split(separator: ":").last.flatMap { Int($0) } ?? 0)
                guard clues.indices.contains(index) else { return }
                self?.insert(ComposerSuggestions.text(clues[index]))
                switch clues[index] {
                case let .text(emoji): entertainment.used(emoji)
                case let .custom(id, alt): entertainment.used(custom: id, alt: alt)
                }
            }
            let cells = clues.enumerated().map { index, clue -> Value in
                switch clue {
                case let .text(emoji): return .record(["id": .string("emoji:\(index)"), "label": .string(emoji), "text": .string(emoji)])
                case let .custom(id, alt): return .record(["id": .string("emoji:\(index)"), "label": .string(alt), "media": .string(CustomEmoji.media(id, alt: alt))])
                }
            }
            return [InputContext.Row("emoji", kind: "emoji", height: 40, title: app.strings("VoiceOver.Common.Emoji", fallback: "Emoji"), fields: [
                "cells": .list(cells), "firstWord": .bool(predicted), "initialCell": .int(predicted ? -1 : 0),
                "disableLabel": .string(app.strings("GeneralSettings.EmojiPrediction.Disable", fallback: "Disable")),
                "disableWidth": .double(40), "disableImageWidth": .double(24), "disableImageHeight": .double(24),
            ], complete: choose, activate: choose)]
        case let .stickers(stickers):
            stickerWidth = width
            if let refusal = pane.denialText(.other) {
                return [InputContext.Row("restricted", kind: "restricted", height: 40, title: refusal,
                                         fields: ["textColor": .string("secondary"), "background": .string("clear")]) { _ in }]
            }
            let grid = ComposerSuggestions.StickerRows(width: stickerWidth)
            return stride(from: 0, to: stickers.count, by: grid.perRow).map { start in
                let cells = stickers[start..<min(stickers.count, start + grid.perRow)].enumerated().map { column, sticker -> Value in
                    .record(["id": .string("sticker\(start):\(column)"), "media": .string(customEmoji.sticker(sticker)), "label": .string(sticker.string("emoji") ?? ""),
                             "x": .double(grid.x(column)), "box": .double(grid.side - 4), "boxHeight": .double(grid.side - 4),
                             "width": .double((grid.side - 8).rounded()), "height": .double((grid.side - 8).rounded())])
                }
                return InputContext.Row("sticker\(start)", kind: "stickerRow", height: CGFloat(grid.side), title: app.strings("VoiceOver.Stickers", fallback: "Stickers"), fields: ["cells": .list(cells)]) { [weak self] key in
                    if let index = Self.sticker(key) { self?.send(sticker: index) }
                }
            }
        case nil: return []
        }
    }

    private func publicName(_ chat: ChatSummary) -> String? {
        let type = chat.raw.object("type")
        guard type?.bool("is_channel") == true, let id = type?.int("supergroup_id") else { return nil }
        return (app.account.store.supergroups[id]?.object("usernames")?["active_usernames"] as? [String])?.first
    }

    /// The sticker of a cell "sticker<first of the row>:<column>".
    private static func sticker(_ key: String) -> Int? {
        let numbers = key.dropFirst("sticker".count).split(separator: ":").compactMap { Int($0) }
        return numbers.count == 2 ? numbers[0] + numbers[1] : nil
    }

    private func send(sticker index: Int, _ change: @escaping (inout SendOptions) -> Void = { _ in }) {
        guard case let .stickers(list) = model.found, list.indices.contains(index), app.demo != nil || shot == nil else { return }
        let sent = pane.send([[Account.stickerContent(list[index])]]) { options in
            options.reordersSets = LocalSettings.shared.bool("stickers.dynamicOrder")
            change(&options)
        }
        if sent { pane.field.clear() }
        LoomTransaction.flush()
    }

    private func stickerMenu(_ key: String) {
        guard case let .stickers(list) = model.found, let index = Self.sticker(key), list.indices.contains(index) else { return }
        var items = [MenuItem("silent", "Chat.Send.WithoutSound", "Send Without Sound", icon: "menu_mute"),
                     MenuItem("schedule", "Chat.Send.ScheduledMessage", "Schedule Message", icon: "menu_schedule_message")]
        if pane.room != nil { items = [] }
        if (list[index].int("set_id") ?? 0) != 0 { items.insert(MenuItem("set", "Context.ViewStickerSet", "View Sticker Set", icon: "menu_view_sticker_set"), at: 0) }
        let event = panel.list.menuEvent
        app.showMenu(items, at: event.map { app.shell.convert($0.locationInWindow, from: nil) }) { [weak self] picked in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch picked {
                case "set": openStickerSet(id: list[index].int("set_id") ?? 0)
                case "silent": self.send(sticker: index) { $0.silent = true }
                case "schedule": self.pane.askSchedule { [weak self] schedule in self?.send(sticker: index) { $0.schedule = schedule } }
                default: break
                }
            }
        }
    }

    private func disablePrediction() {
        app.after(0) { [app, model] in
            let ok = await app.modals.confirm(text: app.strings("GeneralSettings.EmojiPrediction.DisableText", fallback: "Disable emoji suggestions? You can re-enable them in Settings at any time."),
                                              ok: app.strings("GeneralSettings.EmojiPrediction.Disable", fallback: "Disable"))
            guard ok else { return }
            LocalSettings.shared.set(ComposerSuggestions.predictionKey, false)
            model.stop()
        }
    }
}
