import AlkuCore
import AlkuDesktop
import AlkuLoom
import AlkuPluginKit
import AlkuPlugins
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Plugins in the window (docs/plugins.md): the hook in the composer, the message menu, Settings ▸ AlkuGram ▸ Plugins, the window
/// before an install, a plugin's own settings.
///   --plugin <file.js|file.plugin>   (demo) installs a file as if its window had been agreed to; may be given as a,b,c
///   --plugin-offer <file>            shows the window of a file
///   --plugin-doc <file>              (demo) puts a message with the file into the open chat, for its menu's Install Plugin
///   --plugin-settings <id>           opens a plugin's settings
///   --plugin-log                     prints what plugins log
/// A shot of a real account starts no plugin: one could send, or show its reading of a private chat.
@MainActor
func installPlugins(_ app: AppContext) {
    let windows = PluginWindows(app)
    pluginWindows = windows
    let plugins = windows.plugins, pane = app.pane

    // The composer.
    pane.onTextLeft = { TextClipboard.copy($0) }
    pane.onOutgoingText = { text, chat, reply, done in
        guard plugins.wantsOutgoing(chat) else { return false }
        plugins.processOutgoing(text, chat: chat, reply: reply) { outcome in
            switch outcome {
            case .send(let text): done(.send(text))
            case .cancelled: done(.drop)
            case .failed(let why): done(.back(why))
            }
            LoomTransaction.flush()
        }
        return true
    }

    // New messages, muted chats too: every one TDLib tells.
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { raw?($0); plugins.handle($0) }

    // The message menu.
    app.actions.addMenu({ message, items in
        var more: [MenuItem] = []
        if windows.isPlugin(message) { more.append(MenuItem("plugin.install", "", alkuL("Установить плагин", "Install Plugin"), icon: "menu_apps")) }
        more += plugins.actions(for: message).enumerated().map { MenuItem("plugin:\($0.offset)", "", $0.element.title, icon: "menu_apps") }
        return more.isEmpty ? items : items + [.separator] + more
    }, pick: { id, message in
        if id == "plugin.install" { windows.install(from: message); return true }
        guard id.hasPrefix("plugin:"), let index = Int(id.dropFirst("plugin:".count)) else { return false }
        let actions = plugins.actions(for: message)
        if actions.indices.contains(index) { actions[index].run(message) }
        return true
    })

    // Settings ▸ AlkuGram ▸ Plugins.
    let pages = app.settings.alkuExtraPages
    app.settings.alkuExtraPages = { pages() + [windows.page()] }
    plugins.onChange = { [weak settings = app.settings] in
        settings?.alkuGramChanged()
        LoomTransaction.flush()
    }

    guard demo || shot == nil else { print("alkugram: plugins run in demo mode only for shots"); return }
    app.after(0) { plugins.start() }
    windows.demoOptions()
}

nonisolated(unsafe) var pluginWindows: PluginWindows?

@MainActor
final class PluginWindows {
    let app: AppContext
    nonisolated(unsafe) let plugins: PluginManager
    /// Asks the plugin whose settings are open for its rows again.
    private var refreshSettings: () -> Void = {}

    init(_ app: AppContext) {
        self.app = app
        // One folder for every account, as on the Mac; a demo's or a test account's is its own.
        let own = demo || testDC || explicitDirectory != nil
        let folder = own ? URL(fileURLWithPath: directory).appendingPathComponent("plugins") : AccountsDirectory.defaultRoot().deletingLastPathComponent().appendingPathComponent("plugins")
        plugins = PluginManager(account: app.account, folder: folder)
        plugins.isRussian = { Strings.shared.language == "ru" }
        if app.flag("--plugin-log") { plugins.log = { print("alkugram: \($0)") } }
        plugins.interface = .init(
            toast: { [unowned self] name, text in MainActor.assumeIsolated { if !isLocked { self.app.modals.toast(text, title: name); LoomTransaction.flush() } } },
            dialog: { [unowned self] name, kind, title, text, initial, done in MainActor.assumeIsolated { dialog(name, kind, title, text, initial, done) } },
            copy: { TextClipboard.copy(FormattedText($0)) },
            notify: { [unowned self] name, title, text in MainActor.assumeIsolated { notify(name, title, text) } },
            composer: { [weak pane = app.pane] in
                guard let pane, pane.editing == nil, windowLock?.isLocked != true, let chat = pane.writeChatId else { return nil }
                return (chat, pane.field.content.text, { pane.field.set(FormattedText($0)); LoomTransaction.flush() })
            })
    }

    private var isLocked: Bool { windowLock?.isLocked == true }

    // MARK: What plugins show. Always under the plugin's name, so that none can pass for AlkuGram.

    private func dialog(_ name: String, _ kind: String, _ title: String, _ text: String, _ initial: String, _ answer: @escaping (Any?) -> Void) {
        guard !isLocked else { answer(nil); return }
        // What it does with the answer may change its settings.
        let done: (Any?) -> Void = { [weak self] value in
            answer(value)
            self?.app.after(0.3) { self?.refreshSettings() }
        }
        let heading = title.isEmpty ? name : "\(name): \(title)", strings = app.strings
        switch kind {
        case "confirm":
            app.modals.openAlert(title: heading, text: text, buttons: [.init("ok", strings("Alert.OK", fallback: "OK"), .accent), .init("cancel", strings("Alert.Cancel", fallback: "Cancel"))]) { button, _ in done(button == "ok") }
        case "prompt":
            let form = ModalForm(title: heading, sections: [.init(footer: text, rows: [.text("text", value: initial)])], ok: strings("Alert.OK", fallback: "OK"), cancel: strings("Alert.Cancel", fallback: "Cancel"))
            app.modals.openForm(form) { done($0?.text("text")) }
        default: app.modals.info(title: heading, text: text) { done(nil) }
        }
        LoomTransaction.flush()
    }

    private func notify(_ name: String, _ title: String, _ text: String) {
        print("alkugram: a notification of the plugin \(name)" + (demo ? ": \(title) — \(text)" : ""))
        guard let desktopNotifier else { if !isLocked { app.modals.toast(text, title: "\(name): \(title)") }; return }
        // Behind the passcode only whose it is.
        let note = isLocked ? DesktopNotification(chatId: 0, messageId: 0, title: name, body: alkuL("Уведомление плагина", "A plugin's notification"))
            : DesktopNotification(chatId: 0, messageId: 0, title: "\(name): \(title)", body: text)
        desktopNotifier.show(note)
    }

    // MARK: The page (AlkuGramSettingsController.pluginRows on the Mac)

    nonisolated func page() -> AlkuGramPage {
        let items = plugins.items()
        var rows = items.map { item -> AlkuGramRow in
            var info = item.info.description
            if let error = item.error { info = "⚠️ " + error } else if !item.info.author.isEmpty { info = info.isEmpty ? item.info.author : "\(info) · \(item.info.author)" }
            return AlkuGramRow("plugin:" + item.info.id, "\(item.info.name) \(item.info.version)", info: info, isOn: { item.isEnabled }) { [weak self] isOn in
                MainActor.assumeIsolated { self?.setEnabled(item.info.id, isOn) }
            }
        }
        func choice(_ id: String, _ title: String, _ options: [String], _ choose: @escaping @MainActor (Int) -> Void) {
            rows.append(AlkuGramRow(id, title, options: { options.enumerated().map { ($0.offset, $0.element) } }) { value in
                if options.indices.contains(value) { MainActor.assumeIsolated { choose(value) } }
            })
        }
        choice("plugins.install", alkuL("Установить из файла…", "Install from File…"), [alkuL("Выбрать файл .js или .plugin…", "Choose a .js or .plugin File…")]) { [weak self] _ in self?.chooseFile() }
        let examples = plugins.examples
        choice("plugins.examples", alkuL("Примеры", "Examples"), examples.map(\.title)) { [weak self] index in
            self?.offer(examples[index].source, from: alkuL("Примеры AlkuGram", "AlkuGram's examples"))
        }
        let withSettings = items.filter { $0.isRunning && $0.hasSettings }
        if !withSettings.isEmpty { choice("plugins.settings", alkuL("Настройки плагина", "Plugin Settings"), withSettings.map(\.info.name)) { [weak self] in self?.showSettings(withSettings[$0].info.id) } }
        if !items.isEmpty {
            choice("plugins.access", alkuL("Что разрешено плагину", "What a Plugin May Do"), items.map(\.info.name)) { [weak self] in self?.showAccess(items[$0]) }
            choice("plugins.remove", alkuL("Удалить плагин", "Remove Plugin"), items.map(\.info.name)) { [weak self] in self?.remove(items[$0]) }
        }
        return AlkuGramPage(id: "plugins", title: alkuL("Плагины", "Plugins"), summary: alkuL("JavaScript- и Python-плагины AlkuGram", "AlkuGram JavaScript and Python plugins"),
                            footer: alkuL("Плагины .js и .plugin (Python), как на iPhone. Каждый работает в отдельном закрытом процессе: без файлов, программ и паролей, и делает только то, что показано при установке. Файл из чата ставится через меню сообщения.",
                                          "Plugins .js and .plugin (Python), as on iPhone. Each runs in a closed process of its own: no files, programs or passwords, and it does only what was shown when it was installed. A file from a chat is installed from the message's menu."), rows: rows)
    }

    private func setEnabled(_ id: String, _ isOn: Bool) {
        // A file nobody agreed to, or one that changed since: its window first.
        guard let offer = plugins.setEnabled(id, isOn) else { return }
        show(offer)
    }

    private func remove(_ item: PluginManager.Item) {
        app.after(0) { [self] in
            guard await app.modals.confirm(title: alkuL("Удалить плагин", "Remove Plugin"), text: alkuL("Плагин «\(item.info.name)» и его настройки будут удалены.", "The plugin “\(item.info.name)” and its settings will be removed."),
                                           ok: alkuL("Удалить", "Remove"), destructive: true) else { return }
            plugins.remove(item.info.id)
        }
    }

    private func showAccess(_ item: PluginManager.Item) {
        let rights = item.permissions.map { "• " + plugins.permissionTitle($0) }.joined(separator: "\n")
        let from = item.from.map { alkuL("Откуда: ", "From: ") + $0 } ?? alkuL("Установка не подтверждена.", "Nobody agreed to its installation.")
        app.modals.info(title: "\(item.info.name) \(item.info.version)", text: (rights.isEmpty ? alkuL("Только свои настройки и подсказки в окне.", "Only its own settings and notices in the window.") : rights) + "\n\n" + from)
    }

    // MARK: Installing

    private func chooseFile() {
        FileChooser.open(title: alkuL("Выберите плагин", "Choose a Plugin"), media: false) { [weak self] paths in
            MainActor.assumeIsolated { if let path = paths.first { self?.offer(file: path) } }
        }
    }

    func offer(file path: String, from: String? = nil) {
        let name = (path as NSString).lastPathComponent
        // Not a device or a pipe, which would never end, and no more than a plugin may be.
        let values = try? URL(fileURLWithPath: path).resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, (values?.fileSize ?? .max) <= PluginLimits.source, let source = try? String(contentsOfFile: path, encoding: .utf8) else {
            app.modals.info(text: alkuL("Не удалось прочитать файл плагина (UTF-8, до 2 МБ).", "The plugin's file can't be read (UTF-8, up to 2 MB)."))
            return
        }
        offer(source, from: from ?? alkuL("Файл ", "The file ") + PluginInfo.shown(name))
    }

    private func offer(_ source: String, from: String) {
        // The check of a large source takes a while.
        let plugins = plugins
        Task { @MainActor [self] in
            nonisolated(unsafe) let manager = plugins
            let offer = await Task.detached { manager.offer(source, from: from) }.value
            guard let offer else {
                app.modals.info(text: alkuL("В файле нет заголовка // @name", "The file has no // @name header"))
                return
            }
            show(offer)
        }
    }

    private func show(_ offer: PluginManager.Offer) {
        let info = offer.info
        func row(_ id: String, _ title: String, _ detail: String = "") -> Value { .record(["id": .string(id), "title": .string(title), "detail": .string(detail)]) }
        var may = offer.permissions.map { row($0.rawValue, plugins.permissionTitle($0), $0 == .network && !offer.scan.hosts.isEmpty ? alkuL("Адреса в коде: ", "Addresses in the code: ") + offer.scan.hosts.prefix(8).joined(separator: ", ") : "") }
        may.append(row("own", alkuL("Хранит свои настройки и показывает подсказки в окне", "Keeps its own settings and shows notices in the window")))
        let warning = offer.replaces.map { alkuL("Заменит установленный «\($0.name) \($0.version)» и получит его настройки и данные.", "Replaces the installed “\($0.name) \($0.version)” and gets its settings and data.") } ?? ""
        let findings = offer.scan.findings.sorted { $0.level > $1.level }
        var facts = [alkuL("Версия ", "Version ") + info.version + (info.isPython ? " · Python" : " · JavaScript")]
        facts.append(info.author.isEmpty ? alkuL("Автор не указан", "No author given") : alkuL("Автор (по словам файла): ", "Author (the file says): ") + info.author)
        facts.append(alkuL("Откуда: ", "From: ") + offer.from)
        // The button says what it does; the switch is below, past a long list.
        func button(_ enable: Bool) -> String { enable ? alkuL("Установить и включить", "Install and Turn On") : alkuL("Установить", "Install") }
        let modal = app.modals.open("alkugram.plugin.install", title: alkuL("Установить плагин?", "Install This Plugin?"), button: button(offer.scan.level < .danger), cancel: app.strings("Alert.Cancel", fallback: "Cancel"), state: [
            "name": .string(info.name), "about": .string(info.description), "facts": .list(facts.map { .string($0) }), "warning": .string(warning), "permissions": .list(may),
            "findings": .list(findings.map { .record(["title": .string($0.title), "detail": .string($0.detail), "level": .string("\($0.level)")]) }),
            // What the check calls dangerous does not start by itself.
            "enable": .bool(offer.scan.level < .danger),
            "texts": .record(["may": .string(alkuL("Плагин сможет", "The plugin will be able to")), "found": .string(alkuL("Проверка кода", "The check of its code")), "enable": .string(alkuL("Включить сразу", "Turn on now")),
                              "note": .string(alkuL("Другого он не сможет: ни файлов, ни программ, ни паролей. Секретные чаты и коды входа ему не видны. Проверка кода — подсказка, а не гарантия.",
                                                    "Nothing else: no files, no programs, no passwords. Secret chats and sign-in codes are closed to it. The check of its code is a hint, not a guarantee."))]),
        ], width: 380) { _ in }
        modal?.onEmit = { [weak modal] name, args in if name == "enabled" { modal?.button = button(args.first?.isTruthy == true) } }
        modal?.onPrimary = { [weak self, weak modal] in
            guard let self, let modal else { return true }
            let enable = modal.view.runtime.value(of: "enable")?.isTruthy == true
            modal.finish(.null)
            self.finish(offer, enable)
            return true
        }
    }

    private func finish(_ offer: PluginManager.Offer, _ enable: Bool) {
        let isDone = plugins.install(offer, enable: enable)
        app.modals.toast(isDone ? alkuL("Плагин «\(offer.info.name)» установлен", "Plugin “\(offer.info.name)” installed") : alkuL("Не удалось сохранить плагин", "The plugin could not be saved"))
    }

    // MARK: A message with a plugin

    nonisolated func isPlugin(_ message: HistoryMessage) -> Bool {
        guard message.contentType == "messageDocument", let size = message.file?.int("size"), size <= PluginLimits.source else { return false }
        let name = message.fileName.lowercased()
        return name.hasSuffix(".js") || name.hasSuffix(".plugin")
    }

    func install(from message: HistoryMessage) {
        guard let id = message.file?.int("id") else { return }
        let store = app.account.store
        let sender = message.senderUserId.flatMap { store.users[$0]?.name } ?? message.senderChatId.flatMap { store.chats[$0]?.title } ?? ""
        let chat = store.chats[message.chatId]?.title ?? ""
        let place = [sender, chat].filter { !$0.isEmpty }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.map { PluginInfo.shown($0) }.joined(separator: ", ")
        let from = PluginInfo.shown(message.fileName) + (place.isEmpty ? "" : alkuL(", сообщение: ", ", a message from ") + place)
        app.account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 32, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let path = file.object("local")?.string("path"), !path.isEmpty, file.object("local")?.bool("is_downloading_completed") == true else {
                    self.app.modals.info(text: alkuL("Файл не загрузился.", "The file did not download."))
                    return
                }
                self.offer(file: path, from: from)
                LoomTransaction.flush()
            }
        }
    }

    // MARK: A plugin's settings

    func showSettings(_ id: String) {
        guard let item = plugins.items().first(where: { $0.info.id == id }) else { return }
        plugins.settings(id) { [weak self] rows in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let rows, !rows.isEmpty else { self.app.modals.info(title: item.info.name, text: alkuL("У этого плагина нет настроек.", "This plugin has no settings.")); return }
                var shown = PluginRows(rows)
                let modal = self.app.modals.open("alkugram.plugin.settings", title: item.info.name, button: self.app.strings("Modal.Done", fallback: "Done"), state: ["sections": shown.sections], width: 380) { [weak self] _ in self?.refreshSettings = {} }
                modal?.onPrimary = { [weak modal] in modal?.finish(.null); return true }
                // Its handlers may change other rows: they are asked for again.
                let refresh: () -> Void = { [weak self, weak modal] in
                    self?.plugins.settings(id) { rows in
                        guard let rows, let modal else { return }
                        shown = PluginRows(rows)
                        modal.view.runtime.set("sections", shown.sections)
                        modal.view.updateNow()
                        LoomTransaction.flush()
                    }
                }
                self.refreshSettings = refresh
                modal?.onEmit = { [weak self] name, args in
                    guard name == "tap", let index = args.first?.asString.flatMap({ Int($0.dropFirst()) }), shown.rows.indices.contains(index) else { return }
                    MainActor.assumeIsolated { self?.tap(id, shown.rows[index], index, refresh) }
                }
                LoomTransaction.flush()
            }
        }
    }

    private func tap(_ id: String, _ row: [String: Any], _ index: Int, _ refresh: @escaping () -> Void) {
        let title = PluginInfo.shown(row["text"] as? String ?? "")
        guard let key = row["key"] as? String else {
            plugins.clickSetting(id, index: index)
            refresh()
            return
        }
        func set(_ value: Any) { plugins.setSetting(id, key: key, value: value); refresh() }
        switch row["type"] as? String {
        case "switch": set(!PluginRows.isOn(row["value"]))
        case "selector", "select":
            let items = row["items"] as? [String] ?? []
            app.showMenu(items.enumerated().map { MenuItem("\($0.offset)", "", PluginInfo.shown($0.element)) }, at: app.modalMenuPoint) { if let index = Int($0) { set(index) } }
        default:
            let form = ModalForm(title: title, sections: [.init(footer: PluginInfo.shown(row["subtext"] as? String ?? "", limit: 300), rows: [.text("text", placeholder: title, value: PluginRows.text(row["value"]))])])
            app.modals.openForm(form) { values in if let values { set(values.text("text")) } }
        }
    }

    // MARK: Demo

    func demoOptions() {
        if let path = app.option("--plugin-offer") { app.after(0.6) { [self] in offer(file: path) } }
        if let id = app.option("--plugin-settings") { app.after(2) { [self] in showSettings(id) } }
        guard let server = app.demo?.server else { return }
        for path in app.option("--plugin")?.split(separator: ",").map(String.init) ?? [] {
            app.after(0.1) { [self] in
                guard let source = try? String(contentsOfFile: path, encoding: .utf8), let offer = plugins.offer(source, from: path) else { print("alkugram: \(path) is no plugin"); return }
                plugins.install(offer, enable: true)
            }
        }
        if let path = app.option("--plugin-doc") {
            app.after(0.4) { [self] in
                guard let chat = app.pane.chatId else { return }
                let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
                let file: [String: Any] = ["@type": "file", "id": 39_900, "size": size, "local": ["@type": "localFile", "is_downloading_completed": true, "path": path] as [String: Any]]
                server.on("downloadFile", when: { $0.int("file_id") == 39_900 }) { _ in TDObject(file) }
                server.push(TDObject("updateNewMessage", ["message": [
                    "@type": "message", "id": Int64(99_900) << 20, "chat_id": chat, "date": Int(Date().timeIntervalSince1970), "is_outgoing": false,
                    "sender_id": ["@type": "messageSenderUser", "user_id": app.account.store.chats[chat]?.userId ?? 2002] as [String: Any],
                    "content": ["@type": "messageDocument", "caption": ["@type": "formattedText", "text": ""] as [String: Any],
                                "document": ["@type": "document", "file_name": (path as NSString).lastPathComponent, "mime_type": "text/javascript", "document": file] as [String: Any]] as [String: Any],
                ] as [String: Any]]))
            }
        }
    }
}

/// The rows of a plugin's settings as the window shows them: cards between headers.
struct PluginRows {
    let rows: [[String: Any]]
    init(_ rows: [[String: Any]]) { self.rows = rows }

    static func isOn(_ value: Any?) -> Bool { (value as? Bool) ?? (value as? NSNumber)?.boolValue ?? false }
    static func text(_ value: Any?) -> String { value.map { $0 is NSNull ? "" : "\($0)" } ?? "" }

    var sections: Value {
        var sections: [(header: String, rows: [Value], footer: String)] = [("", [], "")]
        for (index, row) in rows.enumerated() {
            let type = row["type"] as? String ?? "text", title = PluginInfo.shown(row["text"] as? String ?? "", limit: 200)
            if type == "header" { sections.append((title, [], "")); continue }
            if type == "divider" { sections[sections.count - 1].footer = title; sections.append(("", [], "")); continue }
            var kind = type, value = "", isOn = false
            switch type {
            case "switch": isOn = Self.isOn(row["value"])
            case "selector", "select":
                let items = row["items"] as? [String] ?? [], picked = (row["value"] as? NSNumber)?.intValue ?? 0
                value = items.indices.contains(picked) ? PluginInfo.shown(items[picked]) : ""
            case "input": value = PluginInfo.shown(Self.text(row["value"]), limit: 40)
            default: kind = row["button"] as? Bool == true ? "button" : "text"
            }
            sections[sections.count - 1].rows.append(.record(["id": .string("r\(index)"), "kind": .string(kind), "title": .string(title), "info": .string(PluginInfo.shown(row["subtext"] as? String ?? "", limit: 300)),
                                                              "on": .bool(isOn), "value": .string(value)]))
        }
        return .list(sections.filter { !$0.header.isEmpty || !$0.rows.isEmpty || !$0.footer.isEmpty }.map { .record(["header": .string($0.header), "rows": .list($0.rows), "footer": .string($0.footer)]) })
    }
}
