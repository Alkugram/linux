import AlkuGramBase
import AlkuGramPlugins
import AlkuPluginKit
import AppWiring
import ChatCore
import FeatureNavigation
import Foundation
import HiddenChats
import InputDataUI
import LocalAnimations
import LoomCore
import LoomTelegram
import LoomUI
import PlatformServices
import SettingsUI
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramMedia
import TelegramUtils

final class StartAlkuGramPlugins {
    let manager: PluginManager
    private let context: () -> StartContext?, isLocked: () -> Bool
    private let messages = MetaDisposable()
    private var observers: [UUID: () -> Void] = [:]

    init(folder: URL, isLocked: @escaping () -> Bool, context: @escaping () -> StartContext?) {
        (manager, self.context, self.isLocked) = (PluginManager(folder: folder.appendingPathComponent("alkugram/plugins")), context, isLocked)
        manager.isRussian = { alkuL("ru", "en") == "ru" }
        manager.onChange = { [weak self] in self?.observers.values.forEach { $0() } }
        manager.interface = .init(
            toast: { [weak self] name, text in self?.shown { LoomAppUI.toast(text, title: name, for: $0.window) } },
            dialog: { [weak self] name, kind, title, text, initial, done in self?.dialog(name, kind, title, text, initial, done) ?? done(nil) },
            copy: { Platform.current.pasteboard.copy($0) },
            notify: { [weak self] in self?.notify($0, $1, $2) },
            composer: { [weak self] in self?.composer() },
            send: { [weak self] place, text, reply, done in self?.send(place, text, reply, done) ?? done(.closed) },
            react: { [weak self] place, id, emoji, done in self?.react(place, id, emoji, done) ?? done(.closed) })
        AlkuGramChatHooks.plugins = .init(wants: { [weak self] draft in self.map { $0.manager.wantsOutgoing($0.chat(draft.peerId, draft.peer, draft.context)) } ?? false }, run: { [weak self] in self?.rewrite($0, $1) ?? $1(.unchanged) })
        AlkuGramChatHooks.messageMenu = { [weak self] in self?.menu($0, $1) ?? [] }
    }

    func show(_ context: StartContext?) {
        guard let context else { return messages.set(nil) }
        manager.start()
        messages.set((context.account.stateManager.notificationMessages |> deliverOnMainQueue).start(next: { [weak self, weak context] batches in
            guard let self, let context, manager.listens else { return }
            for message in batches.flatMap({ $0.0 }) where message.flags.contains(.Incoming) && message.id.namespace == Namespaces.Message.Cloud && !message.containsSecretMedia { manager.handle(described(message, context)) }
        }))
    }

    func stop() {
        messages.set(nil)
        manager.stopAll()
    }

    static func dialogId(_ id: EnginePeer.Id) -> Int64 {
        let number = id.id._internalGetInt64Value()
        switch id.namespace {
        case Namespaces.Peer.CloudGroup: return -number
        case Namespaces.Peer.CloudChannel: return -1_000_000_000_000 - number
        default: return number
        }
    }

    static func peerId(_ place: PluginManager.Place) -> EnginePeer.Id? {
        func peer(_ namespace: EnginePeer.Id.Namespace, _ number: Int64) -> EnginePeer.Id? { number > 0 && number < 1 << 52 ? EnginePeer.Id(namespace: namespace, id: EnginePeer.Id.Id._internalFromInt64Value(number)) : nil }
        switch place {
        case let .dialog(id) where id > 0: return peer(Namespaces.Peer.CloudUser, id)
        case let .dialog(id) where id < -1_000_000_000_000: return peer(Namespaces.Peer.CloudChannel, -1_000_000_000_000 - id)
        case let .dialog(id): return id < 0 && id > Int64.min ? peer(Namespaces.Peer.CloudGroup, -id) : nil
        case let .chat(id):
            let known = EnginePeer.Id(id)
            return known.toInt64() == id ? peer(known.namespace, known.id._internalGetInt64Value()) : nil
        }
    }

    static func isClosed(_ id: EnginePeer.Id, _ hidden: HiddenChatsVisibility?) -> Bool {
        guard let hidden, [Namespaces.Peer.CloudUser, Namespaces.Peer.CloudGroup, Namespaces.Peer.CloudChannel].contains(id.namespace) else { return true }
        if hidden.hiddenPeerIds.contains(id) || hidden.privatePeerIds?.contains(id) == true { return true }
        return id.namespace == Namespaces.Peer.CloudUser && PluginManager.serviceIds.contains(id.id._internalGetInt64Value())
    }

    private func isClosed(_ id: EnginePeer.Id, _ context: any AccountContextProtocol) -> Bool { AlkuGramChatHooks.closedPeers().contains(id) || Self.isClosed(id, HiddenChatsContext.context(for: context.account).currentIfLoaded) }

    private func chat(_ id: EnginePeer.Id, _ peer: EnginePeer?, _ context: any AccountContextProtocol) -> PluginChat {
        let kind = [Namespaces.Peer.CloudUser: "private", Namespaces.Peer.CloudGroup: "group", Namespaces.Peer.CloudChannel: "channel"][id.namespace] ?? "other"
        return PluginChat(id: id.toInt64(), dialogId: Self.dialogId(id), title: peer?.displayTitle ?? "", kind: kind, isClosed: isClosed(id, context))
    }

    private func described(_ message: EngineRawMessage, _ context: any AccountContextProtocol) -> PluginMessage {
        PluginMessage(id: message.id.namespace == Namespaces.Message.Cloud ? Int64(message.id.id) : 0, chat: chat(message.id.peerId, message.peers[message.id.peerId].map(EnginePeer.init), context), text: message.text,
                      isOutgoing: !message.flags.contains(.Incoming), date: Int(message.timestamp), from: message.author.map { ($0.id.toInt64(), Self.dialogId($0.id), $0.displayTitle) })
    }

    private func shown(_ body: (StartContext) -> Void) {
        if !isLocked(), let context = context() { body(context) }
    }

    private func interaction() -> ChatInteraction? {
        guard !isLocked(), let context = context() else { return nil }
        return ((context.bindings.rootNavigation().controller as? LoomScreenController)?.pageSession as? ChatInterfaceController)?.chatInteraction
    }

    private func composer() -> (chat: PluginChat, text: String, set: (String) -> Void)? {
        guard let interaction = interaction(), interaction.mode.customChatContents == nil, interaction.presentation.state == .normal, interaction.presentation.interfaceState.editState == nil else { return nil }
        return (chat(interaction.peerId, interaction.presentation.peer.map(EnginePeer.init), interaction.interactionContext), interaction.presentation.effectiveInput.inputText, { [weak interaction] in interaction?.updateInput(with: $0) })
    }

    private func rewrite(_ draft: AlkuGramChatHooks.Draft, _ done: @escaping (AlkuGramChatHooks.Outcome) -> Void) {
        manager.processOutgoing(draft.text, chat: chat(draft.peerId, draft.peer, draft.context), reply: (draft.replyTo?.id).map(Int64.init)) { [weak self] outcome in
            switch outcome {
            case let .send(text): done(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .clear : .send(text))
            case .cancelled: done(.clear)
            case let .failed(why):
                self?.shown { LoomAppUI.toast(why, for: $0.window) }
                done(.keep)
            }
        }
    }

    private func open(_ place: PluginManager.Place, _ done: @escaping (PluginManager.Problem?) -> Void, _ body: @escaping (StartContext, EnginePeer) -> Void) {
        guard let context = context(), let id = Self.peerId(place), !isClosed(id, context) else { return done(.closed) }
        _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: id)) |> deliverOnMainQueue).start(next: { [weak self, weak context] peer in
            guard let self, let context, let peer, !isClosed(id, context) else { return done(.closed) }
            body(context, peer)
        })
    }

    private func send(_ place: PluginManager.Place, _ text: String, _ reply: Int64?, _ done: @escaping (PluginManager.Problem?) -> Void) {
        open(place, done) { context, peer in
            guard peer._asPeer().canSendMessage() else { return done(.closed) }
            let answered = reply.map { EngineMessage.Id(peerId: peer.id, namespace: Namespaces.Message.Cloud, id: Int32($0)) }
            let found: Signal<EngineMessage?, NoError> = answered.map { context.engine.data.get(TelegramEngine.EngineData.Item.Messages.Message(id: $0)) } ?? .single(nil)
            _ = (found |> mapToSignal { message in
                context.engine.messages.enqueueOutgoingMessage(to: peer.id, replyTo: message.map { EngineMessageReplySubject(messageId: $0.id, quote: nil, innerSubject: nil) }, threadId: message?.threadId, content: .text(text, []))
            } |> deliverOnMainQueue).start(next: { done($0.contains { $0 != nil } ? nil : .other(alkuL("сервер не принял текст", "it could not be queued"))) })
        }
    }

    private func react(_ place: PluginManager.Place, _ id: Int64, _ emoji: String, _ done: @escaping (PluginManager.Problem?) -> Void) {
        open(place, done) { context, peer in
            context.engine.messages.setMessageReactions(ids: [EngineMessage.Id(peerId: peer.id, namespace: Namespaces.Message.Cloud, id: Int32(id))], reactions: emoji.isEmpty ? [] : [.builtin(emoji)])
            done(nil)
        }
    }

    private func dialog(_ name: String, _ kind: String, _ title: String, _ text: String, _ initial: String, _ done: @escaping (Any?) -> Void) {
        guard !isLocked(), let context = context() else { return done(nil) }
        let heading = title.isEmpty ? name : "\(name): \(title)"
        switch kind {
        case "confirm": LoomAppUI.ask(text, title: heading, plain: true, for: context.window) { done($0.ok) }
        case "prompt": StartAlkuGramQuestions.ask(context, heading, text, placeholder: "", text: initial, ok: "OK", limit: LoomAsk.fieldLimit, cancelled: { done(nil) }) { done($0) }
        default: LoomAppUI.info(text, title: heading, plain: true, for: context.window) { _ in done(nil) }
        }
    }

    private func notify(_ name: String, _ title: String, _ text: String) {
        let locked = isLocked()
        Platform.current.notifications.post(PlatformNotificationRequest(identifier: "alkugram.plugin.\(UUID().uuidString)", title: locked || title.isEmpty ? name : "\(name): \(title)", body: locked ? alkuL("Уведомление плагина", "A plugin’s notification") : text,
                                                                       soundName: PlatformNotificationRequest.defaultSoundName, hasActionButton: false), completion: nil)
    }

    private func menu(_ context: any AccountContextProtocol, _ message: EngineRawMessage) -> [ContextMenuItem] {
        let icon = MenuAnimation.menu_apps.rawValue
        var items = isClosed(message.id.peerId, context) ? [] : manager.actions(in: chat(message.id.peerId, nil, context)).map { action in
            ContextMenuItem(action.title, handler: { [weak self] in if let self { action.run(self.described(message, context)) } }, itemImage: icon)
        }
        if let file = Self.pluginFile(message) { items.insert(ContextMenuItem(alkuL("Установить плагин", "Install Plugin"), handler: { [weak self] in self?.install(file, from: message, in: context) }, itemImage: icon), at: 0) }
        return items
    }

    static func pluginFile(_ message: EngineRawMessage) -> TelegramMediaFile? {
        guard message.id.peerId.namespace != Namespaces.Peer.SecretChat, let file = message.media.first as? TelegramMediaFile, let size = file.size, size <= PluginLimits.source, let name = file.fileName?.lowercased() else { return nil }
        return name.hasSuffix(".js") || name.hasSuffix(".plugin") ? file : nil
    }

    private func install(_ file: TelegramMediaFile, from message: EngineRawMessage, in context: any AccountContextProtocol) {
        let places = [message.author?.displayTitle, message.peers[message.id.peerId]?.displayTitle].compactMap { $0 }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let from = PluginInfo.shown(file.fileName ?? "") + (places.isEmpty ? "" : alkuL(", сообщение: ", ", a message from ") + places.map { PluginInfo.shown($0) }.joined(separator: ", "))
        let fetch = messageMediaFileInteractiveFetched(context: context, messageId: message.id, messageReference: MessageReference(message), file: file, userInitiated: true).start()
        _ = (context.engine.resources.data(resource: EngineMediaResource(file.resource)) |> filter { $0.isComplete } |> take(1) |> map { Optional($0.path) } |> timeout(60, queue: .mainQueue(), alternate: .single(nil)) |> deliverOnMainQueue).start(next: { [weak self] path in
            fetch.dispose()
            guard let path else { self?.shown { LoomAppUI.info(alkuL("Файл не загрузился.", "The file did not download."), title: nil, for: $0.window) }; return }
            self?.offer(file: path, from: from)
        })
    }

    func offer(file path: String, from: String? = nil) {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath(), values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, (values?.fileSize ?? .max) <= PluginLimits.source, let source = try? String(contentsOf: url, encoding: .utf8) else {
            return shown { LoomAppUI.info(alkuL("Не удалось прочитать файл плагина (UTF-8, до 2 МБ).", "The plugin’s file can’t be read (UTF-8, up to 2 MB)."), title: nil, for: $0.window) }
        }
        offer(source, from: from ?? alkuL("Файл ", "The file ") + PluginInfo.shown((path as NSString).lastPathComponent))
    }

    private func offer(_ source: String, from: String) {
        Queue.concurrentDefaultQueue().async { [manager] in
            let offer = manager.offer(source, from: from)
            Queue.mainQueue().async { [weak self] in
                guard let offer else { self?.shown { LoomAppUI.info(alkuL("В файле нет заголовка // @name", "The file has no // @name header"), title: nil, for: $0.window) }; return }
                self?.show(offer)
            }
        }
    }

    private func show(_ offer: PluginManager.Offer) {
        shown { context in
            LoomScreens.present("alkugram.plugin.install", context: context, state: Self.state(offer, title: manager.permissionTitle), onResult: { [weak self, weak context] result in
                guard let self, let context, case let .record(answer) = result, let enable = answer["enable"]?.isTruthy else { return }
                let isDone = manager.install(offer, enable: enable)
                LoomAppUI.toast(isDone ? alkuL("Плагин «\(offer.info.name)» установлен", "Plugin “\(offer.info.name)” installed") : alkuL("Не удалось сохранить плагин", "The plugin could not be saved"), for: context.window)
            })
        }
    }

    static func state(_ offer: PluginManager.Offer, title: (PluginPermission) -> String) -> [String: Value] {
        func row(_ id: String, _ title: String, _ detail: String = "") -> Value { .record(["id": .string(id), "title": .string(title), "detail": .string(detail)]) }
        var may = offer.permissions.map { row($0.rawValue, title($0), $0 == .network && !offer.scan.hosts.isEmpty ? alkuL("Адреса в коде: ", "Addresses in the code: ") + offer.scan.hosts.prefix(8).joined(separator: ", ") : "") }
        may.append(row("own", alkuL("Хранит свои настройки и показывает подсказки в окне", "Keeps its own settings and shows notices in the window")))
        let info = offer.info, warning = offer.replaces.map { alkuL("Заменит установленный «\($0.name) \($0.version)» и получит его настройки и данные.", "Replaces the installed “\($0.name) \($0.version)” and gets its settings and data.") } ?? ""
        let facts = [alkuL("Версия ", "Version ") + info.version + (info.isPython ? " · Python" : " · JavaScript"), info.author.isEmpty ? alkuL("Автор не указан", "No author given") : alkuL("Автор (по словам файла): ", "Author (the file says): ") + info.author, alkuL("Откуда: ", "From: ") + offer.from]
        return [
            "name": .string(info.name), "about": .string(info.description), "facts": .list(facts.map { .string($0) }), "warning": .string(warning), "permissions": .list(may), "enable": .bool(offer.scan.level < .danger),
            "findings": .list(offer.scan.findings.sorted { $0.level > $1.level }.map { .record(["title": .string($0.title), "detail": .string($0.detail), "level": .string("\($0.level)")]) }),
            "texts": .record([
                "title": .string(alkuL("Установить плагин?", "Install This Plugin?")), "may": .string(alkuL("Плагин сможет", "The plugin will be able to")), "found": .string(alkuL("Проверка кода", "The check of its code")),
                "enable": .string(alkuL("Включить сразу", "Turn on now")), "install": .string(alkuL("Установить", "Install")), "installOn": .string(alkuL("Установить и включить", "Install and Turn On")),
                "note": .string(alkuL("Другого он не сможет: ни файлов, ни программ, ни паролей. Секретные чаты и коды входа ему не видны. Проверка кода — подсказка, а не гарантия.",
                                      "Nothing else: no files, no programs, no passwords. Secret chats and sign-in codes are closed to it. The check of its code is a hint, not a guarantee.")),
            ]),
        ]
    }

    func bind(_ libraries: LoomLibraries) {
        let manager = manager
        libraries.bind.alkugram.plugins { [weak self] emit in self?.observe { emit(Self.page(manager)) } ?? {} }
        libraries.bind.alkugram.setPlugin { [weak self] id, isOn, _ in if let offer = manager.setEnabled(id, isOn) { self?.show(offer) } }
        libraries.bind.alkugram.choosePlugin { [weak self] _ in self?.shown { FeatureFilePanelsHooks.filePanel(with: ["js", "plugin"], allowMultiple: false, for: $0.window) { paths in if let path = paths?.first { self?.offer(file: path) } } } }
        libraries.bind.alkugram.examplePlugin { [weak self] index, _ in if manager.examples.indices.contains(index) { self?.offer(manager.examples[index].source, from: alkuL("Примеры AlkuGram", "AlkuGram’s examples")) } }
        libraries.bind.alkugram.removePlugin { id, _ in manager.remove(id) }
        libraries.bind.alkugram.pluginRows { [weak self] id, emit in self?.observe { manager.settings(id) { emit(Self.rows($0 ?? [])) } } ?? {} }
        libraries.bind.alkugram.tapPlugin { [weak self] id, index, value, _ in
            manager.settings(id) { rows in
                guard let rows, rows.indices.contains(index) else { return }
                if value == .null { manager.clickSetting(id, index: index) } else if let key = rows[index]["key"] as? String, let value = Self.plain(value) { manager.setSetting(id, key: key, value: value) }
                Queue.mainQueue().after(0.3) { self?.observers.values.forEach { $0() } }
            }
        }
    }

    private func observe(_ update: @escaping () -> Void) -> () -> Void {
        let id = UUID()
        observers[id] = update
        update()
        return { [weak self] in self?.observers[id] = nil }
    }

    static func page(_ manager: PluginManager) -> Value {
        .record(["examples": .list(manager.examples.map { .string($0.title) }), "items": .list(manager.items().map { item in
            let rights = item.permissions.map { "• " + manager.permissionTitle($0) }.joined(separator: "\n"), from = item.from.map { alkuL("Откуда: ", "From: ") + $0 } ?? alkuL("Установка не подтверждена.", "Nobody agreed to its installation.")
            return .record(["id": .string(item.info.id), "name": .string(item.info.name), "version": .string(item.info.version), "about": .string(item.info.description), "author": .string(item.info.author), "on": .bool(item.isEnabled),
                            "error": .string(item.error ?? ""), "settings": .bool(item.isRunning && item.hasSettings),
                            "access": .string((rights.isEmpty ? alkuL("Только свои настройки и подсказки в окне.", "Only its own settings and notices in the window.") : rights) + "\n\n" + from)])
        })])
    }

    static func plain(_ value: Value) -> Any? {
        switch value {
        case let .bool(value): return value
        case let .int(value): return value
        case let .string(value): return value
        default: return nil
        }
    }

    static func rows(_ rows: [[String: Any]]) -> Value {
        .list(rows.enumerated().map { index, row in
            var kind = row["type"] as? String ?? "text", value = "", isOn = false, items: [String] = []
            switch kind {
            case "header": break
            case "divider": kind = "footer"
            case "switch": isOn = (row["value"] as? Bool) ?? (row["value"] as? NSNumber)?.boolValue ?? false
            case "selector", "select":
                items = (row["items"] as? [String] ?? []).map { PluginInfo.shown($0) }
                let picked = (row["value"] as? NSNumber)?.intValue ?? 0
                (kind, value) = ("choice", items.indices.contains(picked) ? items[picked] : "")
            case "input": value = row["value"].map { $0 is NSNull ? "" : "\($0)" } ?? ""
            default: kind = row["button"] as? Bool == true ? "button" : "text"
            }
            return .record(["id": .string("r\(index)"), "index": .int(index), "kind": .string(kind), "title": .string(PluginInfo.shown(row["text"] as? String ?? "", limit: 200)), "info": .string(PluginInfo.shown(row["subtext"] as? String ?? "", limit: 300)),
                            "value": .string(value), "on": .bool(isOn), "items": .list(items.map { .string($0) })])
        })
    }
}
