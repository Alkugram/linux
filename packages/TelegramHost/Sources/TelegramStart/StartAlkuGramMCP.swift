import AlkuGramBase
import AlkuGramMCP
import AppWiring
import ChatCore
import Foundation
import HiddenChats
import InputDataUI
import LoomCore
import LoomTelegram
import LoomTelegramAPI
import PlatformServices
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramEngineBackend

extension TelegramStart {
    static let mcpOption = "--alkugram-mcp"
    public static func serveMCP(_ arguments: [String]) { if arguments == [mcpOption] { McpServer.run() } }
}

final class StartAlkuGramMCP {
    private let context: () -> StartContext?, isLocked: () -> Bool, store: AlkuGramSettingsStore, path: () throws -> String
    private(set) var service: McpService?
    private var listener: McpListener?, following: (() -> Void)?, observers: [UUID: () -> Void] = [:]
    private(set) var problem = ""

    init(store: AlkuGramSettingsStore = .shared, defaults: UserDefaults = .settings, path: @escaping () throws -> String = { try McpSocket.path() }, isLocked: @escaping () -> Bool, context: @escaping () -> StartContext?) {
        (self.store, self.path, self.isLocked, self.context) = (store, path, isLocked, context)
        let host = McpHost(isLocked: isLocked, visibility: { context().flatMap { Self.visibility($0) } }, reads: {
            context().flatMap { $0.loomTelegramReads(HiddenChatsContext.context(for: $0.account))() }
        }, writes: { context().map { LoomTelegramEngineWriteBackend(engine: $0.engine) } }, openMessages: { ids, closed, done in
            guard let context = context() else { return done([]) }
            Self.open(ids, closed, context.engine, done)
        }, ask: { question, done in
            guard let context = context(), !isLocked() else {
                done(false)
                return {}
            }
            return Self.ask(question, context, done)
        })
        service = McpService(clients: McpClients(defaults), host: host) { store.current.mcpServer }
        service?.onClients = { [weak self] in self?.changed() }
    }

    func start() {
        guard following == nil else { return }
        following = store.observe { [weak self] settings in Queue.mainQueue().async { self?.serve(settings.mcpServer) } }
    }

    func stop() {
        following?()
        following = nil
        serve(false)
    }

    func serve(_ isOn: Bool) {
        guard isOn != (listener != nil) else { return }
        problem = ""
        if isOn {
            do {
                let listener = McpListener(path: try path()) { [weak self] call in self?.service?.handle(call) }
                try listener.start()
                self.listener = listener
            } catch { problem = (error as? McpError)?.shown ?? error.localizedDescription }
        } else {
            listener?.stop()
            listener = nil
        }
        changed()
    }

    static func visibility(_ context: any AccountContextProtocol) -> TelegramReadVisibility? {
        guard let hidden = HiddenChatsContext.context(for: context.account).currentIfLoaded else { return nil }
        let closed = hidden.hiddenPeerIds.union(hidden.privatePeerIds ?? []).union(AlkuGramChatHooks.closedPeers())
        return TelegramReadVisibility(hiddenPeerIds: Set(closed.map(telegramReadPeerKey)), isPrivate: hidden.isPrivate)
    }

    static func open(_ ids: [TelegramReadMessageID], _ closed: Set<String>, _ engine: TelegramEngine, _ done: @escaping (Set<String>) -> Void) {
        let all = Array(Set(ids.map(\.string))).compactMap(TelegramReadMessageID.init)
        let parts = stride(from: 0, to: all.count, by: 100).map { start -> Signal<[EngineRawMessage], NoError> in
            engine.messages.getMessagesLoadIfNecessary(all[start ..< min(start + 100, all.count)].map(messageID)) |> filter { if case .result = $0 { true } else { false } } |> take(1) |> map { if case let .result(found) = $0 { found } else { [] } }
                |> `catch` { _ in .single([]) } |> timeout(15, queue: .mainQueue(), alternate: .single([]))
        }
        let known = Dictionary(uniqueKeysWithValues: all.map { (messageID($0), $0.string) })
        _ = (combineLatest(parts) |> take(1) |> deliverOnMainQueue).start(next: { found in
            done(Set(found.joined().filter { !isFromClosed($0, closed) }.compactMap { known[$0.id] }))
        })
    }

    static func isFromClosed(_ message: EngineRawMessage, _ closed: Set<String>) -> Bool {
        let forward = message.forwardInfo, source = message.attributes.lazy.compactMap { ($0 as? SourceReferenceMessageAttribute)?.messageId.peerId }.first
        return isAnyClosed([message.id.peerId, message.author?.id, forward?.author?.id, forward?.source?.id, forward?.sourceMessageId?.peerId, source], closed)
    }

    static func isAnyClosed(_ peers: [EnginePeer.Id?], _ closed: Set<String>) -> Bool {
        peers.compactMap { $0 }.contains { $0.namespace == Namespaces.Peer.SecretChat || closed.contains(telegramReadPeerKey($0)) }
    }

    private static func ask(_ question: McpQuestion, _ context: StartContext, _ done: @escaping (Bool) -> Void) -> () -> Void {
        var answer: ((Bool) -> Void)? = done
        func finish(_ value: Bool) {
            let reply = answer
            answer = nil
            reply?(value)
        }
        Platform.current.application.activate(ignoringOtherApps: true)
        let window = LoomScreens.present("alkugram.mcp.ask", context: context, state: ["title": .string(question.title), "text": .string(question.text), "ok": .string(question.ok), "cancel": .string(alkuL("Отмена", "Cancel")), "destructive": .bool(question.isDestructive)],
                                         onResult: { value in if case let .record(record) = value { finish(record["ok"]?.isTruthy == true) } }, onClose: { finish(false) })
        if window == nil { finish(false) }
        return { [weak window] in
            answer = nil
            window?.close()
        }
    }

    static func command(_ program: String) -> String { "claude mcp add alkugram -- '\(program.replacingOccurrences(of: "'", with: "'\\''"))' \(TelegramStart.mcpOption)" }

    private func changed() { observers.values.forEach { $0() } }

    var page: Value {
        .record(["command": .string(Self.command(ProcessInfo.processInfo.environment["APPIMAGE"] ?? Bundle.main.executablePath ?? CommandLine.arguments[0])), "clients": .list((service?.clients.allowed ?? []).map { .string($0) }), "error": .string(problem)])
    }

    func bind(_ libraries: LoomLibraries) {
        libraries.bind.alkugram.mcp { [weak self] emit in
            guard let self else { return {} }
            let id = UUID()
            observers[id] = { [weak self] in if let self { emit(page) } }
            emit(page)
            return { [weak self] in self?.observers[id] = nil }
        }
        libraries.bind.alkugram.forgetMcpClients { [weak self] _ in self?.service?.forgetClients() }
    }
}
