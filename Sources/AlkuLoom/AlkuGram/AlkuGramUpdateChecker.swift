import AlkuCore
import Foundation

/// Asks AlkuGram's service which build for Linux is current (AlkuGramUpdateChecker on the Mac) and says so when this one is
/// older. It only tells: nothing is downloaded or installed; the button opens the page in the browser.
///
/// On launch and when AlkuGram comes to the front, at most every four hours. "Later" hides a build for a day; a build older than
/// `min_build` is told every time.
@MainActor public final class AlkuGramUpdateChecker {
    public struct Update: Equatable {
        public var build: Int, version: String, url: String, notes: String
        /// This build is no longer supported.
        public var isRequired: Bool
    }
    public enum Outcome: Equatable {
        /// Not the time for it, switched off, or put off with "Later".
        case nothing
        case upToDate
        case available(Update)
        case failed(AlkuGramService.Failure)
    }

    static let interval: Double = 4 * 60 * 60
    /// A check that failed is not repeated at once by every click into the window.
    static let retry: Double = 15 * 60
    static let path = "/shop/v1/app/latest?platform=linux"

    let service: AlkuGramService, settings: LocalSettings, current: Int
    var now: () -> Double = { Date().timeIntervalSince1970 }
    private var isChecking = false
    private var failedAt = -Double.infinity

    public init(service: AlkuGramService, settings: LocalSettings = .shared, current: Int = AlkuGramVersion.build) {
        self.service = service
        self.settings = settings
        self.current = current
    }

    /// `force`: the user asked; the interval, the switch and "Later" do not count.
    public func check(force: Bool) async -> Outcome {
        let now = now()
        if !force {
            guard service.isOpen, AlkuGramSwitch.checkUpdates.isOn(in: settings), abs(now - (settings.number("alkugram.update.lastCheck") ?? 0)) >= Self.interval,
                  now - failedAt >= Self.retry else { return .nothing }
        }
        guard !isChecking else { return .nothing }
        isChecking = true
        defer { isChecking = false }
        let answer: [String: Any]
        switch await service.object("GET", Self.path) {
        case let .failure(failure):
            failedAt = now
            // The service does not know builds for Linux: an answer like any other, so the next question waits as long.
            if case .refused(400, _) = failure { settings.set("alkugram.update.lastCheck", now) }
            return .failed(failure)
        case let .success(object): answer = object
        }
        settings.set("alkugram.update.lastCheck", now)
        func number(_ key: String) -> Int { (answer[key] as? NSNumber)?.intValue ?? 0 }
        let build = number("build"), url = answer["url"] as? String ?? ""
        guard build > current, Self.isWebPage(url) else { return .upToDate }
        let update = Update(build: build, version: String((answer["version"] as? String ?? "").prefix(32)), url: url,
                            notes: String((answer["notes"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000)), isRequired: current < number("min_build"))
        if !force, !update.isRequired, settings.number("alkugram.update.postponedBuild") == Double(build), now < settings.number("alkugram.update.postponedUntil") ?? 0 { return .nothing }
        return .available(update)
    }

    /// Only a page in the browser may be opened.
    static func isWebPage(_ url: String) -> Bool {
        guard let parts = URLComponents(string: url) else { return false }
        return parts.scheme?.lowercased() == "https" && parts.host?.isEmpty == false && parts.user == nil
    }

    public func later(_ update: Update) {
        settings.set("alkugram.update.postponedBuild", update.build)
        settings.set("alkugram.update.postponedUntil", now() + 24 * 60 * 60)
    }

    // MARK: The notice

    /// What the alert says.
    public func words(_ outcome: Outcome) -> (title: String, text: String)? {
        switch outcome {
        case .nothing: return nil
        case .upToDate: return (alkuL("Обновлений нет", "No Updates"), alkuL("У вас последняя сборка для Linux (\(current)).", "You have the latest Linux build (\(current))."))
        case let .failed(failure):
            // The service answers 400 for a platform it does not know.
            if case .refused(400, _) = failure { return (alkuL("Обновления не проверены", "Updates Were Not Checked"), alkuL("Сервер пока не знает о сборках для Linux.", "The server does not know of Linux builds yet.")) }
            return (alkuL("Обновления не проверены", "Updates Were Not Checked"), failure.description)
        case let .available(update):
            var text = alkuL("Вышла сборка \(update.build), у вас \(current).", "Build \(update.build) is out, you have \(current).")
            if !update.notes.isEmpty { text += "\n\n" + update.notes }
            if update.isRequired { text += "\n\n" + alkuL("Эта версия больше не поддерживается — обновитесь.", "This version is no longer supported — please update.") }
            return (alkuL("Доступно обновление", "Update Available"), text + "\n\n" + alkuL("Откроется страница ", "This opens ") + (URLComponents(string: update.url)?.host ?? ""))
        }
    }
}
