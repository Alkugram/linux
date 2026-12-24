import AlkuCore
import AlkuLoom
import Foundation
import Glibc
import TDClient

/// What an AI tool may have written to a file: a chat's messages, Telegram's HTML export, the Stars transactions. The window shows
/// the whole path; the files go to the Downloads folder and never over another file.
@MainActor
public enum McpWriteExports {
    nonisolated static let group = McpToolGroup(changes: ["export_chat": chat, "export_chat_html": html, "export_stars_history": stars])

    /// Messages that no export for an AI tool has: of the service account, and of people and chats that are closed.
    public static func hides(_ message: TDObject, _ account: Account) -> Bool { McpAccess(account: account, settings: .shared).isClosed(message) }

    // MARK: Files

    /// A name nothing has yet. `create` makes sure of it once more.
    private static func path(_ change: McpChange, _ title: String, _ stamp: String, _ type: String) -> String {
        let folder = change.service.exportFolder, name = String(ChatExport.sanitize(title).prefix(60)) + " " + stamp
        var path = "\(folder)/\(name).\(type)", number = 2
        while FileManager.default.fileExists(atPath: path) { path = "\(folder)/\(name) \(number).\(type)"; number += 1 }
        return path
    }

    /// The user's yes comes as `approved`: without it nothing is written.
    private static func create(_ path: String, _ data: Data, _ approved: McpApproved) throws {
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: (folder as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        mkdir(folder, 0o700)
        // Not through a link somebody put in the folder's place.
        let place = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard place >= 0 else { throw McpError("The folder can't be opened: \(folder)") }
        defer { close(place) }
        let name = (path as NSString).lastPathComponent, file = openat(place, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw McpError("The file can't be made: \(path)") }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        do { try handle.write(contentsOf: data) } catch { unlinkat(place, name, 0); throw McpError("The file wasn't saved: \(error.localizedDescription)") }
    }

    private static func stamp(_ format: String, _ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    private static func exported(_ change: McpChange) async throws -> Int64 {
        let chat = try await change.chat()
        guard !change.service.account.keepsContent(chat) else { throw McpError("“\(change.reader.title(chat))” doesn't let its content be saved.") }
        return chat
    }

    private static func file(_ path: String) -> McpChange.Fact { McpChange.fact("Файл", "File", path) }

    // MARK: A chat as text

    static func chat(_ change: McpChange) async throws -> Any {
        let chat = try await exported(change), limit = change.arguments.number("limit", 500), isJSON = change.arguments.text("format") == "json", reader = change.reader
        let path = path(change, reader.title(chat), stamp("yyyy-MM-dd"), isJSON ? "json" : "md")
        let approved = try await change.confirm(alkuL("Сохранить переписку в файл?", "Export the Chat to a File?"), alkuL("Экспортировать", "Export"), chats: [chat], [change.place(chat), McpChange.fact("Последних сообщений", "Newest messages", alkuL("до \(limit)", "up to \(limit)")), file(path)],
                                                note: alkuL("Программа сможет прочитать этот файл и передать его дальше.", "The program can read this file and pass it on."))
        var found: [[String: Any]] = [], problem: String?, before: Int64?, seen = 0
        while seen < limit {
            do {
                let page = try await reader.older(chat, nil, before: before, min(100, limit - seen))
                guard let oldest = page.last?.int("id") else { break }
                seen += page.count
                before = oldest
                found += page.filter(ChatExport.isExportable).compactMap { message in reader.json(message).map { $0.merging(["unix": message.int("date") ?? 0]) { $1 } } }
            } catch let error as TDError { problem = error.message; break }
        }
        guard !found.isEmpty else { throw McpError(problem.map { "Telegram: " + $0 } ?? "There are no messages to export in “\(reader.title(chat))”.") }
        found.reverse()
        let dates = found.map { $0["unix"] as? Int64 ?? 0 }
        for index in found.indices { found[index]["unix"] = nil }
        let data = isJSON ? try JSONSerialization.data(withJSONObject: ["chat": reader.json(chat) as Any, "messages": found], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) : markdown(reader.title(chat), found, dates)
        // The chat may have been closed while its messages were read.
        guard !change.access.isClosed(chat) else { throw McpError(McpAccess.closed) }
        try create(path, data, approved)
        var result: [String: Any] = ["chat": reader.json(chat) as Any, "messages": found.count, "file": path, "from": dates.first ?? 0, "to": dates.last ?? 0, "note": "send_file can share the file; it stays on this computer."]
        if let problem { result["incomplete"] = "Only the newest \(found.count) messages were saved: \(problem)" }
        return result
    }

    static func markdown(_ title: String, _ messages: [[String: Any]], _ dates: [Int64]) -> Data {
        var lines = ["# \(title)", ""], day = ""
        for (message, date) in zip(messages, dates) {
            let stamp = stamp("yyyy-MM-dd HH:mm", Date(timeIntervalSince1970: TimeInterval(date)))
            if stamp.prefix(10) != day { day = String(stamp.prefix(10)); lines += ["## \(day)", ""] }
            lines.append("**\(message["from"] as? String ?? "")** \(stamp.suffix(5)): \((message["text"] as? String ?? "").replacingOccurrences(of: "\n", with: "\n    "))")
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    // MARK: Telegram's export

    static func html(_ change: McpChange) async throws -> Any {
        let chat = try await exported(change), arguments = change.arguments
        let media = !arguments.has("media") || arguments.flag("media"), size = arguments.number("size_limit_mb", 100), last = arguments.number("last_messages")
        func day(_ name: String, isEnd: Bool = false) throws -> Int? {
            guard let text = arguments.text(name) else { return nil }
            guard let found = McpDates.date(text, zone: .current), found.isDay else { throw McpError("\(name) is a day like 2026-01-31.") }
            return Int((isEnd ? Calendar.current.date(byAdding: .day, value: 1, to: found.date) ?? found.date : found.date).timeIntervalSince1970)
        }
        let from = try day("from_date"), until = try day("until_date", isEnd: true)
        if let from, let until, from >= until { throw McpError("from_date is after until_date.") }
        let folder = ChatExport.destination(in: MediaViewer.downloadsFolder, title: change.reader.title(chat)).path
        var facts = [change.place(chat), McpChange.fact("Сообщения", "Messages", last.map { alkuL("последние \($0)", "the newest \($0)") } ?? alkuL("все", "all"))]
        if from != nil || until != nil { facts.append(McpChange.fact("Дни", "Days", (arguments.text("from_date") ?? "…") + " – " + (arguments.text("until_date") ?? "…"))) }
        facts += [McpChange.fact("Медиа", "Media", media ? alkuL("с файлами до \(size) МБ", "with files up to \(size) MB") : alkuL("без медиа", "without media")), McpChange.fact("Папка", "Folder", folder)]
        let approved = try await change.confirm(alkuL("Экспортировать чат в HTML?", "Export the Chat as HTML?"), alkuL("Экспортировать", "Export"), chats: [chat], facts)
        var fields: [String: Any] = ["chat": chat, "media": media, "size": Int64(size) << 20]
        fields["from"] = from
        fields["until"] = until
        fields["last"] = last
        try await approved.perform("exportChat", fields)
        var result: [String: Any] = ["started": true, "chat": change.reader.json(chat) as Any, "media": media, "folder": folder, "note": "AlkuGram shows the progress and opens the folder when it is done."]
        result["last_messages"] = last
        return result
    }

    // MARK: Stars

    static func stars(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments, reader = change.reader, isTON = arguments.text("currency") == "ton", direction = arguments.text("direction") ?? "all"
        let owner = try await reader.starsOwner(arguments)
        if isTON, owner != nil { throw McpError("Telegram gives only the user's own TON transactions here; leave chat out.") }
        if let from = try McpReader.day(arguments, "from_date"), let until = try McpReader.day(arguments, "until_date", isEnd: true), from >= until { throw McpError("from_date must not be after until_date.") }
        let unit = isTON ? "TON" : "Stars", path = path(change, owner.map(reader.title) ?? "My", unit + " " + stamp("yyyy-MM-dd HHmmss"), "csv")
        let ways = ["all": alkuL("все операции", "all transactions"), "incoming": alkuL("поступления", "incoming"), "outgoing": alkuL("расходы", "outgoing")]
        var facts = [McpChange.fact("Чьи", "Of", owner.map(change.described) ?? alkuL("ваши", "you")), McpChange.fact("Что", "What", unit + ", " + (ways[direction] ?? direction))]
        if arguments.has("from_date") || arguments.has("until_date") { facts.append(McpChange.fact("Дни", "Days", (arguments.text("from_date") ?? "…") + " – " + (arguments.text("until_date") ?? "…"))) }
        facts.append(file(path))
        let approved = try await change.confirm(alkuL("Сохранить историю операций в файл?", "Export the Transactions to a File?"), alkuL("Экспортировать", "Export"), chats: owner.map { [$0] } ?? [], facts,
                                                note: alkuL("Файл только сохраняется. Ничего не тратится.", "The file is only saved. Nothing is spent."))
        guard let answer = try await reader.starsHistory(arguments, limit: arguments.number("limit", 5000)) as? [String: Any], let items = answer["transactions"] as? [[String: Any]], !items.isEmpty else { throw McpError("There are no \(unit) transactions to export for these filters.") }
        try create(path, csv(items, unit), approved)
        let amounts: [Double] = items.filter { $0["failed"] == nil }.map(amount)
        let incoming = amounts.filter { $0 > 0 }.reduce(0, +), outgoing = amounts.filter { $0 < 0 }.reduce(0, +)
        var result: [String: Any] = ["chat": answer["chat"] ?? "me", "currency": isTON ? "ton" : "stars", "direction": direction, "file": path, "transactions": items.count, "total_in": incoming, "total_out": outgoing]
        result["from"] = items.last?["date"]
        result["to"] = items.first?["date"]
        if answer["more"] as? Bool == true { result["incomplete"] = "Only the latest \(items.count) transactions fit in one file; export again with until_date before the oldest one in the file." }
        return result
    }

    private static func amount(_ item: [String: Any]) -> Double { (item["amount"] as? Int64).map(Double.init) ?? item["amount"] as? Double ?? 0 }

    static func csv(_ items: [[String: Any]], _ unit: String) -> Data {
        // A cell that begins like a formula would be run by a table program.
        func words(_ value: Any?) -> String {
            guard let text = value as? String, let first = text.unicodeScalars.first else { return "" }
            return "=+-@\t\r".unicodeScalars.contains(first) ? "'" + text : text
        }
        func cell(_ text: String) -> String { text.contains { ",\"\n\r".contains($0) || $0.isNewline } ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text }
        var lines = ["date,unix_time,amount,currency,direction,counterparty,counterparty_id,username,kind,title,status,message_id,transaction_id"]
        for item in items {
            let date = (item["date"] as? String).flatMap { McpDates.date($0, zone: .current)?.date } ?? Date(timeIntervalSince1970: 0), with = item["with"] as? [String: Any]
            let id = (with?["id"]).map { "\($0)" } ?? "", number = (item["message_id"]).map { "\($0)" } ?? "", status = item["failed"] != nil ? "failed" : item["pending"] != nil ? "pending" : "done"
            lines.append([stamp("yyyy-MM-dd HH:mm:ss", date), String(Int(date.timeIntervalSince1970)), "\(item["amount"] ?? 0)", unit, amount(item) < 0 ? "out" : "in", words(with?["title"] ?? with?["name"] ?? item["with"]), id, words((with?["username"] as? String).map { $0.hasPrefix("@") ? String($0.dropFirst()) : $0 }),
                          words(item["kind"]), words(item["title"]), status, number, words(item["id"])].map(cell).joined(separator: ","))
        }
        return Data(("\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n").utf8)
    }
}
