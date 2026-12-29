import AlkuGramBase
import Foundation

public struct AlkuGramCrashFiles {
    public typealias File = (url: URL, date: Date)
    let waiting: () -> [File], handled: (File) -> Void

    public init(waiting: @escaping () -> [File], handled: @escaping (File) -> Void) { (self.waiting, self.handled) = (waiting, handled) }
}

public final class AlkuGramReports {
    static let pingPath = "/shop/v1/stats/ping", crashPath = "/shop/v1/crash"
    static let interval: TimeInterval = 3 * 3600, retry: TimeInterval = 15 * 60, oldest: TimeInterval = 14 * 86400
    static let installKey = "alkugram.installId", pingKey = "alkugram.statsLastPing"
    public static let markKey = "alkugram_reported"

    private let service: AlkuGramService, defaults: UserDefaults, store: AlkuGramSettingsStore
    private let isUnreported: () -> Bool, crashes: AlkuGramCrashFiles, language: () -> String, accounts: () -> Int, now: () -> Date
    private var failedAt = Date.distantPast, isPinging = false, isSendingCrash = false
    private var following: (() -> Void)?

    public init(service: AlkuGramService = .shared, defaults: UserDefaults, store: AlkuGramSettingsStore = .shared, isUnreported: @escaping () -> Bool = { AlkuGramGate.isUnreported },
                crashes: AlkuGramCrashFiles, language: @escaping () -> String, accounts: @escaping () -> Int, now: @escaping () -> Date = Date.init) {
        (self.service, self.defaults, self.store, self.isUnreported) = (service, defaults, store, isUnreported)
        (self.crashes, self.language, self.accounts, self.now) = (crashes, language, accounts, now)
    }

    deinit { following?() }

    private var isOpen: Bool { service.isOpen && !isUnreported() }

    private func installId() -> String {
        if let known = defaults.string(forKey: Self.installKey), !known.isEmpty { return known }
        let made = UUID().uuidString.lowercased()
        defaults.set(made, forKey: Self.installKey)
        return made
    }

    public func followSettings() {
        guard following == nil else { return }
        following = store.observe { [weak self] settings in DispatchQueue.main.async { self?.settingsChanged(settings) } }
    }

    func settingsChanged(_ settings: AlkuGramSettings) {
        guard isOpen, !settings.sendStats, !settings.sendCrashes else { return }
        for key in [Self.installKey, Self.pingKey] where defaults.object(forKey: key) != nil { defaults.removeObject(forKey: key) }
    }

    func statistics(_ id: String) -> [String: Any] {
        ["install_id": id, "version": AlkuGramVersion.string, "build": String(AlkuGramVersion.build), "os": AlkuGramSystem.release, "device": AlkuGramSystem.processor,
         "lang": String(language().prefix(2)), "accounts": accounts()]
    }

    public func sendStatistics() {
        let start = now()
        guard isOpen, store.current.sendStats, !isPinging, start.timeIntervalSince(failedAt) > Self.retry,
              abs(start.timeIntervalSince1970 - defaults.double(forKey: Self.pingKey)) >= Self.interval else { return }
        isPinging = true
        service.object("POST", Self.pingPath, body: statistics(installId())) { [self] result in
            isPinging = false
            guard case .success = result else { return failedAt = start }
            if store.current.sendStats { defaults.set(start.timeIntervalSince1970, forKey: Self.pingKey) }
        }
    }

    public func sendCrashes() {
        guard isOpen, store.current.sendCrashes, !isSendingCrash else { return }
        isSendingCrash = true
        send(crashes.waiting().sorted { $0.date < $1.date }[...])
    }

    private func send(_ files: ArraySlice<AlkuGramCrashFiles.File>) {
        guard let file = files.first, isOpen, store.current.sendCrashes else { return isSendingCrash = false }
        let isOld = now().timeIntervalSince(file.date) > Self.oldest
        guard !isOld, let data = try? Data(contentsOf: file.url), let report = Self.crash(data, date: file.date) else {
            crashes.handled(file)
            return send(files.dropFirst())
        }
        service.object("POST", Self.crashPath, body: report.merging(["install_id": installId()]) { $1 }) { [self] result in
            guard case .success = result else { return isSendingCrash = false }
            crashes.handled(file)
            send(files.dropFirst())
        }
    }

    static func crash(_ data: Data, date: Date) -> [String: Any]? {
        guard let line = data.firstIndex(of: UInt8(ascii: "\n")), let header = (try? JSONSerialization.jsonObject(with: data[..<line])) as? [String: Any], header[markKey] as? String == "1",
              let body = (try? JSONSerialization.jsonObject(with: data[data.index(after: line)...])) as? [String: Any], let threads = body["threads"] as? [[String: Any]] else { return nil }
        let exception = body["exception"] as? [String: Any] ?? [:], images = body["usedImages"] as? [[String: Any]] ?? []
        let crashed = threads.first { $0["triggered"] as? Bool == true } ?? threads.first ?? [:]
        let stack = (crashed["frames"] as? [[String: Any]] ?? []).map { frame -> String in
            let index = frame["imageIndex"] as? Int ?? -1, offset = frame["imageOffset"] as? Int ?? 0
            let name = images.indices.contains(index) ? images[index]["name"] as? String ?? "?" : "?"
            return "\(name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? "?")(+0x\(String(offset, radix: 16)))"
        }
        let signal = exception["signal"] as? String ?? "SIGNAL", codes = exception["codes"] as? String ?? ""
        return ["build": header["alkugram_build"] as? String ?? "", "version": header["alkugram_version"] as? String ?? "", "os": AlkuGramSystem.release, "device": AlkuGramSystem.processor,
                "kind": signal, "reason": codes.isEmpty ? signal : "\(signal) \(codes)", "stack": String(stack.joined(separator: "\n").prefix(60000)), "time": Int(date.timeIntervalSince1970)]
    }

    public static var crashMark: [String: String] {
        AlkuGramGate.isOpen && !AlkuGramGate.isUnreported ? [markKey: "1", "alkugram_build": String(AlkuGramVersion.build), "alkugram_version": AlkuGramVersion.string] : [:]
    }

    public func example() -> String {
        String(decoding: AlkuGramService.json(statistics(defaults.string(forKey: Self.installKey) ?? alkuL("(случайный номер, появится перед отправкой)", "(a random number, made before something is sent)")), pretty: true), as: UTF8.self)
    }
}
