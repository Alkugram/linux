import AlkuCore
import AlkuDesktop
import Foundation
import TDClient

// A command-line check of the TDLib layer: signs in and lists chats, sends a message or prints a chat's history.
//
//   alkugram-cli [--test-dc] [--dir DIR] [--phone P] [--code C] [--password W] [--name "First Last"] chats [N]
//   alkugram-cli ... send <chat id | me> <text>
//   alkugram-cli ... history <chat id | me> [N]
//
// On the test DC (--test-dc) a number 99966XYYYY signs in with the code XXXXX (X = DC 1…3) and no SMS is sent.

var arguments = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...(index + 1))
    return value
}
func flag(_ name: String) -> Bool {
    guard let index = arguments.firstIndex(of: name) else { return false }
    arguments.remove(at: index)
    return true
}
/// Asks on the terminal; with `secret`, the typed text is not echoed.
func ask(_ prompt: String, secret: Bool = false) -> String {
    FileHandle.standardError.write(Data(prompt.utf8))
    if secret { _ = system("stty -echo 2>/dev/null") }
    let line = readLine() ?? ""
    if secret { _ = system("stty echo 2>/dev/null"); FileHandle.standardError.write(Data("\n".utf8)) }
    return line.trimmingCharacters(in: .whitespacesAndNewlines)
}
func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data("alkugram-cli: \(text)\n".utf8))
    exit(1)
}

let testDC = flag("--test-dc")
let verbose = flag("--verbose")
let directory = option("--dir") ?? (NSHomeDirectory() + "/.local/share/AlkuGram/" + (testDC ? "test" : "main"))
let phone = option("--phone")
let code = option("--code")
let password = option("--password")
let name = option("--name") ?? "AlkuGram Test"
let command = arguments.first ?? "chats"
let rest = Array(arguments.dropFirst())

TDClient.execute(TDObject("setLogVerbosityLevel", ["new_verbosity_level": verbose ? 3 : 1]))

let credentials: ApiCredentials
if testDC {
    credentials = .tdlibSampleForTestDC
} else if let user = ApiCredentials.user() {
    credentials = user
} else {
    fail("no API credentials: set ALKUGRAM_API_ID and ALKUGRAM_API_HASH or ~/.config/AlkuGram/api.json, or use --test-dc")
}

let account = Account(config: AccountConfig(directory: URL(fileURLWithPath: directory), testDC: testDC, credentials: credentials))
account.setRunMode(shot: false, demo: false)
account.onError = { error in
    // A wrong code or password can be typed again; anything else ends the run.
    if ["PHONE_CODE_INVALID", "PASSWORD_HASH_INVALID"].contains(error.message) {
        FileHandle.standardError.write(Data("alkugram-cli: \(error.message), try again\n".utf8))
        switch account.authState {
        case .waitCode: account.submitCode(ask("Code: "))
        case .waitPassword: account.submitPassword(ask("Password: ", secret: true))
        default: fail("\(error)")
        }
    } else {
        fail("\(error)")
    }
}

/// The key of an encrypted account (DatabaseKeys): from its file or the desktop's keyring, or with the local passcode.
@MainActor func findKeys() async {
    let folder = account.config.directory.standardizedFileURL, root = folder.deletingLastPathComponent()
    let passcode = PasscodeStore(url: root.appendingPathComponent("passcode.json"))
    let keys = DatabaseKeys(root: root, keyring: SecretService.onSessionBus(), passcode: passcode)
    if keys.needsPasscode(folder) {
        let typed = ask("AlkuGram passcode: ", secret: true)
        let answer = await withCheckedContinuation { done in passcode.check(typed) { done.resume(returning: $0) } }
        guard case .right = answer else { fail("the passcode is wrong, or too many were tried") }
    }
    do { account.databaseKeys = try await keys.candidates(folder, prompt: true) } catch { fail("\(error)") }
    account.onDatabase = { key in
        guard let key else { fail("the database's key is wrong") }
        Task { @MainActor in await keys.opened(folder, with: key) }
    }
    account.start()
}

func chatId(_ text: String) -> Int64 {
    if text == "me" { return account.store.myId ?? 0 }
    guard let id = Int64(text) else { fail("not a chat id: \(text)") }
    return id
}

func run() async {
    switch command {
    case "login":
        if let me = try? await account.client.request(TDObject("getMe")) {
            print("Signed in as \(me.string("first_name") ?? "") \(me.string("last_name") ?? "") (id \(me.int("id") ?? 0))")
        }
    case "chats":
        let limit = rest.first.flatMap(Int.init) ?? 50
        await account.loadMainChats(count: limit)
        let ids = account.store.mainList.prefix(limit)
        print("\(ids.count) chats")
        for id in ids {
            guard let chat = account.store.chats[id] else { continue }
            let pin = account.store.isPinned(id) ? "📌 " : ""
            let unread = chat.unreadCount > 0 ? " [\(chat.unreadCount)]" : ""
            print("\(id)\t\(pin)\(chat.title)\(unread)\t\(MessagePreview.text(chat.lastMessage).prefix(60))")
        }
    case "send":
        guard rest.count >= 2 else { fail("send <chat id | me> <text>") }
        let id = chatId(rest[0])
        _ = try? await account.client.request(TDObject("createPrivateChat", ["user_id": id, "force": false]))
        do {
            let message = try await account.client.request(account.guarded(TDObject("sendMessage", [
                "chat_id": id,
                "input_message_content": ["@type": "inputMessageText", "text": ["@type": "formattedText", "text": rest.dropFirst().joined(separator: " ")]],
            ]), to: id))
            print("sent \(message.int("id") ?? 0) to \(id)")
            try await Task.sleep(nanoseconds: 2_000_000_000) // let TDLib deliver it before closing
        } catch {
            fail("\(error)")
        }
    case "selftest":
        // Runs the message menu's server actions (the same Account functions the app calls) on test messages of
        // its own in one chat, checking each on the server. Prints the test messages' ids for `delete`.
        guard let first = rest.first else { fail("selftest <chat id | me>") }
        let id = chatId(first)
        _ = try? await account.client.request(TDObject("createPrivateChat", ["user_id": id, "force": false]))
        func latest(_ text: String) async -> Int64? {
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                let page = try? await account.client.request(TDObject("getChatHistory", ["chat_id": id, "from_message_id": 0, "offset": 0, "limit": 10, "only_local": false]))
                if let m = page?.objects("messages").first(where: { $0.bool("is_outgoing") && $0.object("sending_state") == nil
                    && $0.object("content")?.object("text")?.string("text") == text }) { return m.int("id") }
            }
            return nil
        }
        func message(_ mid: Int64) async -> TDObject? { try? await account.client.request(TDObject("getMessage", ["chat_id": id, "message_id": mid])) }
        func check(_ name: String, _ ok: Bool) { print("\(ok ? "ok  " : "FAIL") \(name)") }
        let text = "AlkuGram Linux: проверка 🐧👍✨"
        account.sendText(text, to: id)
        guard let mid = await latest(text) else { fail("the test message never arrived") }
        check("send with emoji (\(mid))", true)
        _ = try? await account.client.request(TDObject("addMessageReaction", ["chat_id": id, "message_id": mid,
            "reaction_type": ["@type": "reactionTypeEmoji", "emoji": "👍"], "is_big": false, "update_recent_reactions": true]))
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let reacted = await message(mid)
        check("reaction 👍", (reacted?.object("interaction_info")?.object("reactions")?.objects("reactions") ?? []).contains { $0.object("type")?.string("emoji") == "👍" })
        let edited = text + " (изменено)"
        account.editMessage(id, mid, MessageEdit(FormattedText(edited)))
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        check("edit", await message(mid)?.object("content")?.object("text")?.string("text") == edited)
        account.pinMessage(id, mid, silent: true, onlyForSelf: false)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        check("pin", await message(mid)?.bool("is_pinned") == true)
        account.unpinMessage(id, mid)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        check("unpin", await message(mid)?.bool("is_pinned") == false)
        account.forwardMessages([mid], from: id, to: [id], comment: "")
        var forwarded: Int64?
        for _ in 0..<20 where forwarded == nil {
            try? await Task.sleep(nanoseconds: 500_000_000)
            let page = try? await account.client.request(TDObject("getChatHistory", ["chat_id": id, "from_message_id": 0, "offset": 0, "limit": 5, "only_local": false]))
            forwarded = page?.objects("messages").first(where: { $0.object("forward_info") != nil && $0.object("sending_state") == nil
                && $0.object("content")?.object("text")?.string("text") == edited })?.int("id")
        }
        check("forward (\(forwarded ?? 0))", forwarded != nil)
        print("ids \(mid) \(forwarded ?? 0)")
    case "delete":
        guard rest.count >= 2 else { fail("delete <chat id | me> <message id>...") }
        let id = chatId(rest[0])
        let ids = rest.dropFirst().compactMap { Int64($0) }.filter { $0 != 0 }
        account.deleteMessages(id, ids, revoke: true)
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        var gone = true
        for mid in ids where (try? await account.client.request(TDObject("getMessage", ["chat_id": id, "message_id": mid]))) != nil { gone = false }
        print(gone ? "ok   delete \(ids)" : "FAIL delete \(ids)")
    case "history":
        guard let first = rest.first else { fail("history <chat id | me> [N]") }
        let id = chatId(first)
        let limit = rest.dropFirst().first.flatMap(Int.init) ?? 20
        _ = try? await account.client.request(TDObject("openChat", ["chat_id": id]))
        var messages: [TDObject] = []
        var from: Int64 = 0
        while messages.count < limit {
            guard let batch = try? await account.client.request(TDObject("getChatHistory", ["chat_id": id, "from_message_id": from, "offset": 0, "limit": limit - messages.count, "only_local": false])) else { break }
            let items = batch.objects("messages")
            if items.isEmpty { break }
            messages += items
            from = items.last?.int("id") ?? 0
        }
        for message in messages.reversed() {
            let date = Date(timeIntervalSince1970: TimeInterval(message.int("date") ?? 0))
            let out = message.bool("is_outgoing") ? "→" : "←"
            print("\(message.int("id") ?? 0)\t\(date)\t\(out) \(MessagePreview.text(message))")
        }
    case "langpack":
        // Telegram's language pack for Telegram for macOS (target "macos"), as a .strings file: what the Mac app
        // downloads when the user picks a language. Plural forms become key_zero / _one / _two / _few / _many / _other.
        guard let language = rest.first else { fail("langpack <language id, e.g. ru> [target]") }
        let target = rest.dropFirst().first ?? "macos"
        _ = try? await account.client.request(TDObject("setOption", ["name": "localization_target", "value": ["@type": "optionValueString", "value": target]]))
        do {
            let pack = try await account.client.request(TDObject("getLanguagePackStrings", ["language_pack_id": language, "keys": [String]()]))
            func quoted(_ text: String) -> String {
                "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n") + "\""
            }
            var lines: [String] = []
            for item in pack.objects("strings") {
                guard let key = item.string("key"), let value = item.object("value") else { continue }
                switch value.type {
                case "languagePackStringValueOrdinary":
                    lines.append("\(quoted(key)) = \(quoted(value.string("value") ?? ""));")
                case "languagePackStringValuePluralized":
                    for form in ["zero", "one", "two", "few", "many", "other"] {
                        if let text = value.string("\(form)_value"), !text.isEmpty { lines.append("\(quoted(key + "_" + form)) = \(quoted(text));") }
                    }
                default: break
                }
            }
            print(lines.sorted().joined(separator: "\n"))
        } catch {
            fail("\(error)")
        }
    default:
        fail("unknown command \(command)")
    }
}

account.onAuthState = { state in
    switch state {
    case .waitPhoneNumber:
        account.submitPhone(phone ?? ask("Phone number (international format): "))
    case .waitCode(_, let length):
        guard let code else {
            account.submitCode(ask("Code (\(length) digits, sent by Telegram): "))
            return
        }
        // On the test DC the code is the DC digit repeated: --code test fills it in for the code's length.
        if code == "test", let phone, phone.count > 5 {
            let test = String(repeating: phone[phone.index(phone.startIndex, offsetBy: 5)], count: length)
            if verbose { print("code length \(length), sending \(test)") }
            account.submitCode(test)
        } else {
            account.submitCode(code)
        }
    case .waitPassword(let hint):
        account.submitPassword(password ?? ask("Two-step verification password" + (hint.isEmpty ? "" : " (hint: \(hint))") + ": ", secret: true))
    case .waitRegistration:
        let parts = name.split(separator: " ", maxSplits: 1).map(String.init)
        account.register(firstName: parts.first ?? "Test", lastName: parts.count > 1 ? parts[1] : "")
    case .ready:
        Task { @MainActor in
            await run()
            fflush(stdout); _exit(0)
        }
    case .closed:
        fflush(stdout); _exit(0)
    default:
        break
    }
}
Task { @MainActor in await findKeys() }
dispatchMain()
