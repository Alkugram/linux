import AlkuCore
import AlkuPluginKit
import Foundation
import TDClient

/// AlkuGram's plugins (docs/plugins.md): AlkuGramPluginManager of the Mac over a process for each plugin. It owns the files, what the
/// user agreed to, and the processes, and does what plugins ask for when they may. Main thread only.
public final class PluginManager {
    /// What the manager asks of the window. Every text in them is a plugin's: `name` says whose.
    public struct Interface {
        public var toast: (_ name: String, _ text: String) -> Void
        /// kind: "alert", "confirm" or "prompt"; the completion gets nil (cancelled), a Bool or the text.
        public var dialog: (_ name: String, _ kind: String, _ title: String, _ text: String, _ initial: String, _ done: @escaping (Any?) -> Void) -> Void
        public var copy: (String) -> Void
        public var notify: (_ name: String, _ title: String, _ text: String) -> Void
        /// The open chat's message field; nil when none shows.
        public var composer: () -> (chatId: Int64, text: String, set: (String) -> Void)?

        public init(toast: @escaping (String, String) -> Void = { _, _ in }, dialog: @escaping (String, String, String, String, String, @escaping (Any?) -> Void) -> Void = { $5(nil) },
                    copy: @escaping (String) -> Void = { _ in }, notify: @escaping (String, String, String) -> Void = { _, _, _ in },
                    composer: @escaping () -> (chatId: Int64, text: String, set: (String) -> Void)? = { nil }) {
            self.toast = toast
            self.dialog = dialog
            self.copy = copy
            self.notify = notify
            self.composer = composer
        }
    }

    /// A plugin as the page lists it.
    public struct Item {
        public var info: PluginInfo
        public var isEnabled: Bool
        public var isRunning: Bool
        public var error: String?
        public var permissions: [PluginPermission]
        /// Where it came from; nil for a file nobody agreed to.
        public var from: String?
        public var hasSettings: Bool
    }

    /// A plugin the user is asked about: what the install window shows. Nothing of it has run.
    public struct Offer {
        public var info: PluginInfo
        public var from: String
        public var permissions: [PluginPermission]
        public var scan: PluginScan
        /// The installed plugin with the same id: its settings go to the new one.
        public var replaces: PluginInfo?
        let source: String
    }

    public let account: Account
    public var interface = Interface()
    /// The host program, and requests to this computer: for tests.
    public var hostURL = PluginProcess.hostURL
    public var allowsLocalRequests = false
    public var isRussian: () -> Bool = { false }
    /// The list or a plugin's state changed.
    public var onChange: (() -> Void)?
    public var log: (String) -> Void = { _ in }

    private let store: PluginStore
    private var running: [String: Running] = [:]
    private var errors: [String: String] = [:]
    private var isStarted = false
    private var nextCall = 1

    public init(account: Account, folder: URL) {
        self.account = account
        store = PluginStore(folder: folder)
    }

    func said(_ ru: String, _ en: String) -> String { isRussian() ? ru : en }
    public var folder: URL { store.folder }

    // MARK: The list

    public func items() -> [Item] {
        store.ids().compactMap { id in
            guard let source = store.source(id), var info = PluginInfo(source: source) else { return nil }
            info.id = id // the file's name counts, as on the Mac
            let agreement = agreement(id, source), plugin = running[id]
            var error = errors[id] ?? store.state.stopped[id].map(stopText)
            if agreement == nil, store.state.agreements[id] != nil { error = said("Файл изменился после установки. Включите плагин, чтобы проверить его ещё раз.", "The file changed after it was installed. Turn the plugin on to check it again.") }
            return Item(info: info, isEnabled: agreement != nil && store.state.enabled.contains(id), isRunning: plugin?.isReady == true, error: error,
                        permissions: agreement?.permissions ?? PluginPermission.asked(by: source, isPython: info.isPython), from: agreement?.from, hasSettings: plugin?.hasSettings == true)
        }.sorted { ($0.info.name.lowercased(), $0.info.id) < ($1.info.name.lowercased(), $1.info.id) }
    }

    /// What the user agreed to, if the file is still that one.
    private func agreement(_ id: String, _ source: String) -> PluginAgreement? {
        store.state.agreements[id].flatMap { !$0.hash.isEmpty && $0.hash == PluginStore.hash(source) ? $0 : nil }
    }

    /// Reads a plugin's source for the install window; nil when it is no plugin. `from`: where it came from, for the user.
    public func offer(_ source: String, from: String) -> Offer? {
        guard source.utf8.count <= PluginLimits.source, let info = PluginInfo(source: source) else { return nil }
        return Offer(info: info, from: from, permissions: PluginPermission.asked(by: source, isPython: info.isPython),
                     scan: PluginScan(source: source, isPython: info.isPython, author: info.author, russian: isRussian()), replaces: store.source(info.id).flatMap { PluginInfo(source: $0) }, source: source)
    }

    /// The user agreed to an offer.
    @discardableResult
    public func install(_ offer: Offer, enable: Bool) -> Bool {
        let id = offer.info.id
        stop(id)
        guard store.write(offer.source, info: offer.info) else { return false }
        errors[id] = nil
        let saved = store.change {
            $0.agreements[id] = PluginAgreement(hash: PluginStore.hash(offer.source), permissions: offer.permissions, from: offer.from, date: Date())
            $0.stopped[id] = nil
            if enable { $0.enabled.insert(id) } else { $0.enabled.remove(id) }
        }
        if saved, enable { launch(id) }
        onChange?()
        return saved
    }

    public func remove(_ id: String) {
        stop(id)
        errors[id] = nil
        store.remove(id)
        onChange?()
    }

    /// Switches a plugin. A file nobody agreed to does not go on: the offer to show for it comes back instead.
    public func setEnabled(_ id: String, _ isOn: Bool) -> Offer? {
        if isOn {
            guard let source = store.source(id) else { return nil }
            guard agreement(id, source) != nil else {
                guard var offer = offer(source, from: said("Папка плагинов", "The plugins folder")) else { return nil }
                offer.info.id = id
                offer.replaces = nil
                return offer
            }
        }
        stop(id)
        errors[id] = nil
        store.change { if isOn { $0.enabled.insert(id); $0.stopped[id] = nil } else { $0.enabled.remove(id) } }
        if isOn { launch(id) }
        onChange?()
        return nil
    }

    public func source(_ id: String) -> String? { store.source(id) }

    // MARK: Processes

    /// Starts what is enabled. Until this is called nothing runs (shots of a real account never call it).
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        for id in store.state.enabled.sorted() { launch(id) }
    }

    public func stopAll() {
        isStarted = false
        for id in running.keys { stop(id) }
        store.save()
    }

    /// A plugin's process and what it registered.
    private final class Running {
        let id: String, info: PluginInfo, permissions: Set<PluginPermission>
        let process = PluginProcess(), network = PluginNetwork()
        var isReady = false, hasOutgoing = false, hasIncoming = false, hasSettings = false
        var priority = 0, timeout = 0.0
        var actions: [String] = []
        /// Answers awaited, by call: nil when the plugin ended.
        var calls: [Int: ([String: Any]?) -> Void] = [:]
        var limits: [String: [Date]] = [:]
        init(id: String, info: PluginInfo, permissions: [PluginPermission]) {
            self.id = id
            self.info = info
            self.permissions = Set(permissions)
        }

        /// Whether one more is allowed: `count` in `seconds`.
        func allows(_ what: String, _ count: Int, _ seconds: Double = 60) -> Bool {
            let now = Date()
            var times = (limits[what] ?? []).filter { now.timeIntervalSince($0) < seconds }
            defer { limits[what] = times }
            guard times.count < count else { return false }
            times.append(now)
            return true
        }
    }

    private func launch(_ id: String) {
        guard isStarted, running[id] == nil, store.state.enabled.contains(id), let source = store.source(id), let agreement = agreement(id, source), let info = PluginInfo(source: source) else { return }
        let plugin = Running(id: id, info: info, permissions: agreement.permissions)
        plugin.network.allowsLocal = allowsLocalRequests
        running[id] = plugin
        plugin.process.onMessage = { [weak self, weak plugin] message in if let self, let plugin, self.running[id] === plugin { self.receive(message, plugin) } }
        plugin.process.onEnd = { [weak self, weak plugin] end in if let self, let plugin { self.ended(plugin, end) } }
        plugin.process.start(isPython: info.isPython, host: hostURL)
        plugin.process.send(["op": "load", "id": id, "source": source, "storage": store.storage(id), "language": isRussian() ? "ru" : "en"])
        // Longer than any load may take: the process itself is stuck.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self, weak plugin] in
            if let self, let plugin, self.running[id] === plugin, !plugin.isReady { plugin.process.hang() }
        }
    }

    private func stop(_ id: String) {
        guard let plugin = running.removeValue(forKey: id) else { return }
        plugin.process.stop()
        letGo(plugin)
    }

    private func letGo(_ plugin: Running) {
        plugin.network.cancel()
        let calls = plugin.calls.sorted { $0.key < $1.key }
        plugin.calls = [:]
        for call in calls { call.value(nil) }
        resumeWaiting()
    }

    /// A process ended by itself or was ended for hanging: the plugin is switched off, with the reason.
    private func ended(_ plugin: Running, _ end: PluginProcess.End) {
        guard running[plugin.id] === plugin else { return }
        running[plugin.id] = nil
        switch end {
        case .stopped: break
        case .engine: if errors[plugin.id] == nil { errors[plugin.id] = engineText("") }
        case .missing(let what): errors[plugin.id] = said("Не удалось запустить процесс плагина: ", "The plugin's process could not start: ") + what
        case .cage: errors[plugin.id] = stopText("cage")
        case .hung, .memory, .crashed:
            let reason = end == .hung ? "hung" : end == .memory ? "memory" : "crashed"
            errors[plugin.id] = nil
            store.change { $0.enabled.remove(plugin.id); $0.stopped[plugin.id] = reason }
            interface.toast(plugin.info.name, stopText(reason))
        }
        log("plugin \(plugin.id) ended: \(end)")
        letGo(plugin)
        onChange?()
    }

    private func stopText(_ reason: String) -> String {
        switch reason {
        case "hung": return said("Плагин завис и выключен.", "The plugin stopped answering and was turned off.")
        case "memory": return said("Плагин занял слишком много памяти и выключен.", "The plugin took too much memory and was turned off.")
        case "cage": return said("Эта система не даёт изолировать плагин, поэтому он не запущен.", "This system can't isolate the plugin, so it was not started.")
        default: return said("Плагин аварийно завершился и выключен.", "The plugin crashed and was turned off.")
        }
    }

    private func engineText(_ error: String) -> String {
        if error.isEmpty || error.contains("cannot open shared object") {
            return said("Для JavaScript-плагинов нужен JavaScriptCore: установите пакет libjavascriptcoregtk-6.0-1 (Debian, Ubuntu), javascriptcoregtk6.0 (Fedora) или webkitgtk-6.0 (Arch) и включите плагин снова.",
                        "JavaScript plugins need JavaScriptCore: install libjavascriptcoregtk-6.0-1 (Debian, Ubuntu), javascriptcoregtk6.0 (Fedora) or webkitgtk-6.0 (Arch) and turn the plugin on again.")
        }
        return error
    }

    private func setError(_ plugin: Running, _ text: String) {
        let text = String(text.prefix(500))
        log("plugin \(plugin.id): \(text)")
        guard errors[plugin.id] != text else { return }
        errors[plugin.id] = text
        onChange?()
    }

    // MARK: What plugins ask

    private static let needs: [String: PluginPermission] = [
        "send": .send, "react": .react, "input": .composer, "setInput": .composer, "fetch": .network, "notify": .notify, "copy": .clipboard,
    ]

    private func receive(_ message: [String: Any], _ plugin: Running) {
        let event = message["ev"] as? String ?? "", text = message["text"] as? String ?? ""
        func number(_ key: String) -> Int64? { (message[key] as? NSNumber)?.int64Value }
        func answer(_ fields: [String: Any]) {
            guard let token = number("token") else { return }
            plugin.process.send(["op": "answer", "token": token].merging(fields) { $1 })
        }
        if let need = Self.needs[event], !plugin.permissions.contains(need) {
            setError(plugin, said("Отказано: «\(permissionTitle(need))». При установке этого в коде не было видно.", "Refused: “\(permissionTitle(need))”. The code did not show it when it was installed."))
            answer(["error": "Not allowed: the plugin was installed without this permission", "text": ""])
            return
        }
        switch event {
        case "ready":
            plugin.isReady = true
            resumeWaiting()
            onChange?()
        case "failed":
            let error = message["error"] as? String ?? ""
            setError(plugin, message["engine"] as? Bool == true ? engineText(error) : error)
            running[plugin.id] = nil
            plugin.process.stop()
            letGo(plugin)
            onChange?()
        case "hooks":
            plugin.hasOutgoing = message["outgoing"] as? Bool ?? false
            plugin.hasIncoming = message["incoming"] as? Bool ?? false
            plugin.hasSettings = message["settings"] as? Bool ?? false
            plugin.priority = Int(clamping: number("priority") ?? 0)
            plugin.timeout = min(120, Double(number("timeout") ?? 0) / 1000)
            plugin.actions = (message["actions"] as? [String] ?? []).prefix(10).map { PluginInfo.title($0) }
            if plugin.isReady { onChange?() }
        case "sent", "rows":
            if let call = number("call"), let done = plugin.calls.removeValue(forKey: Int(clamping: call)) { done(message) }
        case "error": setError(plugin, text)
        case "log": log("plugin \(plugin.id): \(text.prefix(1000))")
        case "toast": if plugin.allows("toast", 5, 10) { interface.toast(plugin.info.name, String(text.prefix(300))) }
        case "copy": if plugin.allows("copy", 20) { interface.copy(text) }
        case "notify": if plugin.allows("notify", 20) { interface.notify(plugin.info.name, String((message["title"] as? String ?? "").prefix(200)), String(text.prefix(500))) }
        case "dialog":
            guard plugin.allows("dialog", 6) else {
                setError(plugin, said("Слишком много окон подряд.", "Too many windows in a row."))
                answer(["value": NSNull()])
                return
            }
            interface.dialog(plugin.info.name, message["kind"] as? String ?? "alert", String((message["title"] as? String ?? "").prefix(200)), String(text.prefix(2000)), message["initial"] as? String ?? "") { value in
                answer(["value": value ?? NSNull()])
            }
        case "input":
            let field = interface.composer().flatMap { isClosed($0.chatId) ? nil : $0 }
            answer(["text": field?.text ?? ""])
        case "setInput":
            guard let field = interface.composer(), !isClosed(field.chatId), number("chat") == nil || number("chat") == field.chatId else { return }
            field.set(text)
        case "store", "storeAll":
            var values = store.storage(plugin.id)
            if event == "storeAll" { values = message["values"] as? [String: Any] ?? [:] } else if let key = message["key"] as? String { values[key] = message["value"] }
            if !store.setStorage(plugin.id, values) { setError(plugin, said("Хранилище плагина переполнено (1 МБ).", "The plugin's storage is full (1 MB).")) }
        case "fetch":
            guard plugin.allows("fetch", 120) else { answer(["error": "Too many requests"]); return }
            plugin.network.fetch(message) { [weak self, weak plugin] result in
                if let self, let plugin, self.running[plugin.id] === plugin { answer(result) }
            }
        case "send": if let chat = number("chat") { sendMessage(plugin, chat, text, reply: number("reply")) }
        case "react": if let chat = number("chat"), let id = number("message") { react(plugin, chat, id, message["emoji"] as? String ?? "") }
        default: break
        }
    }

    public func permissionTitle(_ permission: PluginPermission) -> String {
        switch permission {
        case .outgoing: return said("Видит и меняет текст, который вы отправляете", "Sees and changes the text you send")
        case .incoming: return said("Читает входящие сообщения", "Reads incoming messages")
        case .menu: return said("Пункты в меню сообщения: видит выбранное сообщение", "Items in the message menu: sees the message you pick")
        case .send: return said("Отправляет сообщения от вашего имени", "Sends messages as you")
        case .react: return said("Ставит реакции от вашего имени", "Sets reactions as you")
        case .composer: return said("Читает и меняет поле ввода", "Reads and changes the message field")
        case .network: return said("Выходит в интернет", "Uses the internet")
        case .notify: return said("Показывает уведомления", "Shows notifications")
        case .clipboard: return said("Пишет в буфер обмена", "Writes to the clipboard")
        }
    }

    // MARK: Chats

    /// Chats that do not exist for plugins: hidden ones (also while the user has their space open), secret ones, rooms that are no chats, and Telegram's own, which sign-in codes come from.
    public func isClosed(_ chat: Int64) -> Bool {
        account.client.veil.isHidden(chat) || TDRooms.contains(chat) || HistoryStore.isSecret(chat) || account.store.chats[chat]?.type == "chatTypeSecret" || [777_000, 489_000].contains(chat)
    }

    /// The server's number of a message, 0 for one that is not there yet.
    static func serverId(_ id: Int64) -> Int64 { id > 0 && id & 0xFFFFF == 0 ? id >> 20 : 0 }

    private func sendMessage(_ plugin: Running, _ chat: Int64, _ text: String, reply: Int64?) {
        guard !text.isEmpty, account.store.chats[chat] != nil, !isClosed(chat) else {
            setError(plugin, said("Сообщение не отправлено: в этот чат плагинам писать нельзя.", "Not sent: plugins can't write to this chat."))
            return
        }
        guard plugin.allows("send", 20) else {
            setError(plugin, said("Не больше 20 сообщений в минуту.", "At most 20 messages a minute."))
            return
        }
        let failed: Account.SendCompletion = { [weak self, weak plugin] result in
            if case .failure(let error) = result, let self, let plugin { self.setError(plugin, self.said("Не отправлено: ", "Not sent: ") + error.message) }
        }
        guard let reply, reply > 0, reply < 1 << 31 else { account.sendText(text, to: chat, completion: failed); return }
        // The answer goes to the topic of what it answers.
        account.client.send(TDObject("getMessage", ["chat_id": chat, "message_id": reply << 20])) { [weak self] message in
            guard let self else { return }
            var options = SendOptions(reply: message.type == "message" ? .message(reply << 20) : nil)
            if let topic = SendOptions.Topic(message.object("topic_id")) { options.topic = topic }
            self.account.sendText(text, to: chat, options: options, completion: failed)
        }
    }

    /// The Mac's setMessageReactions: one emoji in place of what the user had, or none.
    private func react(_ plugin: Running, _ chat: Int64, _ id: Int64, _ emoji: String) {
        guard id > 0, id < 1 << 31, account.store.chats[chat] != nil, !isClosed(chat), emoji.count <= 4 else { return }
        guard plugin.allows("react", 20) else {
            setError(plugin, said("Не больше 20 реакций в минуту.", "At most 20 reactions a minute."))
            return
        }
        let place: [String: Any] = ["chat_id": chat, "message_id": id << 20]
        account.client.send(TDObject("getMessage", place)) { [weak self] message in
            guard let self, message.type == "message" else { return }
            let mine = message.object("interaction_info")?.object("reactions")?.objects("reactions").filter { $0.bool("is_chosen") }.compactMap { $0.object("type") } ?? []
            for type in mine where type.string("emoji") != emoji && type.type != "reactionTypePaid" {
                self.account.client.send(TDObject("removeMessageReaction", place.merging(["reaction_type": type.fields]) { $1 }))
            }
            guard !emoji.isEmpty, !mine.contains(where: { $0.string("emoji") == emoji }) else { return }
            let type: [String: Any] = ["@type": "reactionTypeEmoji", "emoji": emoji]
            self.account.client.send(TDObject("addMessageReaction", place.merging(["reaction_type": type, "is_big": false, "update_recent_reactions": false]) { $1 })) { [weak self, weak plugin] result in
                if result.type == "error", let self, let plugin { self.setError(plugin, self.said("Реакция не поставлена: ", "No reaction: ") + (result.string("message") ?? "")) }
            }
        }
    }

    // MARK: Incoming messages

    /// Every TDLib update. New messages from others go to the plugins that listen, muted chats included.
    public func handle(_ update: TDObject) {
        guard update.type == "updateNewMessage", let message = update.object("message"), !message.bool("is_outgoing"), let chat = message.int("chat_id"), !isClosed(chat) else { return }
        if let sender = message.object("sender_id")?.int("user_id"), [777_000, 489_000].contains(sender) { return }
        let listeners = running.values.filter { $0.isReady && $0.hasIncoming && $0.permissions.contains(.incoming) }
        guard !listeners.isEmpty else { return }
        let content = message.object("content"), text = (content?.object("text") ?? content?.object("caption"))?.string("text") ?? ""
        let sender = message.object("sender_id")
        let object = messageObject(id: message.int("id") ?? 0, chat: chat, text: text, isOutgoing: false, date: Int(message.int("date") ?? 0), user: sender?.int("user_id"), senderChat: sender?.int("chat_id"))
        for plugin in listeners.sorted(by: { $0.id < $1.id }) { plugin.process.send(["op": "incoming", "message": object]) }
    }

    private func messageObject(id: Int64, chat: Int64, text: String, isOutgoing: Bool, date: Int, user: Int64?, senderChat: Int64?) -> [String: Any] {
        var object: [String: Any] = ["id": Self.serverId(id), "chatId": chat, "text": text, "outgoing": isOutgoing, "date": date]
        if let known = account.store.chats[chat] {
            object["chatTitle"] = known.title
            object["isPrivate"] = known.type == "chatTypePrivate"
        }
        let from = user ?? senderChat ?? (isOutgoing ? account.store.myId : nil)
        if let from {
            object["fromId"] = from
            object["fromName"] = account.store.users[from]?.name ?? account.store.chats[from]?.title ?? ""
        }
        return object
    }

    // MARK: The message menu

    public struct Action {
        public var title: String
        public let run: (HistoryMessage) -> Void
    }

    /// Items plugins added to a message's menu.
    public func actions(for message: HistoryMessage) -> [Action] {
        guard !message.isService, !isClosed(message.chatId) else { return [] }
        return running.values.filter { $0.isReady && $0.permissions.contains(.menu) }.sorted { ($0.info.isPython ? 1 : 0, $0.id) < ($1.info.isPython ? 1 : 0, $1.id) }.flatMap { plugin in
            plugin.actions.enumerated().map { index, title in
                Action(title: title) { [weak self, weak plugin] message in
                    guard let self, let plugin else { return }
                    // HistoryMessage.text names a file or a sticker in words; plugins get what was written.
                    let text = message.contentType == "messageText" ? message.text : message.caption
                    plugin.process.send(["op": "action", "index": index, "message": self.messageObject(id: message.id, chat: message.chatId, text: text, isOutgoing: message.isOutgoing, date: message.date,
                                                                                                       user: message.senderUserId, senderChat: message.senderChatId)])
                }
            }
        }
    }

    // MARK: Settings pages

    /// The rows of a plugin's settings (type, text, subtext, key, value, items, button); nil when it does not answer.
    public func settings(_ id: String, done: @escaping ([[String: Any]]?) -> Void) {
        guard let plugin = running[id], plugin.isReady, plugin.hasSettings else { done(nil); return }
        call(plugin, ["op": "settings"], seconds: 40) { done($0.map { ($0["rows"] as? [[String: Any]] ?? []).prefix(100).map { $0 } }) }
    }
    public func setSetting(_ id: String, key: String, value: Any) { running[id]?.process.send(["op": "set", "key": key, "value": value]) }
    public func clickSetting(_ id: String, index: Int) { running[id]?.process.send(["op": "click", "index": index]) }

    private func call(_ plugin: Running, _ message: [String: Any], seconds: Double, done: @escaping ([String: Any]?) -> Void) {
        let call = nextCall
        nextCall += 1
        plugin.calls[call] = done
        plugin.process.send(message.merging(["call": call]) { $1 })
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak plugin] in plugin?.calls.removeValue(forKey: call)?(nil) }
    }

    // MARK: The send hook

    public enum Outcome: Equatable {
        case send(String)
        case cancelled
        /// Not sent: the text goes back into the field, and the user is told why.
        case failed(String)
    }

    private struct Job {
        var text: String, chat: Int64, reply: Int64?
        var done: (Outcome) -> Void
    }
    private var jobs: [Job] = [], isBusy = false

    /// Whether a text sent to this chat goes through plugins; also while one that will want it is still starting.
    public func wantsOutgoing(_ chat: Int64) -> Bool { !isClosed(chat) && running.values.contains(where: takesOutgoing) }

    private func takesOutgoing(_ plugin: Running) -> Bool { plugin.permissions.contains(.outgoing) && (plugin.hasOutgoing || !plugin.isReady) }

    /// Runs every plugin's handler over the text, one text at a time and in order: Python's by priority, then JavaScript's by id, as
    /// on the Mac. `reply`: TDLib's id of the message it answers.
    public func processOutgoing(_ text: String, chat: Int64, reply: Int64?, done: @escaping (Outcome) -> Void) {
        guard !isClosed(chat) else { done(.send(text)); return }
        jobs.append(Job(text: text, chat: chat, reply: reply, done: done))
        nextJob()
    }

    private func resumeWaiting() { DispatchQueue.main.async { [weak self] in self?.nextJob() } }

    private func nextJob() {
        guard !isBusy, let job = jobs.first, !running.values.contains(where: { !$0.isReady && takesOutgoing($0) }) else { return }
        jobs.removeFirst()
        isBusy = true
        let plugins = running.values.filter(takesOutgoing).sorted {
            $0.info.isPython != $1.info.isPython ? $0.info.isPython : $0.info.isPython && $0.priority != $1.priority ? $0.priority > $1.priority : $0.id < $1.id
        }
        var chat: [String: Any] = ["id": job.chat, "title": account.store.chats[job.chat]?.title ?? ""]
        switch account.store.chats[job.chat]?.type {
        case "chatTypePrivate": chat["type"] = "private"
        case "chatTypeBasicGroup": chat["type"] = "group"
        case "chatTypeSupergroup": chat["type"] = "channel" // groups of this kind too, as on the Mac
        default: chat["type"] = "other"
        }
        if let reply = job.reply { chat["replyToId"] = Self.serverId(reply) }
        step(plugins[...], job.text, chat) { [weak self] outcome in
            job.done(outcome)
            self?.isBusy = false
            self?.nextJob()
        }
    }

    private func step(_ plugins: ArraySlice<Running>, _ text: String, _ chat: [String: Any], done: @escaping (Outcome) -> Void) {
        guard let plugin = plugins.first else { done(.send(text)); return }
        let name = plugin.info.name
        // Its own time limit comes first; this one is for a process busy with something else.
        call(plugin, ["op": "outgoing", "text": text, "chat": chat], seconds: plugin.timeout + 10) { [weak self] answer in
            guard let self else { return }
            func failed(_ ru: String, _ en: String) { done(.failed(self.said(ru, en))) }
            guard let answer else { failed("\(name) не ответил.", "\(name) did not answer."); return }
            switch answer["action"] as? String {
            case "cancel": done(.cancelled)
            case "text": self.step(plugins.dropFirst(), String((answer["text"] as? String ?? text).prefix(100_000)), chat, done: done)
            default:
                if let seconds = answer["seconds"] as? Int { failed("\(name) не ответил за \(seconds) с.", "\(name) did not answer in \(seconds) s.") } else {
                    let reason = String((answer["reason"] as? String ?? "").prefix(200))
                    failed("\(name): ошибка — \(reason).", "\(name): error — \(reason).")
                }
            }
        }
    }
}
