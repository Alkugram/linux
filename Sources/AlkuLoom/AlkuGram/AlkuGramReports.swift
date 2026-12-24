import AlkuCore
import CAlkuCloud
import Foundation

/// The usage check-in and the crash reports (AlkuGramStatsPinger and AlkuGramCrashReporter on the Mac, where neither has a switch).
/// Here both are on too, but can be turned off, and the settings page shows the very bodies that are sent.
@MainActor public final class AlkuGramReports {
    static let pingPath = "/shop/v1/stats/ping", crashPath = "/shop/v1/crash"
    static let interval: Double = 3 * 3600, retry: Double = 15 * 60
    /// A report older than this is thrown away.
    static let oldest: Double = 14 * 86400

    private let service: AlkuGramService, settings: LocalSettings
    var now: () -> Double = { Date().timeIntervalSince1970 }
    public var accounts: () -> Int = { 1 }
    private var failedAt = -Double.infinity, isSending = false

    init(service: AlkuGramService, settings: LocalSettings) {
        self.service = service
        self.settings = settings
    }

    private var sendsStatistics: Bool { AlkuGramSwitch.sendStats.isOn(in: settings) }
    private var sendsCrashes: Bool { AlkuGramSwitch.sendCrashes.isOn(in: settings) }
    /// What the handler writes and the next launch sends (mode 600).
    var crashFile: URL { settings.url.deletingLastPathComponent().appendingPathComponent("crash-report.txt") }

    // MARK: What is sent

    /// The number stands only once something is to be sent; otherwise the page shows that there would be one.
    private var number: String { service.isOpen && (sendsStatistics || sendsCrashes) ? settings.installId : alkuL("(случайный номер, появится перед отправкой)", "(a random number, made before something is sent)") }

    private static let system: String = {
        let lines = (try? String(contentsOfFile: "/etc/os-release", encoding: .utf8))?.split(separator: "\n") ?? []
        func value(_ name: String) -> String {
            lines.first { $0.hasPrefix(name + "=") }.map { $0.dropFirst(name.count + 1).filter { $0 != "\"" && ($0.isLetter || $0.isNumber || " .-_".contains($0)) } } ?? ""
        }
        return String("Linux \(value("NAME")) \(value("VERSION_ID"))".trimmingCharacters(in: .whitespaces).prefix(32))
    }()
    /// The Mac tells its model; here it is only the kind of processor.
    private static let processor: String = {
        var name = utsname()
        uname(&name)
        return withUnsafeBytes(of: &name.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()

    func statistics() -> [String: Any] {
        ["install_id": number, "version": AlkuGramVersion.string, "build": String(AlkuGramVersion.build), "os": Self.system, "device": Self.processor,
         "lang": String(Strings.shared.language.prefix(2)), "accounts": accounts()]
    }

    /// The crash that waits to be sent.
    func crash() -> [String: Any]? { (try? String(contentsOf: crashFile, encoding: .utf8)).flatMap(crash) }

    func crash(_ report: String) -> [String: Any]? {
        let parts = report.components(separatedBy: "--stack--\n")
        var fields: [String: String] = [:]
        for line in parts[0].split(separator: "\n") {
            guard let sign = line.firstIndex(of: "=") else { continue }
            fields[String(line[..<sign])] = String(line[line.index(after: sign)...])
        }
        guard parts.count == 2, let kind = fields["kind"], let time = Int(fields["time"] ?? "") else { return nil }
        // A program's folder may be in the user's own, whose name is theirs.
        let stack = parts[1].split(separator: "\n").map { line -> String in
            let end = line.firstIndex(of: "(") ?? line.firstIndex(of: "[") ?? line.endIndex
            return (line[..<end].split(separator: "/").last.map(String.init) ?? "") + line[end...]
        }.joined(separator: "\n")
        return ["install_id": number, "build": fields["build"] ?? "", "version": fields["version"] ?? "", "os": fields["os"] ?? "", "device": fields["device"] ?? "",
                "kind": kind, "reason": fields["reason"] ?? "", "stack": String(stack.prefix(60000)), "time": time]
    }

    func exampleCrash() -> [String: Any] {
        crash("kind=SIGSEGV\ntime=\(Int(now()))\n\(header)reason=Signal 11\n--stack--\n/usr/lib/alkugram/alkugram(+0x5c1a40)[0x55d0c1a40]\n/usr/lib/libgtk-4.so.1(+0x1f20)[0x7f0000001f20]\n/usr/lib/libc.so.6(+0x29d90)[0x7f0000029d90]") ?? [:]
    }

    /// A body as it goes out, on lines of its own.
    func shown(_ body: [String: Any]) -> String {
        // Line breaks of the stack are shown as such.
        String(decoding: AlkuGramService.json(body, pretty: true), as: UTF8.self).replacingOccurrences(of: "\\n", with: "\n      ")
    }

    private var header: String { "build=\(AlkuGramVersion.build)\nversion=\(AlkuGramVersion.string)\nos=\(Self.system)\ndevice=\(Self.processor)\n" }

    // MARK: When

    /// Watches for crashes unless the user turned that off; then forgets one that was written before. A run that sends nothing
    /// leaves the report of the user's own run alone.
    public func launched() {
        guard service.isOpen else { return }
        guard sendsCrashes else { try? FileManager.default.removeItem(at: crashFile); return }
        try? FileManager.default.createDirectory(at: crashFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = alkucloud_catch_crashes(crashFile.path, header)
    }

    public func settingsChanged() {
        launched()
        guard sendsStatistics || sendsCrashes else {
            settings.set("alkugram.installId", nil)
            settings.set("alkugram.statsLastPing", nil)
            return
        }
        Task { await sendStatistics() }
    }

    public func sendStatistics() async {
        guard service.isOpen, sendsStatistics, !isSending, abs(now() - (settings.number("alkugram.statsLastPing") ?? 0)) >= Self.interval, now() - failedAt > Self.retry else { return }
        isSending = true
        defer { isSending = false }
        let time = now()
        guard case .success = await service.object("POST", Self.pingPath, body: statistics()) else { failedAt = time; return }
        // Turned off meanwhile: nothing of it stays.
        if sendsStatistics { settings.set("alkugram.statsLastPing", time) }
    }

    public func sendCrash() async {
        guard service.isOpen, sendsCrashes, let body = crash() else { return }
        if now() - Double(body["time"] as? Int ?? 0) > Self.oldest { try? FileManager.default.removeItem(at: crashFile); return }
        if case .success = await service.object("POST", Self.crashPath, body: body) { try? FileManager.default.removeItem(at: crashFile) }
    }
}
