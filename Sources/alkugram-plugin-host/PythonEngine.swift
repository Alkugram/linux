import AlkuPluginKit
import CAlkuPlugins
import CAlkuPocketPy
import CCrypto
import Foundation

/// exteraGram-style `.plugin` files in pocketpy, over the Mac's own Python sources: its AlkuGramPythonPlugins.swift and
/// AlkuGramPythonRuntime.swift. On the Mac all plugins share one interpreter; here each has its own.
final class PythonEngine: Engine {
    private var id = "", storage: [String: Any] = [:], actions: [String] = [], hooks = "", nextToken = 1
    private var isLoaded = false

    /// What the client asks beyond the Mac's dispatcher: the order of the send hooks.
    private static let extra = """
        import _alku_host as _host
        def priority(payload):
            best = None
            for entry in _host._send_hooks:
                if best is None or entry[0] > best:
                    best = entry[0]
            return "" if best is None else str(int(best))
        """

    func prepare() -> String? {
        alkupy_init { command, payload in
            pythonEngine?.native(String(cString: command), String(cString: payload)).flatMap { strdup($0) }
        }
        pythonEngine = self
        if let error = exec("_alku_host", AlkuGramPythonSources.host, PluginLimits.pythonCall) ?? exec("_alku_linux", Self.extra, PluginLimits.pythonCall) { return error }
        // Foundation's regular expressions and libcrypto open their files now.
        _ = PythonRegex.handle(PluginPipe.json(["op": "sub", "pattern": "(?i)(\\w+)", "string": "Привет, world", "flags": 0, "extra": ["repl": "\\1", "count": 1]]))
        return Self.digest([1, 2, 3], "sha256").count == 64 ? nil : "libcrypto does not work"
    }

    private func exec(_ module: String, _ source: String, _ milliseconds: Int) -> String? {
        alkubox_begin(Int32(milliseconds + PluginLimits.grace))
        defer { alkubox_end() }
        guard let error = alkupy_exec(module, source, Int64(milliseconds)) else { return nil }
        defer { alkupy_free(error) }
        return String(cString: error)
    }

    private struct Failure: Error { let text: String }

    private func call(_ function: String, _ payload: String = "", module: String = "_alku_host", _ milliseconds: Int = PluginLimits.pythonCall) -> Result<String, Failure> {
        alkubox_begin(Int32(milliseconds + PluginLimits.grace))
        defer { alkubox_end() }
        var failed: Int32 = 0
        guard let result = alkupy_call(module, function, payload, Int64(milliseconds), &failed) else { return .failure(Failure(text: "no result")) }
        defer { alkupy_free(result) }
        let text = String(cString: result)
        return failed != 0 ? .failure(Failure(text: text)) : .success(text)
    }

    /// Calls and tells the client of an error, and of hooks and menu items that came or went.
    @discardableResult
    private func run(_ function: String, _ payload: String, _ milliseconds: Int = PluginLimits.pythonCall) -> String? {
        let result = call(function, payload, milliseconds)
        reportHooks()
        switch result {
        case .success(let text): return text
        case .failure(let error): send(["ev": "error", "text": Self.last(error.text)]); return nil
        }
    }

    private func reportHooks() {
        guard isLoaded, case .success(let priority) = call("priority", module: "_alku_linux"), case .success(let menu) = call("menu_items", "MESSAGE_CONTEXT_MENU") else { return }
        let items = (try? JSONSerialization.jsonObject(with: Data(menu.utf8))) as? [[String: Any]] ?? []
        actions = items.compactMap { $0["id"] as? String }
        guard hooks != priority + "|" + menu else { return }
        hooks = priority + "|" + menu
        send(["ev": "hooks", "outgoing": !priority.isEmpty, "priority": Int(priority) ?? 0, "timeout": PluginLimits.pythonSend, "incoming": false, "settings": true,
              "actions": items.compactMap { $0["text"] as? String }])
    }

    func load(source: String, id: String, storage: [String: Any], russian: Bool) -> String? {
        self.id = id
        self.storage = storage
        let module = "plugin_" + id.replacingOccurrences(of: "-", with: "_")
        if let error = exec(module, AlkuGramPythonSources.prepare(source), PluginLimits.pythonCall) { return Self.explain(error, source, russian) }
        if case .failure(let error) = call("load_plugin", PluginPipe.json(["id": id, "module": module])) { return Self.explain(error.text, source, russian) }
        isLoaded = true
        reportHooks()
        return nil
    }

    /// A scheduled task; below zero, the answer to a `send_request`.
    func timer(_ id: Int) {
        if id > 0 { run("run_scheduled", String(id), PluginLimits.pythonTask); return }
        run("api_result", PluginPipe.json(["token": -id, "error": "send_request is not supported on Linux"]), PluginLimits.pythonTask)
    }

    func handle(_ message: [String: Any]) {
        switch message["op"] as? String {
        case "outgoing":
            let text = message["text"] as? String ?? "", chat = message["chat"] as? [String: Any]
            var answer: [String: Any] = ["ev": "sent", "call": message["call"] ?? 0, "action": "text", "text": text]
            if let reply = run("on_send", PluginPipe.json(["account": 0, "peer": chat?["id"] ?? 0, "text": text]), PluginLimits.pythonSend).flatMap({ PluginPipe.object($0) }) {
                if reply["action"] as? String == "cancel" { answer["action"] = "cancel" } else { answer["text"] = reply["text"] as? String ?? text }
            }
            send(answer)
        case "action":
            guard let index = message["index"] as? Int, actions.indices.contains(index), let item = message["message"] as? [String: Any] else { return }
            // The Mac's names for the message's fields.
            let object: [String: Any] = ["id": item["id"] ?? 0, "text": item["text"] ?? "", "dialog_id": item["chatId"] ?? 0, "date": item["date"] ?? 0,
                                         "outgoing": item["outgoing"] ?? false, "from_id": item["fromId"] ?? 0]
            run("menu_click", PluginPipe.json(["id": actions[index], "message": object]))
        case "settings":
            var rows = run("settings", id).flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [[String: Any]] } ?? []
            for index in rows.indices { rows[index]["button"] = rows[index]["type"] as? String == "text" }
            send(["ev": "rows", "call": message["call"] ?? 0, "rows": rows])
        case "set": run("settings_set", PluginPipe.json(["id": id, "key": message["key"] ?? "", "value": message["value"] ?? NSNull()]))
        case "click": run("settings_click", PluginPipe.json(["id": id, "index": message["index"] ?? 0]))
        default: break
        }
    }

    // MARK: What Python asks (AlkuGramPythonPlugins.handle)

    fileprivate func native(_ command: String, _ payload: String) -> String? {
        switch command {
        // The Mac's copy fails on `hashlib.sha256(text.encode())`: pocketpy's bytes() takes no bytes.
        case "import" where payload == "hashlib.py" || payload == "hashlib":
            return AlkuGramPythonSources.modules[payload]?.replacingOccurrences(of: "self._parts.append(bytes(data))", with: "self._parts.append(data if isinstance(data, bytes) else bytes(data))")
        case "import": return AlkuGramPythonSources.modules[payload]
        case "print": send(["ev": "log", "text": payload]); return nil
        case "re": return PythonRegex.handle(payload)
        case "http": return http(payload)
        default: break
        }
        let request = PluginPipe.object(payload) ?? [:]
        switch command {
        case "log":
            let text = request["text"] as? String ?? ""
            send(["ev": request["level"] as? String == "error" ? "error" : "log", "text": text])
        case "hash": return Self.digest((request["bytes"] as? [NSNumber] ?? []).map { UInt8(truncatingIfNeeded: $0.intValue) }, (request["algorithm"] as? String ?? "").lowercased())
        case "toast", "copy": send(["ev": command, "text": request["text"] as? String ?? ""])
        case "send":
            guard let peer = request["peer"] as? NSNumber, let text = request["text"] as? String, !text.isEmpty else { return nil }
            send(["ev": "send", "chat": peer, "text": text, "reply": request["reply"] ?? NSNull()])
        // The plugin's own storage, whatever id it names.
        case "settings_load": return PluginPipe.json(storage)
        case "settings_save":
            guard let values = request["values"] as? [String: Any] else { return nil }
            storage = values
            send(["ev": "storeAll", "values": values])
        case "schedule":
            guard let token = request["token"] as? Int else { return nil }
            if !timers.add(token, after: Double(max(0, request["delay"] as? Int ?? 0))) { send(["ev": "error", "text": "Too many timers"]) }
        case "api":
            // send_request: any Telegram method as the user. Not for plugins here, as on the Mac.
            guard let token = request["token"] as? Int else { return nil }
            _ = timers.add(-token, after: 0)
        default: break // visual effects, the player, Android's peer records
        }
        return nil
    }

    /// `requests` waits for its answer. The time does not count as the plugin's, and other messages wait in the inbox.
    private func http(_ payload: String) -> String {
        guard var request = PluginPipe.object(payload), var url = URLComponents(string: request["url"] as? String ?? "") else { return PluginPipe.json(["error": "invalid url"]) }
        if let params = request["params"] as? [String: Any], !params.isEmpty {
            url.queryItems = (url.queryItems ?? []) + params.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: "\($0.value)") }
        }
        let seconds = min(30, max(1, (request["timeout"] as? NSNumber)?.doubleValue ?? 15)), token = nextToken
        nextToken += 1
        request["headers"] = (request["headers"] as? [String: Any] ?? [:]).mapValues { "\($0)" }
        send(["ev": "fetch", "token": token, "url": url.string ?? "", "method": request["method"] as? String ?? "GET", "headers": request["headers"] ?? [:],
              "body": request["body"] as? String ?? NSNull(), "timeout": seconds * 1000])
        alkubox_end()
        defer { alkubox_begin(Int32(PluginLimits.pythonTask + PluginLimits.grace)) }
        let end = Timers.now + seconds * 1000 + 2000
        while Timers.now < end {
            if let answer = inbox.take(where: { $0["op"] as? String == "answer" && $0["token"] as? Int == token }) {
                return PluginPipe.json(answer.filter { ["status", "text", "url", "headers", "error"].contains($0.key) })
            }
            inbox.more(wait: Int32(max(1, end - Timers.now)))
        }
        return PluginPipe.json(["error": "timeout"])
    }

    private static func digest(_ bytes: [UInt8], _ algorithm: String) -> String {
        let kinds: [String: OpaquePointer?] = ["md5": EVP_md5(), "sha1": EVP_sha1(), "sha256": EVP_sha256(), "sha512": EVP_sha512()]
        guard let kind = kinds[algorithm] ?? nil else { return "" }
        var output = [UInt8](repeating: 0, count: 64), length: UInt32 = 0
        guard EVP_Digest(bytes, bytes.count, &output, &length, kind, nil) == 1 else { return "" }
        return output.prefix(Int(length)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Errors (AlkuGramPythonPlugins.explain)

    private static func last(_ error: String) -> String { error.split(separator: "\n").suffix(3).joined(separator: "\n") }

    private static func explain(_ error: String, _ source: String, _ russian: Bool) -> String {
        func android(_ usage: String) -> String {
            russian ? "Плагин использует Android-API (\(usage)), на Linux он не работает." : "The plugin uses an Android API (\(usage)) that doesn't exist on Linux."
        }
        if let usage = androidUsage(source) { return android(usage) }
        let lines = error.split(separator: "\n").map(String.init)
        if let missing = lines.last(where: { $0.hasPrefix("ImportError") }) {
            for prefix in AlkuGramPythonSources.androidOnlyPrefixes where missing.contains("'\(prefix)") { return android(prefix) }
        }
        if lines.contains(where: { $0.contains("finally clause is not supported") }) {
            return russian ? "В плагине есть try/finally, его интерпретатор AlkuGram пока не поддерживает." : "The plugin uses try/finally, which AlkuGram's interpreter doesn't support yet."
        }
        return last(error)
    }

    /// The first Android-only module or Java bridge a plugin imports, if any.
    private static func androidUsage(_ source: String) -> String? {
        for line in source.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("from ") || trimmed.hasPrefix("import ") else { continue }
            let module = trimmed.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            if module == "android" || ["android.", "androidx", "com.exteragram", "org.telegram.ui", "org.telegram.messenger"].contains(where: { module.hasPrefix($0) }) || module == "hook_utils" { return module }
            if module == "java", trimmed.contains("jclass") || trimmed.contains("dynamic_proxy") { return "java" }
        }
        return nil
    }
}

private var pythonEngine: PythonEngine?
