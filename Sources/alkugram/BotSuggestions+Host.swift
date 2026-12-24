import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The list over the composer: bots' commands while "/…" is typed or the menu button is pressed, and the results of an
/// inline bot ("@bot query"). Command line, demo mode: `--type /` and `--type "@weatherbot mos"` show both.
@MainActor
final class BotSuggestions {
    let app: AppContext
    let input: LoomView
    let bots: BotActions
    let infos: BotInfos
    let context = InputContext()
    let inline: InlineBots
    let pictures: InlinePictures
    let overlay: LoomView
    let list: LoomView
    /// The menu button shows all commands.
    private(set) var revealed = false
    var onInfo: (() -> Void)?
    /// Whether bots have nothing to show for the text: the panel is free for other suggestions (Suggestions+Host.swift).
    var onFree: ((Bool) -> Void)?
    /// Quick replies for "/…" in a person's chat (Business+Host.swift).
    var shortcuts: ((_ query: String, _ chat: Int64) -> [InputContext.Row])?
    private var text = ""
    /// The chat of the last update.
    private var updated: Int64?
    private var placed = Value.null
    private var menu = Value.null
    private var pane: ChatPaneLibrary { app.pane }

    init(_ app: AppContext, input: LoomView, bots: BotActions) throws {
        self.app = app
        self.input = input
        self.bots = bots
        infos = BotInfos(account: app.account)
        inline = InlineBots(account: app.account)
        inline.active = bots.active
        pictures = InlinePictures(account: app.account, avatars: app.avatars)
        overlay = try app.makeView("alkugram.chat.context", libraries: Screens.declarations(["ui"]))
        let libraries = Screens.declarations(["inputContext", "ui"])
        context.install(into: libraries)
        list = try app.makeView("chat.inputcontext", libraries: libraries)
        context.view = list
        context.inputText = { app.pane.field.text }
        list.onScroll = { [weak context] in context?.scrolled($0) }
        let hosted = list.hostedLayers
        list.hostedLayers = { [pictures] element in pictures.hostedLayer(element) ?? hosted?(element) }
        inline.onChange = { [weak self] more in self?.showResults(more: more) }
        context.onEnd = { [weak self] in if self?.context.kind == "inline" { self?.inline.more() } }
        let embedded = EmbeddedView(list)
        overlay.media = { element, _ in element.style.image == "inputContext:list" ? embedded : nil }
        overlay.passesThroughUnpainted = true
        app.addOverlay(overlay)
        PointerScript.views["context"] = { [list] in [list] }

        context.onLayout = { [weak self] in self?.layout() }
        inline.onBot = { [weak self] in MainActor.assumeIsolated { self?.showPlaceholder() } }
        infos.onChange = { [weak self] in self?.update(); self?.onInfo?() }
        let raw = app.account.onRawUpdate
        app.account.onRawUpdate = { [weak infos] update in raw?(update); infos?.apply(update) }
        app.pane.field.onChange { [weak self] _ in MainActor.assumeIsolated { self?.typed() } }
        app.onChatLayout { [weak self] in MainActor.assumeIsolated { self?.update() } }
        // The field appears after Start, or goes with the right to write.
        app.onAccountChange { [weak self] type in
            guard ["updateNewMessage", "updateChatLastMessage", "updateChatPermissions", "updateSupergroup", "updateBasicGroup", "updateChatBlockList"].contains(type) else { return }
            MainActor.assumeIsolated { if let self, self.chat != self.updated { self.update() } }
        }
        app.onTheme { [weak self] _ in MainActor.assumeIsolated { self?.placed = .null; self?.update() } }
        app.onKey { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, !app.menu.isOpen else { return false }
                let taken = self.context.key(Int(event.keyCode), plain: event.modifierFlags.isDisjoint(with: [.shift, .option, .command, .control]))
                if taken, Int(event.keyCode) == 53 { self.revealed = false; self.publishMenu() }
                return taken
            }
        }
        // The field moves with the reply bar and the keyboard.
        let updated = input.onUpdate
        input.onUpdate = { [weak self] metrics in
            updated?(metrics)
            MainActor.assumeIsolated {
                self?.showPlaceholder()
                if self?.context.isShown == true { self?.layout() }
            }
        }
        let sized = app.shell.onChatSize
        app.shell.onChatSize = { [weak self] size in sized?(size); MainActor.assumeIsolated { self?.layout() } }
        update()
    }

    private func typed() {
        let now = pane.field.text
        guard now != text else { return }
        text = now
        revealed = false
        update()
    }

    private var hint = Value.null

    /// What an inline bot asks for, in grey after "@bot ".
    private func showPlaceholder() {
        var record: [String: Value] = ["t": .string(""), "x": .double(0), "y": .double(0), "w": .double(0), "h": .double(16)]
        let text = pane.field.text
        if chat != nil, inline.active, let hint = inline.placeholder(text), let caret = (pane.field.source as? LoomComposerText)?.editing.rects(for: NSRange(location: 0, length: text.utf16.count)).last,
           let field = input.element(id: "chat.input.text") {
            let left = Double(caret.maxX), room = Double(input.absoluteFrame(field).maxX) - left - 8
            if room > 20 { record = ["t": .string(hint), "x": .double(left), "y": .double(Double(caret.minY)), "h": .double(Double(caret.height)), "w": .double(room)] }
        }
        let value = Value.record(LoomRecord(record))
        guard value != hint else { return }
        hint = value
        input.runtime.set("bh", value)
        app.after(0) {}
    }

    /// The chat a list can be shown for.
    private var chat: Int64? {
        guard pane.canWrite, pane.editing == nil, pane.place == nil else { return nil }
        return pane.writeChatId
    }

    func update() {
        updated = chat
        text = pane.field.text
        // An empty chat shows the bot's description before there is a field.
        if let open = pane.writeChatId { infos.load(open) }
        defer { showPlaceholder() }
        guard let chat else { revealed = false; inline.stop(); free(); publishMenu(); return }
        publishMenu()
        inline.update(text, chat: chat)
        if InlineBots.parse(text) != nil, !revealed {
            if inline.results == nil { free() } else if context.kind != "inline" { onFree?(false); context.clear() }
            return
        }
        let query = BotInfos.query(text) ?? (revealed ? "" : nil)
        let commands = query.map { query in infos.commands(chat).filter { $0.name.lowercased().hasPrefix(query) } } ?? []
        if commands.isEmpty, let query, !revealed, !context.isEscaped(text), let rows = shortcuts?(query, chat), !rows.isEmpty {
            onFree?(false)
            context.show(rows, kind: "shortcut")
            return
        }
        if commands.isEmpty || (!revealed && context.isEscaped(text)) { free(); return }
        onFree?(false)
        context.show(commands.enumerated().map { index, command in row(command, index, chat) }, kind: "commands")
    }

    private func free() {
        if ["commands", "inline", "shortcut"].contains(context.kind) { context.clear() }
        onFree?(true)
    }

    private func row(_ command: BotInfos.Command, _ index: Int, _ chat: Int64) -> InputContext.Row {
        let avatar = app.avatars.name(forUser: app.account.store.users[command.bot], id: command.bot, size: 30)
        return InputContext.Row("command.\(index)", kind: "command", height: 40, title: "/" + command.name, detail: command.text, fields: ["avatar": .string(avatar)],
                                complete: { [pane] _ in pane.field.set("/" + command.name + " "); pane.field.focus() }) { [weak self] _ in
            guard let self, self.pane.writeChatId == chat else { return }
            print("alkugram: command /\(command.name)")
            guard self.bots.active else { return }
            let typed = BotInfos.query(self.pane.field.text) != nil
            let content: [String: Any] = ["@type": "inputMessageText", "text": ["@type": "formattedText", "text": self.infos.text(command, in: chat), "entities": [Any]()] as [String: Any]]
            guard self.pane.send([[content]]) else { return }
            self.revealed = false
            if typed { self.pane.field.clear() }
            self.update()
        }
    }

    // MARK: Inline results

    /// The rows for the width they were packed for.
    private var packedWidth = 0.0

    private func showResults(more: Bool) {
        guard let results = inline.results, !context.isEscaped(pane.field.text) else {
            if context.kind == "inline" { context.clear() }
            if inline.results == nil { pictures.reset(); onFree?(true) }
            return
        }
        onFree?(false)
        packedWidth = Double(input.element(id: "glass.text").map { input.absoluteFrame($0).width } ?? 320)
        var rows: [InputContext.Row] = []
        if let button = results.button, let row = buttonRow(button, results) { rows.append(row) }
        let grid = InlineResultRows.isGrid(results.items)
        if grid {
            for (line, row) in InlineResultRows.pack(results.items.map(InlineResultRows.size), width: packedWidth).enumerated() {
                let id = "media\(line)"
                let cells = row.cells.map { cell -> Value in
                    let item = results.items[cell.index], texts = InlineResultRows.texts(item, app.strings)
                    return .record(LoomRecord(["id": .string("\(id):\(cell.index)"), "media": .string(media(item, texts.title, large: true, results)), "label": .string(texts.title),
                                               "x": .double(cell.x), "y": .double(cell.y), "width": .double(cell.width), "height": .double(cell.height)]))
                }
                rows.append(InputContext.Row(id, kind: "mediaRow", height: row.height, fields: ["cells": .list(cells)]) { [weak self] key in
                    guard let index = key.split(separator: ":").last.flatMap({ Int($0) }), results.items.indices.contains(index) else { return }
                    self?.send(results.items[index], results)
                })
            }
        } else {
            for (index, item) in results.items.enumerated() {
                let texts = InlineResultRows.texts(item, app.strings), audio = ["inlineQueryResultAudio", "inlineQueryResultVoiceNote"].contains(item.type)
                rows.append(InputContext.Row("result\(index)", kind: "inlineResult", height: 60, title: texts.title, detail: texts.detail, fields: [
                    "media": .string(media(item, texts.title, large: false, results)), "mediaSize": .double(audio ? 40 : 50), "textInset": .double(audio ? 60 : 70),
                    "audio": .bool(audio), "background": .string("clear"),
                ]) { [weak self] _ in self?.send(item, results) })
            }
        }
        context.show(rows, kind: "inline", keepsPlace: more)
    }

    private func media(_ item: TDObject, _ title: String, large: Bool, _ results: InlineBots.Results) -> String {
        if let sticker = item.object("sticker") { return customEmoji.sticker(sticker) }
        return pictures.name("\(results.bot):\(item.string("id") ?? ""):\(large)", InlineResultRows.file(item, large: large), full: InlineResultRows.full(item), title: title, fills: large)
    }

    private func buttonRow(_ button: TDObject, _ results: InlineBots.Results) -> InputContext.Row? {
        guard let type = button.object("type"), let title = button.string("text"), !title.isEmpty else { return nil }
        let app = app, bots = bots
        let fields: [String: Value] = ["textColor": .string("accent"), "background": .string("clear")]
        switch type.type {
        case "inlineQueryResultsButtonTypeStartBot":
            // The bot's own chat, where Start waits for the click.
            return InputContext.Row("button", kind: "switchPeer", height: 40, title: title, fields: fields) { _ in
                print("alkugram: inline button: start")
                app.account.client.send(TDObject("createPrivateChat", ["user_id": results.bot, "force": false])) { chat in
                    MainActor.assumeIsolated {
                        guard let id = chat.int("id") else { return }
                        app.openChat(id)
                        app.after(0) { if app.pane.chatId == id { app.pane.prepareStart(id, parameter: type.string("parameter") ?? "") } }
                    }
                }
            }
        case "inlineQueryResultsButtonTypeWebApp":
            return InputContext.Row("button", kind: "webView", height: 40, title: title, fields: fields) { _ in
                bots.webApp(WebAppRequest(bot: results.bot, chat: results.chat, url: type.string("url") ?? "", title: title, source: .inlineQuery))
            }
        default: return nil
        }
    }

    private func send(_ item: TDObject, _ results: InlineBots.Results) {
        // Only what answers the text in the field, in the chat it was typed in.
        guard bots.active, pane.writeChatId == results.chat, let id = item.string("id"), InlineBots.parse(pane.field.text)?.username == results.query.username else { return }
        print("alkugram: inline result \(item.type)")
        guard pane.sendInline(results.id, id) else { return }
        pane.field.clear()
        update()
    }

    // MARK: The menu button

    func pressMenu() {
        guard let chat, let menu = infos.menu(chat) else { return }
        switch menu {
        case .commands:
            revealed.toggle()
            update()
        case let .webApp(title, url):
            guard bots.active, let bot = app.account.store.chats[chat]?.userId else { return }
            bots.webApp(WebAppRequest(bot: bot, chat: chat, url: url, title: title, source: .menuButton))
        }
    }

    private func publishMenu() {
        var record: [String: Value] = ["w": .double(0), "title": .string(""), "open": .bool(false), "app": .bool(false), "label": .string("")]
        if let chat, let menu = infos.menu(chat) {
            record["w"] = .double(40)
            record["label"] = .string(app.strings("VoiceOver.Common.BotMenu", fallback: "Bot Menu"))
            switch menu {
            case .commands: record["open"] = .bool(revealed)
            case let .webApp(title, _):
                record["app"] = .bool(true)
                record["title"] = .string(title)
                if !title.isEmpty {
                    record["w"] = .double(50 + min(180, Double(BotInfos.width(title))))
                    record["label"] = .string(title)
                }
            }
        }
        let value = Value.record(LoomRecord(record))
        if value != menu { menu = value; input.runtime.set("bm", value) }
    }

    // MARK: Place

    private func layout() {
        let chat = app.shell.chatFrame
        var record: [String: Value] = ["open": .bool(false), "x": .double(0), "y": .double(0), "w": .double(320), "h": .double(40)]
        if context.isShown, let field = input.element(id: "glass.text") {
            let frame = input.absoluteFrame(field), top = input.frame.minY + frame.minY
            // At most half the chat, and never over its header (InputContextViewController.layout).
            let height = min(context.height, (chat.height / 2).rounded(.down), max(40, top - 10 - app.shell.headerHeight))
            record = ["open": .bool(true), "x": .double(Double(chat.minX + frame.minX)), "y": .double(Double(top - 10 - height)),
                      "w": .double(Double(frame.width)), "h": .double(Double(height))]
            if context.kind == "inline", packedWidth != Double(frame.width) { app.after(0) { [weak self] in self?.showResults(more: true) } }
            if list.runtime.value(of: "width")?.asDouble != Double(frame.width) { list.runtime.set("width", .double(Double(frame.width))) }
        }
        let value = Value.record(LoomRecord(record))
        guard value != placed else { return }
        placed = value
        overlay.runtime.set("tint", reactionGlass())
        overlay.runtime.set("p", value)
        LoomTransaction.flush()
    }
}
