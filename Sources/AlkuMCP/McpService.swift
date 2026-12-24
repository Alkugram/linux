import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// What an AI tool asks to change, for the user's window: where, what, and the exact text.
public struct McpQuestion {
    public struct Fact: Equatable {
        public let title: String, value: String
    }
    public enum Kind: Equatable {
        case client, send, schedule, draft, clearDraft, react, unreact
        /// Any other change (McpChange.confirm).
        case change(Words)
    }
    /// The words of a change's window; the text's own header stands over it, `note` under it.
    public struct Words: Equatable {
        public var title: String, button: String, isDestructive = false, header = "", note = ""
    }

    public let kind: Kind
    /// The program that asks, by the name it gives itself.
    public let client: String
    public var facts: [Fact] = []
    /// The text that is sent or put into the field, with its invisible characters written out.
    public var text = ""

    public var title: String {
        switch kind {
        case .client: return alkuL("Доступ к Telegram через MCP", "Telegram Access over MCP")
        case .send: return alkuL("Отправить от вашего имени?", "Send as You?")
        case .schedule: return alkuL("Запланировать от вашего имени?", "Schedule as You?")
        case .draft: return alkuL("Записать черновик?", "Write This Draft?")
        case .clearDraft: return alkuL("Стереть черновик?", "Clear the Draft?")
        case .react: return alkuL("Поставить реакцию от вашего имени?", "React as You?")
        case .unreact: return alkuL("Убрать вашу реакцию?", "Remove Your Reaction?")
        case .change(let words): return words.title
        }
    }

    public var button: String {
        switch kind {
        case .client: return alkuL("Разрешить", "Allow")
        case .send: return alkuL("Отправить", "Send")
        case .schedule: return alkuL("Запланировать", "Schedule")
        case .draft: return alkuL("Записать", "Write")
        case .clearDraft: return alkuL("Стереть", "Clear")
        case .react: return alkuL("Поставить", "React")
        case .unreact: return alkuL("Убрать", "Remove")
        case .change(let words): return words.button
        }
    }

    /// Its button is red.
    public var isDestructive: Bool { if case .change(let words) = kind { return words.isDestructive } else { return false } }
}

/// What the service needs of the window. On the main actor.
@MainActor public struct McpHost {
    /// Shows a question and gives the user's answer; when its task is cancelled the window must go and the answer is no.
    public var ask: (McpQuestion) async -> Bool
    /// AlkuGram is locked with its passcode: nothing is read or asked behind it.
    public var isLocked: () -> Bool = { false }
    /// The field of the open chat, while it is that chat's (nil: another chat is open).
    public var field: (Int64) -> Field? = { _ in nil }

    public struct Field {
        public var draft: ChatDraft
        /// The message being edited in it.
        public var editing: Int64?
        public var set: (FormattedText) -> Void
        public init(draft: ChatDraft, editing: Int64? = nil, set: @escaping (FormattedText) -> Void) { self.draft = draft; self.editing = editing; self.set = set }
    }

    /// What only the window can do for a tool (opening a page, a picture of itself), by a name the tool and the window agree on.
    /// Filled in by the files in Sources/alkugram, `docs/mcp.md` lists the names.
    public var actions: [String: @MainActor ([String: Any]) async throws -> [String: Any]] = [:]

    func perform(_ name: String, _ fields: [String: Any] = [:]) async throws -> [String: Any] {
        guard let action = actions[name] else { throw McpError("AlkuGram's window can't do this here.") }
        return try await action(fields)
    }

    public init(ask: @escaping (McpQuestion) async -> Bool) { self.ask = ask }
}

/// The settings of Settings ▸ AlkuGram ▸ MCP for AI. The Mac's keys where it has them.
public struct McpSettings {
    static let server = "alkugram.mcpServer", reading = "alkugram.mcp.reading", writing = "alkugram.mcp.writing", clients = "alkugram.mcp.allowedClients"
    let settings: LocalSettings
    public init(_ settings: LocalSettings) { self.settings = settings }

    /// Off until the user switches it on. Reading is on then, writing is not.
    public var isOn: Bool { get { settings.value(Self.server) as? Bool ?? false } nonmutating set { settings.set(Self.server, newValue) } }
    public var reads: Bool { get { settings.value(Self.reading) as? Bool ?? true } nonmutating set { settings.set(Self.reading, newValue) } }
    public var writes: Bool { get { settings.value(Self.writing) as? Bool ?? false } nonmutating set { settings.set(Self.writing, newValue) } }
    /// Programs the user let in, by the name they give themselves.
    public var allowed: [String] { get { settings.value(Self.clients) as? [String] ?? [] } nonmutating set { settings.set(Self.clients, newValue.isEmpty ? nil : newValue) } }

    func allows(_ kind: McpTool.Kind) -> Bool {
        switch kind {
        case .reading: return reads
        case .writing: return writes
        case .mixed: return reads || writes
        }
    }
}

/// Answers the calls that come over the socket. Order of the checks: this user (the socket), the server is on, AlkuGram is
/// signed in and unlocked, the program was let in, the tool's switch, its arguments, the chat; for a change also the
/// user's answer in a window, after which all of it is checked again.
@MainActor
public final class McpService {
    let account: Account, access: McpAccess
    public var host: McpHost
    public let settings: McpSettings
    /// Demo mode's invented messages have short ids of their own.
    public var usesPlainIds = false
    /// Questions waiting for the user at a time; more are refused.
    static let questionLimit = 8

    private var asking = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// Programs whose question is on the screen: their other calls wait for the same answer.
    private var decisions: [String: Task<Bool, Never>] = [:]
    /// When a program was turned away: it is not asked about again at once.
    private var refused: [String: Double] = [:]
    static let refusalLasts = 60.0
    /// Where files for AI tools go (McpWriteExports).
    var exportFolder = MediaViewer.downloadsFolder + "/Telegram Agent Exports"
    /// What bots answered inline_query with, by program, bot and query, for send_inline_result (McpWriteMessages).
    var inlineAnswers: [String: TDObject] = [:]

    public init(account: Account, settings: LocalSettings, host: McpHost) {
        self.account = account
        self.host = host
        self.settings = McpSettings(settings)
        access = McpAccess(account: account, settings: settings)
    }

    /// Nothing is answered while the passcode is on, or while the user has hidden chats open.
    var isLocked: Bool { host.isLocked() || account.hidden.isOpen }

    /// A call of the listener's.
    public nonisolated func handle(_ call: McpCall) {
        let task = Task { @MainActor in
            let answer = await self.answer(call.request)
            call.reply(answer)
        }
        call.whenGone { task.cancel() }
    }

    public func answer(_ request: [String: Any]) async -> [String: Any] {
        do {
            guard settings.isOn else { throw McpError("MCP is off in AlkuGram (Settings ▸ AlkuGram ▸ MCP for AI).") }
            switch request["op"] as? String {
            // The list says nothing about the user.
            case "tools": return ["ok": true, "result": McpTool.all.filter { settings.allows($0.kind) }.map(\.definition)]
            case "call":
                guard let tool = (request["name"] as? String).flatMap(McpTool.named) else { throw McpError("There is no tool “\(McpText.line(request["name"] as? String ?? "", limit: 60))” in AlkuGram for Linux.") }
                let client = McpText.line(request["client"] as? String ?? "", limit: 64)
                return ["ok": true, "result": try await run(tool, request["arguments"] as? [String: Any] ?? [:], client: client.isEmpty ? "MCP client" : client)]
            default: throw McpError("Unknown request.")
            }
        } catch let error as TDError {
            return ["ok": false, "error": "Telegram: " + error.message]
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    static let readingIsOff = "Reading is off for AI tools in AlkuGram (Settings ▸ AlkuGram ▸ MCP for AI)."
    static let changingIsOff = "Changes (sending, drafts and everything else that isn't reading) are off for AI tools in AlkuGram (Settings ▸ AlkuGram ▸ MCP for AI)."

    func checkOpen(_ tool: McpTool, _ client: String?) throws {
        guard settings.isOn else { throw McpError("MCP was switched off in AlkuGram.") }
        guard Lockdown.rule(.assistant) != .never else { throw McpError("The user's Lockdown Mode settings block AI tools. Only the user can change that: Settings ▸ Privacy and Security ▸ Lockdown Mode.") }
        guard !isLocked else { throw McpError("AlkuGram is locked with its passcode. The user has to unlock it first.") }
        guard account.authState == .ready || usesPlainIds else { throw McpError("AlkuGram isn't signed in, or is still connecting.") }
        guard settings.allows(tool.kind) else {
            throw McpError(tool.kind != .writing ? Self.readingIsOff : Self.changingIsOff)
        }
        if let client { guard settings.allowed.contains(client) else { throw McpError("AlkuGram no longer allows access for “\(client)”.") } }
    }

    private func run(_ tool: McpTool, _ given: [String: Any], client: String) async throws -> Any {
        try checkOpen(tool, nil)
        let arguments = try McpArguments(given, for: tool)
        guard await isAllowed(client) else { throw McpError("AlkuGram didn't allow access for “\(client)”.") }
        try await learnLockedFolders()
        try checkOpen(tool, client)
        let result: Any
        if let group = McpToolGroup.of(tool.name) {
            result = try await group.run(McpCallContext(service: self, tool: tool, client: client), arguments)
        } else {
            switch tool.kind {
            case .reading: result = try await McpReader(self).run(tool.name, arguments)
            case .writing, .mixed: result = try await McpWriter(self, tool: tool, client: client).run(arguments)
            }
        }
        // Locked, or switched off, while it was being read.
        if tool.kind == .reading { try checkOpen(tool, client) }
        return result
    }

    /// Folders whose every chat is known.
    private var knownFolders: Set<Int64> = []

    /// TDLib tells what lies in a folder only as its list is loaded: until all of a locked one is known, its chats would look
    /// open. Fails when that can't be found out.
    private func learnLockedFolders() async throws {
        for folder in account.store.folders where access.isLocked(folder: folder.id) && !knownFolders.contains(folder.id) {
            for _ in 0..<200 {
                do { _ = try await account.client.request(TDObject("loadChats", ["chat_list": ChatListKind.folder(folder.id).td, "limit": 100])) } catch let error as TDError where error.code == 404 {
                    knownFolders.insert(folder.id)
                    break
                }
            }
            guard knownFolders.contains(folder.id) else { throw McpError("AlkuGram is still loading the locked folders. Try again later.") }
        }
    }

    // MARK: Questions

    /// The user is asked once about each name; "Allow" is remembered.
    private func isAllowed(_ client: String) async -> Bool {
        if settings.allowed.contains(client) { return true }
        if let running = decisions[client] { return await running.value }
        if let last = refused[client], McpSocket.now - last < Self.refusalLasts { return false }
        // Not a child of the call: another call of the same program may wait for it too.
        let task = Task { @MainActor in
            var question = McpQuestion(kind: .client, client: client)
            question.text = Self.whatItMay(client, reads: settings.reads, writes: settings.writes)
            let yes = (try? await ask(question)) ?? false
            // The program left before the user answered: that was no refusal.
            if Task.isCancelled { return false }
            if yes { settings.allowed = settings.allowed.filter { $0 != client } + [client]; refused[client] = nil } else { refused[client] = McpSocket.now }
            return yes
        }
        decisions[client] = task
        let answer = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        decisions[client] = nil
        return answer
    }

    /// The user let programs in again: those turned away may ask once more.
    public func forgetRefusals() { refused = [:] }

    public static func whatItMay(_ client: String, reads: Bool, writes: Bool) -> String {
        var lines = [alkuL("«\(client)» просит доступ к вашему Telegram. Так эта программа назвала себя сама.", "“\(client)” asks for access to your Telegram. That is the name this program gives itself.")]
        if reads { lines.append(alkuL("Она сможет читать чаты, сообщения, файлы, контакты и черновики, видеть участников, звонки, звёзды, устройства и настройки, открывать чаты в окне и снимать его. Прочитанное уходит ИИ, которым она пользуется.", "It will read chats, messages, files, contacts and drafts, see members, calls, Stars, devices and settings, open chats in the window and take pictures of it. What it reads goes to the AI it uses.")) }
        lines.append(writes ? alkuL("Каждое изменение (отправку, удаление, настройки и остальное) AlkuGram сначала покажет вам и спросит.", "AlkuGram shows you every change first (a message, a deletion, a setting and so on), and asks.") : alkuL("Писать она не сможет: это выключено.", "It can't write anything: that is off."))
        return lines.joined(separator: "\n\n")
    }

    /// One window at a time, in the order of the calls. Throws when the call was given up or too many wait.
    func ask(_ question: McpQuestion) async throws -> Bool {
        if asking {
            guard waiting.count < Self.questionLimit else { throw McpError("Too many questions wait for the user already. Try again after they are answered.") }
            await withCheckedContinuation { waiting.append($0) }
        }
        asking = true
        defer { if waiting.isEmpty { asking = false } else { waiting.removeFirst().resume() } }
        guard !Task.isCancelled else { throw McpError("The call was given up.") }
        guard !isLocked else { throw McpError("AlkuGram is locked with its passcode. The user has to unlock it first.") }
        return await host.ask(question) && !Task.isCancelled
    }

    /// Asks about a change, and checks everything again after the answer: it may have taken minutes.
    func confirm(_ question: McpQuestion, _ tool: McpTool, chat: Int64) async throws { try await confirm(question, tool, chats: [chat]) }

    /// `chats`: every chat and person the change touches.
    func confirm(_ question: McpQuestion, _ tool: McpTool, chats: [Int64]) async throws {
        guard settings.writes else { throw McpError(Self.changingIsOff) }
        guard !chats.contains(where: { access.isClosed($0) }) else { throw McpError(McpAccess.closed) }
        guard try await ask(question) else { throw McpError("The user declined.") }
        try checkOpen(tool, question.client)
        guard settings.writes else { throw McpError(Self.changingIsOff) }
        guard !chats.contains(where: { access.isClosed($0) }) else { throw McpError(McpAccess.closed) }
    }

    // MARK: Ids

    /// The number of a message on the server, as links have it; nil for one that is not there (being sent, or only here).
    func shown(_ id: Int64) -> Int? {
        if usesPlainIds { return Int(id) }
        return id > 0 && id & 0xFFFFF == 0 ? Int(id >> 20) : nil
    }

    func known(_ id: Int) -> Int64 { usesPlainIds ? Int64(id) : Int64(id) << 20 }
}

/// What is closed to AI tools, wherever it turns up: a chat asked for, a list, a search, a forward.
@MainActor
struct McpAccess {
    static let closed = "This chat is closed to AI tools: secret chats, chats locked in AlkuGram and Telegram's service chat never are open to them."
    /// Telegram's own accounts: 777000 sends sign-in codes, the others served the same ends.
    static let service: Set<Int64> = [777_000, 42_777, 333_000, 489_000]

    let account: Account, settings: LocalSettings
    private var rules: ChatRules { ChatRules(settings) }
    private var locks: ChatLocks { ChatLocks(settings) }

    init(account: Account, settings: LocalSettings) { self.account = account; self.settings = settings }

    func isClosed(_ chat: Int64) -> Bool {
        if Self.service.contains(chat) || TDRooms.contains(chat) || HistoryStore.isSecret(chat) { return true }
        // Hidden chats, also while the user has their space open.
        if account.client.veil.isHidden(chat) || rules.has(ChatRules.locked, chat) { return true }
        guard let known = account.store.chats[chat] else { return false }
        if known.type == "chatTypeSecret" || known.userId.map(Self.service.contains) == true { return true }
        // A folder behind the passcode closes what lies in it, also from the main list.
        return account.store.folders.contains { locks.isLocked(folder: $0.id) && account.store.order(chat, in: .folder($0.id)) != 0 }
    }

    func isLocked(folder: Int64) -> Bool { locks.isLocked(folder: folder) }

    /// A message that is nobody's business although its chat is open: one from Telegram's service account, or a forward of one
    /// (a sign-in code kept in Saved Messages), or of a closed chat's.
    func isClosed(_ message: TDObject) -> Bool {
        if message.int("chat_id").map({ isClosed($0) }) == true { return true }
        func isFromClosed(_ peer: TDObject?) -> Bool {
            guard let peer else { return false }
            if let user = peer.int("user_id") ?? peer.int("sender_user_id") { return Self.service.contains(user) || (user != account.store.myId && (rules.has(ChatRules.locked, user) || account.client.veil.isHidden(user))) }
            return (peer.int("chat_id") ?? peer.int("sender_chat_id")).map { isClosed($0) } == true
        }
        if let sender = message.object("sender_id")?.int("user_id"), Self.service.contains(sender) { return true }
        let forward = message.object("forward_info")
        return isFromClosed(forward?.object("origin")) || isFromClosed(forward?.object("source")) || isFromClosed(forward?.object("source")?.object("sender_id"))
    }
}
