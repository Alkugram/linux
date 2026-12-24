import CAlkuCloud
import Foundation
import LoomCore

/// The window after a crash right at the start (CrashRecoveryUI on the Mac): the program ended with a signal in its first 15
/// seconds, so the next start may end the same way before the user can do anything. Nothing here opens an account.
public enum CrashRecovery {
    /// The Mac's `instantCrashInterval`.
    static let instant = 15.0

    public struct Marker: Equatable {
        public var signal: Int, seconds: Double
        public var isInstant: Bool { seconds < CrashRecovery.instant }

        init?(_ text: String) {
            let words = text.split(whereSeparator: \.isWhitespace)
            guard words.count == 2, let signal = Int(words[0]), let time = Int(words[1]), signal > 0, time >= 0 else { return nil }
            (self.signal, seconds) = (signal, Double(time) / 1000)
        }
    }

    static func file(_ folder: URL) -> URL { folder.appendingPathComponent("start-crash") }

    /// What the run before left, once: the mark is gone after it was read.
    public static func take(_ folder: URL) -> Marker? {
        let file = file(folder), text = try? String(contentsOf: file, encoding: .utf8)
        try? FileManager.default.removeItem(at: file)
        return text.flatMap(Marker.init)
    }

    /// Whether the run before crashed at its start, without taking the mark away.
    public static func isMarked(_ folder: URL) -> Bool {
        (try? String(contentsOf: file(folder), encoding: .utf8)).flatMap(Marker.init)?.isInstant == true
    }

    /// Marks a crash from now on.
    public static func arm(_ folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = alkucloud_mark_crashes(file(folder).path)
    }
    public static func disarm() { _ = alkucloud_mark_crashes(nil) }

    /// What "Reset Local Data" deletes: the accounts of this computer and AlkuGram's settings. The user's own keys beside the
    /// settings (api.json, client-key) and everything else stay. Empty for any folder that is not `…/AlkuGram/accounts`.
    public static func local(accounts: URL, settings: URL) -> [URL] {
        let accounts = accounts.standardizedFileURL, data = accounts.deletingLastPathComponent()
        guard accounts.lastPathComponent == "accounts", data.lastPathComponent == "AlkuGram", data.pathComponents.count > 2 else { return [] }
        return [accounts, data.appendingPathComponent("main"), settings.standardizedFileURL].filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Only after the user confirmed. What could not be deleted.
    public static func reset(_ files: [URL]) -> [URL] {
        files.filter { (try? FileManager.default.removeItem(at: $0)) == nil && FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: The window's state

    public enum Update: Equatable {
        /// Nothing was asked yet: AlkuGram's server hears of this computer only after a click.
        case idle
        case checking
        case upToDate
        case failed(String)
        /// The page of the new build; `opened` once the browser has it.
        case available(version: String, page: String, opened: Bool)
    }

    /// What the window says and does; the host draws it and does what `Step` names.
    public struct Model: Equatable {
        public enum Step: Equatable { case none, goOn, quit, check, open(String), reset }
        public var update = Update.idle
        public private(set) var isConfirming = false

        public init() {}

        public mutating func press(_ event: String) -> Step {
            switch event {
            case "primary":
                switch update {
                case .idle, .upToDate, .failed: update = .checking; return .check
                case .checking: return .none
                case let .available(version, page, opened):
                    if opened { return .quit }
                    update = .available(version: version, page: page, opened: true)
                    return .open(page)
                }
            case "secondary": return isConfirming ? .none : .goOn
            case "reset": isConfirming = true; return .none
            case "confirmCancel": isConfirming = false; return .none
            case "confirmReset": return isConfirming ? .reset : .none
            default: return .none
            }
        }

        /// Return: the main button, but never one that ends the program; in the question it means no, as on the Mac.
        public mutating func pressReturn() -> Step {
            if isConfirming { return press("confirmCancel") }
            if case .available(_, _, true) = update { return .none }
            return press("primary")
        }
        /// Escape and the window's close button.
        public mutating func pressEscape() -> Step { press(isConfirming ? "confirmCancel" : "secondary") }

        public func state(_ strings: Strings) -> [String: Value] {
            func t(_ key: String) -> Value { .string(strings("CrashRecovery." + key)) }
            var key = "idle", symbol = "", title = strings("CrashRecovery.Idle"), detail = strings("CrashRecovery.IdleDetail"), button = "CheckNow"
            switch update {
            case .idle: symbol = "icon.menu.menu_globe"
            case .checking: (key, title, detail) = ("checking", strings("CrashRecovery.Checking"), strings("CrashRecovery.CheckingDetail"))
            case .upToDate: (key, symbol, title, detail, button) = ("upToDate", "icon.generalCheck", strings("CrashRecovery.UpToDate"), strings("CrashRecovery.UpToDateDetail"), "CheckAgain")
            case let .failed(why): (key, symbol, title, detail, button) = ("failed", "hidden.about.warning", strings("CrashRecovery.Failed"), why, "TryAgain")
            case let .available(version, page, opened):
                (key, symbol, title, button) = ("available", "hidden.about.warning", strings("CrashRecovery.Available").replacingOccurrences(of: "%1$@", with: version), opened ? "Quit" : "OpenPage")
                detail = strings("CrashRecovery.AvailableDetail").replacingOccurrences(of: "%1$@", with: URLComponents(string: page)?.host ?? "")
            }
            return ["title": t("Title"), "message": t("Description"), "continueTitle": t("ContinueAnyway"), "resetTitle": t("Reset"),
                    "confirmTitle": t("ResetTitle"), "confirmText": t("ResetInfo"), "confirmCancel": t("Cancel"), "confirmReset": t("ResetConfirm"),
                    "card": .record(["key": .string(key), "spinning": .bool(update == .checking), "symbol": .string(symbol), "title": .string(title), "detail": .string(detail), "progress": .null]),
                    "primaryTitle": t(button), "primaryEnabled": .bool(update != .checking), "secondaryEnabled": .bool(true), "showsWebsite": .bool(false), "showsReset": .bool(true),
                    "confirming": .bool(isConfirming)]
        }
    }
}

extension Strings {
    static let recoveryTexts: [String: (en: String?, ru: String)] = [
        "CrashRecovery.Title": ("AlkuGram Quit Unexpectedly", "AlkuGram неожиданно завершился"),
        "CrashRecovery.Description": ("AlkuGram closed right after it opened. The latest version usually fixes this.", "AlkuGram закрылся сразу после запуска. Обычно это исправляет последняя версия."),
        "CrashRecovery.Idle": ("Look for a newer version", "Проверьте, нет ли новой версии"),
        "CrashRecovery.IdleDetail": ("This asks AlkuGram’s server. Nothing about you is sent.", "Запрос уйдёт на сервер AlkuGram. О вас ничего не передаётся."),
        "CrashRecovery.CheckNow": ("Check for Updates", "Проверить"),
        "CrashRecovery.CheckAgain": (nil, "Проверить снова"),
        "CrashRecovery.TryAgain": (nil, "Повторить"),
        "CrashRecovery.Checking": (nil, "Проверка обновлений…"),
        "CrashRecovery.CheckingDetail": ("Looking for a newer version of AlkuGram.", "Ищем новую версию AlkuGram."),
        "CrashRecovery.UpToDate": (nil, "У вас последняя версия"),
        "CrashRecovery.UpToDateDetail": ("If AlkuGram keeps quitting, try resetting its local data.", "Если AlkuGram продолжает закрываться, попробуйте сбросить локальные данные."),
        "CrashRecovery.Failed": ("Couldn’t check for updates", "Не удалось проверить обновления"),
        "CrashRecovery.Available": ("AlkuGram %1$@ is out", "Вышел AlkuGram %1$@"),
        "CrashRecovery.AvailableDetail": ("Download it from %1$@ and install it over this one.", "Скачайте его с %1$@ и установите поверх этого."),
        "CrashRecovery.OpenPage": ("Open Download Page", "Открыть страницу"),
        "CrashRecovery.Quit": ("Quit AlkuGram", "Завершить AlkuGram"),
        "CrashRecovery.ContinueAnyway": (nil, "Всё равно продолжить"),
        "CrashRecovery.Reset": (nil, "Сбросить локальные данные…"),
        "CrashRecovery.ResetTitle": (nil, "Сбросить локальные данные?"),
        "CrashRecovery.ResetConfirm": (nil, "Сбросить"),
        "CrashRecovery.Cancel": (nil, "Отмена"),
        "CrashRecovery.ResetInfo": ("AlkuGram will delete all accounts on this computer, with their secret chats, downloaded files and settings. This can’t be undone. Cloud chats will be available after you log in again. The old sessions stay in Devices until you end them there.",
                                    "AlkuGram удалит с этого компьютера все аккаунты, их секретные чаты, загруженные файлы и настройки. Отменить это нельзя. Облачные чаты появятся, когда вы войдёте снова. Старые сеансы останутся в разделе «Устройства», пока вы их не завершите."),
    ]
}
