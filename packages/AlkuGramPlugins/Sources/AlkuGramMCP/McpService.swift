import AlkuGramBase
import Foundation
import LoomCore
import LoomTelegramAPI

public struct McpQuestion {
    public let title: String, text: String, ok: String, isDestructive: Bool
}

public struct McpHost {
    public var isLocked: () -> Bool, visibility: () -> TelegramReadVisibility?
    public var reads: () -> TelegramReadBackend?, writes: () -> TelegramWriteBackend?
    public var openMessages: (_ ids: [TelegramReadMessageID], _ closed: Set<String>, _ done: @escaping (Set<String>) -> Void) -> Void
    public var ask: (_ question: McpQuestion, _ done: @escaping (Bool) -> Void) -> () -> Void

    public init(isLocked: @escaping () -> Bool, visibility: @escaping () -> TelegramReadVisibility?, reads: @escaping () -> TelegramReadBackend?, writes: @escaping () -> TelegramWriteBackend?,
                openMessages: @escaping ([TelegramReadMessageID], Set<String>, @escaping (Set<String>) -> Void) -> Void, ask: @escaping (McpQuestion, @escaping (Bool) -> Void) -> () -> Void) {
        (self.isLocked, self.visibility, self.reads, self.writes, self.openMessages, self.ask) = (isLocked, visibility, reads, writes, openMessages, ask)
    }
}

public struct McpClients {
    private static let key = "alkugram.mcp.allowedClients"
    let defaults: UserDefaults
    public init(_ defaults: UserDefaults) { self.defaults = defaults }
    public var allowed: [String] {
        get { defaults.stringArray(forKey: Self.key) ?? [] }
        nonmutating set { if newValue.isEmpty { defaults.removeObject(forKey: Self.key) } else { defaults.set(newValue, forKey: Self.key) } }
    }
}

public final class McpService {
    public static let serviceIds: Set<String> = Set([777_000, 42_777, 333_000, 489_000].map { TelegramReadPeerID(namespace: 0, id: $0).string })
    static let closed = "This chat is closed to AI tools: hidden chats, secret chats and Telegram's service chat never are open to them."
    static let questionLimit = 8, refusalLasts = 60.0, limits = TelegramWriteLimits(burst: 20, writesPerSecond: 1, maxPendingConfirmations: questionLimit)

    public let clients: McpClients
    public var onClients: () -> Void = {}
    private let host: McpHost, isOn: () -> Bool, patience: Double, now: () -> Double
    private var questions: [McpAsk] = [], refused: [String: Double] = [:], deciding: [String: [(Bool) -> Void]] = [:]
    private var brokers: [String: (broker: TelegramWriteBroker, confirmer: McpConfirmer)] = [:]

    public init(clients: McpClients, host: McpHost, patience: Double = 20, now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }, isOn: @escaping () -> Bool) {
        (self.clients, self.host, self.patience, self.now, self.isOn) = (clients, host, patience, now, isOn)
    }

    public func handle(_ call: McpCall) {
        let run = McpRun { call.reply($0) }
        call.whenGone { run.cancel() }
        answer(call.request, run)
    }

    public func forgetClients() {
        clients.allowed = []
        refused = [:]
        brokers = [:]
        onClients()
    }

    func answer(_ request: [String: Any], _ run: McpRun) {
        guard isOn() else { return run.fail("MCP is off in AlkuGram (Settings ▸ AlkuGram ▸ MCP).") }
        switch request["op"] as? String {
        case "tools": run.done(McpTool.all.map(\.definition))
        case "call":
            guard let name = request["name"] as? String, let tool = McpTool.named(name) else { return run.fail("There is no tool “\(McpText.line(request["name"] as? String ?? "", limit: 60))” in AlkuGram for Linux.") }
            let given = McpText.line(request["client"] as? String ?? "", limit: 64), client = given.isEmpty ? "MCP client" : given
            guard check(nil, run) else { return }
            do {
                let values = try tool.values(request["arguments"] as? [String: Any] ?? [:])
                authorize(client, run) { [weak self] in
                    guard let self, check(client, run) else { return }
                    resolve(tool, values, run) { self.start(tool, $0, client, run) }
                }
            } catch { run.fail(error.localizedDescription) }
        default: run.fail("Unknown request.")
        }
    }

    private func check(_ client: String?, _ run: McpRun) -> Bool {
        if run.isOver { return false }
        if !isOn() { run.fail("MCP was switched off in AlkuGram.") } else if host.isLocked() { run.fail("AlkuGram is locked with its passcode. The user has to unlock it first.") } else if let visibility = host.visibility() {
            if visibility.isPrivate { run.fail("The user's hidden chats are open: AI tools read and change nothing meanwhile.") } else if let client, !clients.allowed.contains(client) { run.fail("AlkuGram no longer allows access for “\(client)”.") } else { return true }
        } else { run.fail("AlkuGram isn't signed in, or is still starting.") }
        return false
    }

    private func visibility() -> TelegramReadVisibility {
        let known = host.visibility()
        return TelegramReadVisibility(hiddenPeerIds: (known?.hiddenPeerIds ?? []).union(Self.serviceIds), isPrivate: known?.isPrivate ?? true)
    }

    private func authorize(_ client: String, _ run: McpRun, _ body: @escaping () -> Void) {
        if clients.allowed.contains(client) { return body() }
        let refusal = "AlkuGram didn't allow access for “\(client)”."
        if let last = refused[client], now() - last < Self.refusalLasts { return run.fail(refusal) }
        let waits = deciding[client] != nil
        deciding[client, default: []].append { $0 ? body() : run.fail(refusal) }
        guard !waits else { return }
        let question = McpQuestion(title: alkuL("Доступ к Telegram через MCP", "Telegram Access over MCP"),
                                   text: alkuL("«\(client)» просит доступ к вашему Telegram: читать чаты, сообщения, контакты и профили. Так эта программа назвала себя сама. Прочитанное уходит ИИ, которым она пользуется.\n\nКаждое изменение (отправку, удаление и остальное) AlkuGram сначала покажет вам и спросит.",
                                               "“\(client)” asks for access to your Telegram: to read chats, messages, contacts and profiles. That is the name this program gives itself. What it reads goes to the AI it uses.\n\nAlkuGram shows you every change first (a message, a deletion and so on), and asks."),
                                   ok: alkuL("Разрешить", "Allow"), isDestructive: false)
        ask(question, run) { [weak self] answer in
            guard let self else { return }
            if answer == true {
                clients.allowed = clients.allowed.filter { $0 != client } + [client]
                refused[client] = nil
                onClients()
            } else if answer == false { refused[client] = now() }
            deciding.removeValue(forKey: client)?.forEach { $0(answer == true) }
        }
    }

    fileprivate func ask(_ question: McpQuestion, _ run: McpRun?, _ done: @escaping (Bool?) -> Void) {
        guard questions.count <= Self.questionLimit else { return done(nil) }
        let item = McpAsk(question: question, done: done)
        questions.append(item)
        run?.onCancel { [weak self, weak item] in if let item { self?.drop(item) } }
        if questions.count == 1 { showNext() }
    }

    fileprivate func drop(_ item: McpAsk) {
        guard let index = questions.firstIndex(where: { $0 === item }) else { return }
        item.close?()
        finish(item, nil)
        if index == 0 { showNext() }
    }

    private func finish(_ item: McpAsk, _ answer: Bool?) {
        questions.removeAll { $0 === item }
        let done = item.done
        item.done = nil
        done?(answer)
    }

    private func showNext() {
        guard let item = questions.first, !item.isShown else { return }
        guard !host.isLocked() else {
            finish(item, nil)
            return showNext()
        }
        item.isShown = true
        let close = host.ask(item.question) { [weak self, weak item] answer in
            guard let self, let item, questions.contains(where: { $0 === item }) else { return }
            finish(item, answer)
            showNext()
        }
        if item.done != nil { item.close = close }
    }

    private func resolve(_ tool: McpTool, _ values: [Value], _ run: McpRun, _ done: @escaping ([Value]) -> Void) {
        guard let index = values.indices.first(where: { tool.targets[$0].kind == .peerId && values[$0].asString?.hasPrefix("peer:") == false }) else { return done(values) }
        let name = (values[index].asString ?? "").trimmingCharacters(in: .whitespaces)
        guard name.hasPrefix("@"), name.count > 1 else { return run.fail("“\(McpText.line(name, limit: 60))” is not a chat. Give @username or an id from list_chats or search_chats.") }
        read(.profileResolveUsername, [.string(String(name.dropFirst()))], run) { [weak self] value in
            guard case let .record(record) = value, case let .record(peer)? = record["peer"], let id = peer["id"]?.asString else { return run.fail("There is no open chat “\(McpText.line(name, limit: 60))”.") }
            var values = values
            values[index] = .string(id)
            self?.resolve(tool, values, run, done)
        }
    }

    private func start(_ tool: McpTool, _ values: [Value], _ client: String, _ run: McpRun) {
        guard check(client, run) else { return }
        switch tool.action {
        case let .read(source):
            read(source, values, run) { [weak self] value in self?.withoutForwards(of: value, run) { [weak self] value in if self?.check(client, run) == true { run.done(value.isNull ? Self.empty : Self.json(value)) } } }
        case let .write(operation):
            let ids = values.flatMap(Self.messages)
            guard !ids.isEmpty else { return write(operation, values, client, run) }
            host.openMessages(ids, visibility().hiddenPeerIds) { [weak self] open in
                guard ids.allSatisfy({ open.contains($0.string) }) else { return run.fail("The message isn't there, or it is closed to AI tools.") }
                self?.write(operation, values, client, run)
            }
        }
    }

    static let empty: [String: Any] = ["error": "Nothing is there, or it is closed to AI tools."]

    private func read(_ source: TelegramReadSource, _ values: [Value], _ run: McpRun, _ done: @escaping (Value) -> Void) {
        guard let arguments = TelegramReadArguments(validating: source, values: values) else { return run.fail("The arguments are not right. Ids come from earlier answers.") }
        guard let backend = host.reads() else { return run.fail("AlkuGram isn't signed in, or is still starting.") }
        let read = McpRead(done), limit = patience
        run.onCancel { read.stop() }
        read.cancel = visibility().start(source, arguments: arguments, emit: { value in McpService.onMain { read.take(value, isLast: source.once) } }, complete: { McpService.onMain { read.finish() } }) { backend.start(source, arguments: $0, emit: $1, complete: $2) }
        if read.isOver { read.stop() }
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) { read.finish() }
    }

    static func onMain(_ body: @escaping () -> Void) { if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) } }

    private func withoutForwards(of value: Value, _ run: McpRun, _ done: @escaping (Value) -> Void) {
        let ids = Self.messages(value)
        guard !ids.isEmpty else { return done(value) }
        host.openMessages(ids, visibility().hiddenPeerIds) { open in if !run.isOver { done(Self.keeping(open, value) ?? .null) } }
    }

    static func messages(_ value: Value) -> [TelegramReadMessageID] {
        switch value {
        case let .string(text): return text.hasPrefix("message:") ? TelegramReadMessageID(text).map { [$0] } ?? [] : []
        case let .list(items): return items.flatMap(messages)
        case let .record(record): return record.keys.enumerated().flatMap { key, name in name == "text" ? [] : messages(record.values[key]) }
        default: return []
        }
    }

    static func keeping(_ open: Set<String>, _ value: Value) -> Value? {
        switch value {
        case let .list(items): return .list(items.compactMap { keeping(open, $0) })
        case let .record(record):
            if let id = record["id"]?.asString, id.hasPrefix("message:"), !open.contains(id) { return nil }
            return .record(Dictionary(uniqueKeysWithValues: record.keys.enumerated().map { index, key in (key, keeping(open, record.values[index]) ?? .null) }))
        default: return value
        }
    }

    static func json(_ value: Value) -> Any {
        switch value {
        case .null: return NSNull()
        case let .bool(value): return value
        case let .int(value): return value
        case let .double(value): return value.isFinite ? value : 0
        case let .string(value): return value
        case let .list(items): return items.map(json)
        case let .record(record): return Dictionary(uniqueKeysWithValues: record.keys.enumerated().compactMap { index, key in record.values[index].isNull ? nil : (key, json(record.values[index])) })
        default: return value.text
        }
    }

    private func write(_ operation: TelegramWriteOperation, _ values: [Value], _ client: String, _ run: McpRun) {
        guard host.writes() != nil else { return run.fail("AlkuGram isn't signed in, or is still starting.") }
        let token = LoomCallToken { result in
            McpService.onMain {
                switch result {
                case let .success(value):
                    guard case let .record(record) = value, record["ok"]?.isTruthy == true else { return run.fail("The user declined.") }
                    run.done(["done": true, "result": Self.json(record["result"] ?? .null)] as [String: Any])
                case let .failure(error):
                    guard case let .record(record) = error.value else { return run.fail("Telegram refused.") }
                    let isClosed = [TelegramAPIErrorCode.hiddenPeer, .secretChatForbidden].contains { record["code"]?.asString == $0.rawValue }
                    run.fail(isClosed ? Self.closed : record["message"]?.asString ?? "Telegram refused.")
                }
            }
        }
        run.onCancel { token.cancel() }
        broker(client).invoke(operation, values: values, trust: .app, grants: [], call: LoomCall(trust: .app, token: token, send: { _, _ in }))
    }

    private func broker(_ client: String) -> TelegramWriteBroker {
        if let known = brokers[client] { return known.broker }
        let confirmer = McpConfirmer(self, client)
        let broker = TelegramWriteBroker(pluginId: "mcp." + client, pluginName: client, backend: McpWrites(host.writes), confirmer: confirmer, limits: Self.limits,
                                         visibility: { [weak self] in self?.visibility() ?? TelegramReadVisibility(hiddenPeerIds: [], isPrivate: true) },
                                         isPeerVisible: { [weak self] in self?.visibility().hidesPeer($0.string) == false })
        brokers[client] = (broker, confirmer)
        return broker
    }

    fileprivate func mayWrite(_ client: String) -> Bool { isOn() && !host.isLocked() && clients.allowed.contains(client) }

    static func question(_ proposal: TelegramWriteProposal, _ client: String) -> McpQuestion {
        let fields = proposal.fields.filter { !["Plugin", "Permission", "Chat"].contains($0.label) }.map { "\($0.label): \(McpText.shown($0.value))" }
        let lines = [alkuL("«\(client)» через MCP", "“\(client)” over MCP"), alkuL("Чат: ", "Chat: ") + McpText.line(proposal.targetTitle, limit: 120)] + fields
        return McpQuestion(title: title(proposal), text: lines.joined(separator: "\n") + (proposal.exactPreviewText.map { "\n\n" + McpText.shown($0) } ?? ""),
                           ok: proposal.isDestructive ? alkuL("Удалить", "Delete") : alkuL("Разрешить", "Allow"), isDestructive: proposal.isDestructive)
    }

    private static func title(_ proposal: TelegramWriteProposal) -> String {
        switch proposal.operation {
        case .sendText, .reply: return alkuL("Отправить от вашего имени?", "Send as You?")
        case .scheduleMessage: return alkuL("Запланировать от вашего имени?", "Schedule as You?")
        case .saveDraft: return alkuL("Изменить черновик?", "Change the Draft?")
        case .forward: return alkuL("Переслать от вашего имени?", "Forward as You?")
        case .editMessage: return alkuL("Изменить ваше сообщение?", "Edit Your Message?")
        case .deleteMessages: return alkuL("Удалить у всех?", "Delete for Everyone?")
        case .react: return alkuL("Изменить вашу реакцию?", "Change Your Reaction?")
        case .createPoll: return alkuL("Отправить опрос?", "Send This Poll?")
        default: return alkuL("Разрешить действие?", "Allow This Change?") + " (" + proposal.title + ")"
        }
    }
}

final class McpRun {
    private var reply: (([String: Any]) -> Void)?, cancels: [() -> Void] = []
    init(_ reply: @escaping ([String: Any]) -> Void) { self.reply = reply }
    var isOver: Bool { reply == nil }

    func done(_ result: Any) { end(["ok": true, "result": result]) }
    func fail(_ why: String) { end(["ok": false, "error": why]) }
    private func end(_ answer: [String: Any]) {
        let reply = reply
        (self.reply, cancels) = (nil, [])
        reply?(answer)
    }

    func onCancel(_ body: @escaping () -> Void) { if !isOver { cancels.append(body) } }
    func cancel() {
        let all = cancels
        (reply, cancels) = (nil, [])
        all.forEach { $0() }
    }
}

private final class McpAsk {
    let question: McpQuestion
    var done: ((Bool?) -> Void)?, close: (() -> Void)?, isShown = false
    init(question: McpQuestion, done: @escaping (Bool?) -> Void) { (self.question, self.done) = (question, done) }
}

private final class McpRead {
    private var done: ((Value) -> Void)?, last: Value?
    var cancel: (() -> Void)?
    init(_ done: @escaping (Value) -> Void) { self.done = done }
    var isOver: Bool { done == nil }

    func take(_ value: Value, isLast: Bool) {
        guard !isOver else { return }
        if value == TelegramReadVisibility.suspended { return finish(.null) }
        if value == TelegramReadVisibility.invalidated || value == TelegramReadVisibility.cleared { last = nil; return }
        last = value
        if isLast { return finish() }
        guard !isLoading(value) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.settle(value) }
    }

    private func isLoading(_ value: Value) -> Bool {
        guard case let .record(record) = value else { return false }
        return record["status"]?.asString == "loading"
    }

    private func settle(_ value: Value) { if last == value { finish() } }
    func finish() { finish(last ?? .null) }
    private func finish(_ value: Value) {
        let done = done
        stop()
        done?(value)
    }

    func stop() {
        done = nil
        let cancel = cancel
        self.cancel = nil
        cancel?()
    }
}

private final class McpConfirmer: TelegramWriteConfirmer {
    private weak var service: McpService?
    private let client: String
    private var open: [UUID: McpRun] = [:]
    init(_ service: McpService, _ client: String) { (self.service, self.client) = (service, client) }

    func cancelWrite(_ proposalId: UUID) { McpService.onMain { self.open.removeValue(forKey: proposalId)?.cancel() } }

    func confirmWrite(_ proposal: TelegramWriteProposal, authority: TelegramWriteHostAuthority, completion: @escaping (TelegramWriteConfirmationReceipt?) -> Void) {
        McpService.onMain { [self] in
            guard let service, service.mayWrite(client) else { return completion(nil) }
            let run = McpRun { _ in }
            open[proposal.id] = run
            service.ask(McpService.question(proposal, client), run) { [weak self] answer in
                guard let self else { return completion(nil) }
                open[proposal.id] = nil
                completion(answer == true && self.service?.mayWrite(client) == true ? proposal.approve(hostAuthority: authority) : nil)
            }
        }
    }
}

private final class McpWrites: TelegramWriteBackend {
    private let make: () -> TelegramWriteBackend?
    init(_ make: @escaping () -> TelegramWriteBackend?) { self.make = make }
    func resolvePeerTitle(_ peerId: TelegramReadPeerID) -> String? { make()?.resolvePeerTitle(peerId) }
    func canPinMessages(in peerId: TelegramReadPeerID) -> Bool { make()?.canPinMessages(in: peerId) ?? false }
    func hasAdminRight(_ right: TelegramWriteAdminRight, in peerId: TelegramReadPeerID) -> Bool { make()?.hasAdminRight(right, in: peerId) ?? false }
    func forwardPreview(_ ids: [TelegramReadMessageID]) -> [String]? { make()?.forwardPreview(ids) }
    func ownMessageTexts(_ ids: [TelegramReadMessageID]) -> [String]? { make()?.ownMessageTexts(ids) }
    func supportsUndo(_ operation: TelegramWriteOperation) -> Bool { false }
    func executeWrite(_ operation: TelegramWriteOperation, arguments: TelegramReadArguments, completion: @escaping (Result<TelegramWriteExecutionResult, TelegramAPIError>) -> Void) {
        guard let backend = make() else { return completion(.failure(TelegramAPIError(.backendFailed, operation: operation.rawValue))) }
        backend.executeWrite(operation, arguments: arguments, completion: completion)
    }
    func executeUndo(originalOperation: TelegramWriteOperation, undoPayload: Value, completion: @escaping (Result<Value, TelegramAPIError>) -> Void) { completion(.failure(TelegramAPIError(.undoUnavailable, operation: originalOperation.rawValue))) }
}
