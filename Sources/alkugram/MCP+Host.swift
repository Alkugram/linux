import AlkuCore
import AlkuDesktop
import AlkuLoom
import AlkuMCP
import Foundation
import LoomCore
import LoomUI
import TDClient

/// `alkugram --mcp`: only the stdio server, before anything of the app is made. Never returns then.
func runMcpServerIfAsked() {
    if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--mcp" { McpServer.run() }
}

/// MCP for AI tools (docs/mcp.md): the socket while it is switched on, the questions, Settings ▸ AlkuGram ▸ MCP for AI.
///   --mcp-demo                 (demo) the server runs, for `alkugram --mcp` in the same XDG_RUNTIME_DIR; reading and writing on
///   --mcp-ask <tool> [--mcp-arguments <json>]   (demo) makes that call, as a program called "claude-code" would
///   --mcp-client <name>        (demo) lets a program in beforehand
/// A shot of a real account serves nobody.
@MainActor
func installMCP(_ app: AppContext) {
    let windows = McpWindows(app)
    mcpWindows = windows
    let pages = app.settings.alkuExtraPages
    app.settings.alkuExtraPages = { pages() + [MainActor.assumeIsolated { windows.page() }] }
    if app.demo != nil { windows.demoOptions() } else if shot == nil { app.after(0) { windows.update() } }
}

nonisolated(unsafe) var mcpWindows: McpWindows?

@MainActor
final class McpWindows {
    let app: AppContext
    private var service: McpService!
    private var listener: McpListener?
    /// Why the server does not run although it is switched on.
    private var failure: Error?
    private var problem: String { failure.map { ($0 as? McpError)?.shown ?? $0.localizedDescription } ?? "" }
    private var serves = false

    private var settings: McpSettings { service.settings }

    init(_ app: AppContext) {
        self.app = app
        var host = McpHost { [unowned self] in await ask($0) }
        host.isLocked = { windowLock?.isLocked == true }
        host.field = { [weak pane = app.pane] chat in
            guard let pane, pane.writeChatId == chat, pane.place == nil else { return nil }
            return .init(draft: ChatDraft(pane.field.content, reply: pane.reply), editing: pane.editing) { pane.field.set($0); LoomTransaction.flush() }
        }
        host.actions = McpReadingWindow(app).actions.merging(McpWritingWindow(app).actions) { reading, _ in reading }
        service = McpService(account: app.account, settings: .shared, host: host)
        serves = app.demo == nil && shot == nil
    }

    // MARK: The server

    /// Starts or stops the socket as the switch says.
    func update() {
        failure = nil
        if settings.isOn, serves {
            if listener == nil {
                do {
                    let listener = McpListener(path: try McpSocket.path()) { [service] in service?.handle($0) }
                    try listener.start()
                    self.listener = listener
                    print("alkugram: MCP is on")
                } catch {
                    failure = error
                    print("alkugram: MCP does not run: \(error.localizedDescription)")
                }
            }
        } else {
            if listener != nil { print("alkugram: MCP is off") }
            listener?.stop()
            listener = nil
        }
        app.settings.alkuGramChanged()
        LoomTransaction.flush()
    }

    // MARK: Questions

    /// The window of a question. It goes when the program that asked is gone.
    private func ask(_ question: McpQuestion) async -> Bool {
        tellBehind(question)
        let isClient = question.kind == .client
        let who = isClient ? "" : alkuL("Просит программа «\(question.client)» через MCP.", "The program “\(question.client)” asks over MCP.")
        if case let .change(words) = question.kind {
            return await show(title: words.title, button: words.button, cancel: app.strings("Alert.Cancel", fallback: "Cancel"), isDestructive: words.isDestructive, state: [
                "who": .string(who), "header": .string(words.header), "message": .string(question.text), "note": .string(words.note),
                "facts": .list(question.facts.map { .record(["title": .string($0.title), "value": .string($0.value)]) }),
            ])
        }
        let header = [.send, .schedule].contains(question.kind) ? alkuL("Текст сообщения", "The message") : question.kind == .draft ? alkuL("Текст черновика", "The draft") : ""
        let note = question.text.isEmpty || isClient ? "" : alkuL("Уйдёт именно этот текст. Знаки разметки (звёздочки, подчёркивания и другие) станут оформлением.", "Exactly this text goes. Its Markdown signs (asterisks, underscores and so on) become formatting.")
        return await show(title: question.title, button: question.button, cancel: isClient ? alkuL("Запретить", "Deny") : app.strings("Alert.Cancel", fallback: "Cancel"), state: [
            "who": .string(who), "header": .string(header), "message": .string(question.text), "note": .string(question.kind == .draft ? alkuL("Текст останется в поле ввода: отправляете вы.", "The text stays in the field: you send it.") : note),
            "facts": .list(question.facts.map { .record(["title": .string($0.title), "value": .string($0.value)]) }),
        ])
    }

    /// A question about access of AI tools: only its button says yes, and not in the first moment, when a click was meant for
    /// what the window came up over.
    private func show(title: String, button: String, cancel: String, isDestructive: Bool = false, state: [String: Value]) async -> Bool {
        let box = ModalBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                var answer = false
                let began = ProcessInfo.processInfo.systemUptime
                let modal = app.modals.open("alkugram.mcp.ask", title: title, button: button, cancel: cancel, state: state.merging(["button": .record(["destructive": .bool(isDestructive)])]) { $1 }, width: 400) { _ in continuation.resume(returning: answer) }
                box.modal = modal
                modal?.onKey = { [36, 76].contains($0) }
                modal?.onPrimary = { [weak modal] in
                    guard ProcessInfo.processInfo.systemUptime - began > 0.6 else { return true }
                    answer = true
                    modal?.finish(.null)
                    return true
                }
                LoomTransaction.flush()
            }
        } onCancel: {
            DispatchQueue.main.async { box.modal?.finish(nil); LoomTransaction.flush() }
        }
    }

    private final class ModalBox: @unchecked Sendable { var modal: Modal? }

    /// The window is behind others or hidden: a notification that names the program, or, without notifications, the window itself.
    private func tellBehind(_ question: McpQuestion) {
        guard app.demo == nil, !window.isKeyWindow else { return }
        guard let desktopNotifier else { bringForward(); return }
        desktopNotifier.show(DesktopNotification(chatId: 0, messageId: 0, title: "AlkuGram", body: alkuL("«\(question.client)» ждёт вашего ответа: ", "“\(question.client)” waits for your answer: ") + question.title))
    }

    // MARK: The page (AlkuGramSettingsController's "mcp")

    func page() -> AlkuGramPage {
        let settings = settings
        func choice(_ id: String, _ title: String, _ options: [String], _ choose: @escaping @MainActor (Int) -> Void) -> AlkuGramRow {
            AlkuGramRow(id, title, options: { options.enumerated().map { ($0.offset, $0.element) } }) { value in MainActor.assumeIsolated { choose(value) } }
        }
        func toggle(_ id: String, _ title: String, _ info: String, _ isOn: @escaping () -> Bool, _ set: @escaping @MainActor (Bool) -> Void) -> AlkuGramRow {
            AlkuGramRow(id, title, info: info, isOn: isOn) { value in MainActor.assumeIsolated { set(value) } }
        }
        var rows = [
            toggle("mcpServer", alkuL("MCP-сервер", "MCP Server"), problem.isEmpty ? alkuL("Слушать подключения ИИ-клиентов, пока AlkuGram открыт", "Listen for AI clients while AlkuGram is open") : "⚠️ " + problem, { settings.isOn }) { [weak self] in self?.setServer($0) },
            toggle("mcpReading", alkuL("Чтение", "Reading"), alkuL("Чаты, участники, истории, файлы, звёзды, устройства и настройки. Ничего не отмечается прочитанным", "Chats, members, stories, files, Stars, devices and settings. Nothing is marked as read"), { settings.reads }) { settings.reads = $0 },
            toggle("mcpWriting", alkuL("Изменения", "Changes"), alkuL("Отправка, удаление, группы, профиль, настройки. Каждый раз с окном: что именно и где", "Sending, deleting, groups, your profile, settings. Each time with a window: exactly what, and where"), { settings.writes }) { settings.writes = $0 },
        ]
        rows.append(choice("mcpCommand", alkuL("Команда для Claude Code", "Command for Claude Code"), [alkuL("Скопировать", "Copy")]) { [weak self] _ in
            TextClipboard.copy(FormattedText(Self.command))
            self?.app.modals.toast(alkuL("Команда скопирована — выполните её в терминале.", "Command copied — run it in a terminal."))
        })
        rows.append(choice("mcpClients", alkuL("Разрешённые клиенты", "Allowed Clients"), [alkuL("Показать", "Show"), alkuL("Отозвать все", "Revoke All")]) { [weak self] in $0 == 0 ? self?.showClients() : self?.revokeClients() })
        return AlkuGramPage(id: "mcp", title: alkuL("MCP для ИИ", "MCP for AI"), summary: alkuL("Claude и другие ИИ читают Telegram и пишут с вашего согласия", "Claude and other AI tools read Telegram and write when you agree"),
                            footer: alkuL("Подключиться могут только программы этого пользователя на этом компьютере; о каждой новой AlkuGram спросит. Секретные чаты, защищённые паролем чаты и папки и служебный чат Telegram с кодами входа закрыты всегда. Платить, тратить звёзды, звонить, менять пароли, сеансы и этот доступ программы не могут.",
                                          "Only this user's programs on this computer can connect, and AlkuGram asks about each new one. Secret chats, chats and folders locked with the passcode, and Telegram's service chat with sign-in codes are always closed. Programs can't pay, spend Stars, call, or change passwords, sessions or this access."), rows: rows)
    }

    /// Switched on only here, after the user has seen what it means.
    private func setServer(_ isOn: Bool) {
        guard isOn else { settings.isOn = false; update(); return }
        app.after(0) { [self] in
            let yes = await show(title: alkuL("Включить MCP-сервер?", "Turn On the MCP Server?"), button: alkuL("Включить", "Turn On"), cancel: app.strings("Alert.Cancel", fallback: "Cancel"), state: [
                "header": .string(alkuL("Что это даёт ИИ-программам", "What AI tools get")), "message": .string(explanation),
                "note": .string(alkuL("В чатах пишут и чужие люди: их текст может пытаться уговорить ИИ. Поэтому читайте окно перед тем, как согласиться.", "Other people write in your chats, and their text may try to talk an AI into something. So read the window before you agree.")),
            ])
            if yes { settings.isOn = true; service.forgetRefusals() }
            update()
        }
    }

    private var explanation: String {
        let writes = settings.writes
        return alkuL("""
            Программы на этом компьютере, которым вы разрешите доступ, смогут:

            • видеть список чатов, папки, контакты и время их входа;
            • читать и искать сообщения во всех ваших чатах, кроме секретных, защищённых паролем и служебного чата Telegram;
            • читать черновики;
            • скачивать файлы из этих чатов, смотреть участников, истории, звонки и подарки;
            • видеть профиль, баланс и историю звёзд, список устройств, настройки приватности и приложения;
            • открывать чаты и настройки в окне AlkuGram и делать его снимок (список чатов на нём закрыт).

            Прочитанное уходит ИИ, которым пользуется программа, то есть обычно на серверы его разработчика. Собеседники этого не видят, сообщения не становятся прочитанными.

            \(writes ? "Изменения (отправка, удаление, группы, профиль, настройки) включены: каждое AlkuGram сначала покажет вам и спросит." : "Изменения (отправка, удаление, группы, профиль, настройки) выключены, пока вы не включите их отдельно, и тогда о каждом спрашивают вас.")
            """, """
            Programs on this computer that you allow will be able to:

            • see your chat list, folders, contacts and when they were last seen;
            • read and search messages in all your chats except secret ones, those locked with the passcode and Telegram's service chat;
            • read drafts;
            • download files from these chats, see members, stories, calls and gifts;
            • see your profile, your Stars balance and history, your devices, privacy and app settings;
            • open chats and settings in AlkuGram's window and take a picture of it (without the chat list).

            What is read goes to the AI the program uses, usually to its maker's servers. The people you talk to don't see it, and no message becomes read.

            \(writes ? "Changes (sending, deleting, groups, your profile, settings) are on: AlkuGram shows you each one first, and asks." : "Changes (sending, deleting, groups, your profile, settings) are off until you switch them on separately, and then ask you every time.")
            """)
    }

    /// Registers this program with Claude Code; the user runs it.
    static var command: String {
        let environment = ProcessInfo.processInfo.environment
        let path = environment["APPIMAGE"] ?? (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")) ?? CommandLine.arguments[0]
        return "claude mcp add alkugram -- '\(path.replacingOccurrences(of: "'", with: "'\\''"))' --mcp"
    }

    private func showClients() {
        let clients = settings.allowed
        app.modals.info(title: alkuL("Разрешённые клиенты", "Allowed Clients"), text: clients.isEmpty ? alkuL("Пока ни одной программе не разрешён доступ.", "No program has access yet.") : clients.map { "• " + $0 }.joined(separator: "\n"))
    }

    private func revokeClients() {
        settings.allowed = []
        service.forgetRefusals()
        app.modals.toast(alkuL("Доступ отозван: каждая программа спросит снова.", "Access revoked: every program will ask again."))
    }

    // MARK: Demo

    func demoOptions() {
        // The demo's histories have no answer of their own for messages by id.
        if let server = app.demo?.server, server.answer("getMessages") == nil {
            server.on("getMessages") { request in
                let chat = request.int("chat_id") ?? 0, all = server.answer("getChatHistory")?(TDObject("getChatHistory", ["chat_id": chat, "from_message_id": 0, "offset": 0, "limit": 100])).objects("messages") ?? []
                return TDObject("messages", ["messages": request.ints("message_ids").map { id in all.first { $0.int("id") == id }?.fields ?? NSNull() as Any }])
            }
        }
        service.usesPlainIds = true
        if let name = app.option("--mcp-client") { settings.allowed = [name] }
        serves = app.flag("--mcp-demo")
        let tool = app.option("--mcp-ask")
        if serves || tool != nil { settings.isOn = true; settings.writes = true }
        if serves { app.after(0.3) { [self] in update() } }
        guard let tool else { return }
        let arguments = app.option("--mcp-arguments").flatMap { TDObject.parse($0)?.fields } ?? [:]
        app.after(1) { [self] in
            let answer = await service.answer(["op": "call", "client": "claude-code", "name": tool, "arguments": arguments])
            print("alkugram: MCP answered \(TDObject(answer).json())")
        }
    }
}
