import AlkuGramBase
import Foundation

public final class AlkuGramUpdateChecker {
    public struct Update: Equatable { public let build: Int, version: String, url: URL, notes: String, isRequired: Bool }
    public enum Outcome: Equatable { case nothing, upToDate, available(Update), failed(AlkuGramService.Failure) }

    static let interval: TimeInterval = 4 * 3600, retry: TimeInterval = 15 * 60, postponement: TimeInterval = 24 * 3600
    static let path = "/shop/v1/app/latest?platform=" + AlkuGramSystem.platform
    static let checkKey = "alkugram.update.lastCheck", buildKey = "alkugram.update.postponedBuild", untilKey = "alkugram.update.postponedUntil"

    private let service: AlkuGramService, defaults: UserDefaults, store: AlkuGramSettingsStore, current: Int, now: () -> Date
    private var isChecking = false, failedAt = Date.distantPast

    public init(service: AlkuGramService = .shared, defaults: UserDefaults, store: AlkuGramSettingsStore = .shared, current: Int = AlkuGramVersion.build, now: @escaping () -> Date = Date.init) {
        (self.service, self.defaults, self.store, self.current, self.now) = (service, defaults, store, current, now)
    }

    private func isDue(_ time: Date) -> Bool {
        service.isOpen && store.current.checkUpdates && abs(time.timeIntervalSince1970 - defaults.double(forKey: Self.checkKey)) >= Self.interval && time.timeIntervalSince(failedAt) >= Self.retry
    }

    public func check(force: Bool, completion: @escaping (Outcome) -> Void) {
        let time = now()
        guard !isChecking, force || isDue(time) else { return completion(.nothing) }
        isChecking = true
        service.object("GET", Self.path) { [self] result in
            isChecking = false
            switch result {
            case let .failure(failure):
                failedAt = time
                if case .refused(400, _) = failure { defaults.set(time.timeIntervalSince1970, forKey: Self.checkKey) }
                completion(.failed(failure))
            case let .success(answer):
                defaults.set(time.timeIntervalSince1970, forKey: Self.checkKey)
                completion(outcome(answer, force: force, time: time))
            }
        }
    }

    private func outcome(_ answer: [String: Any], force: Bool, time: Date) -> Outcome {
        func number(_ key: String) -> Int { (answer[key] as? NSNumber)?.intValue ?? 0 }
        func text(_ key: String, _ limit: Int) -> String { String((answer[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit)) }
        let build = number("build")
        guard build > current, let url = Self.page(answer["url"] as? String ?? "") else { return .upToDate }
        let update = Update(build: build, version: text("version", 32), url: url, notes: text("notes", 2000), isRequired: current < number("min_build"))
        let isPostponed = defaults.integer(forKey: Self.buildKey) == build && time.timeIntervalSince1970 < defaults.double(forKey: Self.untilKey)
        return force || update.isRequired || !isPostponed ? .available(update) : .nothing
    }

    static func page(_ address: String) -> URL? {
        guard let parts = URLComponents(string: address), parts.scheme?.lowercased() == "https", parts.host?.isEmpty == false, parts.user == nil else { return nil }
        return parts.url
    }

    public func later(_ update: Update) {
        defaults.set(update.build, forKey: Self.buildKey)
        defaults.set(now().addingTimeInterval(Self.postponement).timeIntervalSince1970, forKey: Self.untilKey)
    }

    public func words(_ outcome: Outcome) -> (title: String, text: String)? {
        let unchecked = alkuL("Обновления не проверены", "Updates Were Not Checked")
        switch outcome {
        case .nothing: return nil
        case .upToDate: return (alkuL("Обновлений нет", "No Updates"), alkuL("У вас последняя сборка (\(current)).", "You have the latest build (\(current))."))
        case .failed(.refused(400, _)): return (unchecked, alkuL("Сервер пока не знает о сборках для этой системы.", "The server does not know of builds for this system yet."))
        case let .failed(failure): return (unchecked, failure.description)
        case let .available(update):
            let paragraphs = [alkuL("Вышла сборка \(update.build), у вас \(current).", "Build \(update.build) is out, you have \(current)."), update.notes,
                              update.isRequired ? alkuL("Эта версия больше не поддерживается — обновитесь.", "This version is no longer supported — please update.") : "",
                              alkuL("Откроется страница ", "This opens ") + (update.url.host ?? "")]
            return (alkuL("Доступно обновление", "Update Available"), paragraphs.filter { !$0.isEmpty }.joined(separator: "\n\n"))
        }
    }
}
