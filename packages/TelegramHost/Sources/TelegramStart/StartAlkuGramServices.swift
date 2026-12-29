import AlkuGramBase
import AlkuGramServices
import ApiCredentials
import FeatureScreensUI
import Foundation
import InputDataUI
import Localization
import PlatformServices
import SwiftSignalKit
import TelegramContext
import TelegramCore

extension TelegramStart {
    public static func decideReports(isSample: Bool, isShot: Bool, usesTestServers: Bool, environment: [String: String] = ProcessInfo.processInfo.environment) {
        AlkuGramGate.decide(sample: isSample || environment["TG_ISOLATED_PROFILE"] != nil, shot: isShot, testServers: usesTestServers, environment: environment)
        CrashReportMark.fields = AlkuGramReports.crashMark
    }
}

final class StartAlkuGramServices {
    static let updateDelay: TimeInterval = 5, reportDelay: TimeInterval = 10, interval: TimeInterval = 30 * 60
    private let window: PortableWindow, isLocked: () -> Bool, accounts: Atomic<Int>
    private let reports: AlkuGramReports, updates: AlkuGramUpdateChecker, presence: AlkuGramPresence
    private let subscriptions = DisposableSet()
    private var timer: Foundation.Timer?, isAsking = false

    init?(_ states: Signal<OpenAccounts.State, NoError>, window: PortableWindow, folder: URL, isLocked: @escaping () -> Bool, service: AlkuGramService = .shared, defaults: UserDefaults = .settings, store: AlkuGramSettingsStore = .shared) {
        guard service.isOpen else { return nil }
        let count = Atomic(value: 0), crashes = CrashReportStore(handledKey: "alkugram.crash.handledUntil", defaults: defaults)
        (self.window, self.isLocked, accounts) = (window, isLocked, count)
        updates = AlkuGramUpdateChecker(service: service, defaults: defaults, store: store)
        reports = AlkuGramReports(service: service, defaults: defaults, store: store, crashes: Self.files(crashes), language: { appCurrentLanguage.languageCode }, accounts: { count.with { $0 } })
        presence = AlkuGramPresence(service: service, store: store, file: folder.appendingPathComponent("alkugram/presence.json"), key: { AlkuGramServiceKey.load { PackagedKeys.shared?.client } })
        AlkuGramProfile.usesAlkuGram = { [weak presence] in presence?.uses($0) ?? false }
        let people = NotificationCenter.default.addObserver(forName: AlkuGramPresence.didChange, object: nil, queue: .main) { _ in NotificationCenter.default.post(name: AlkuGramProfile.peopleChanged, object: nil) }
        let active = NotificationCenter.default.addObserver(forName: Platform.current.application.notification(.didBecomeActive), object: nil, queue: .main) { [weak self] _ in self?.checkForUpdate() }
        subscriptions.add(ActionDisposable { [people, active].forEach(NotificationCenter.default.removeObserver) })
        subscriptions.add((states |> deliverOnMainQueue).start(next: { [weak self] state in
            let own = state.accounts.map { $0.1 }.filter { !$0.testingEnvironment }
            _ = count.swap(own.count)
            self?.presence.setAccounts(own.map(Self.person))
        }))
        reports.followSettings()
        Queue.mainQueue().after(Self.updateDelay) { [weak self] in self?.checkForUpdate() }
        Queue.mainQueue().after(Self.reportDelay) { [weak self] in self?.work() }
        timer = Foundation.Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            self?.work()
            self?.checkForUpdate()
        }
    }

    deinit {
        timer?.invalidate()
        subscriptions.dispose()
    }

    static func files(_ store: CrashReportStore) -> AlkuGramCrashFiles {
        AlkuGramCrashFiles(waiting: { store.scan().map { ($0.url, $0.date) } }, handled: { file in store.markHandled(store.scan().filter { $0.url == file.url }) })
    }

    private func work() {
        reports.sendStatistics()
        reports.sendCrashes()
        presence.update()
    }

    private func checkForUpdate() {
        guard !isAsking, !isLocked() else { return }
        updates.check(force: false) { [weak self] outcome in
            guard let self, case let .available(update) = outcome, let words = updates.words(outcome), !isAsking, !isLocked() else { return }
            isAsking = true
            LoomAppUI.ask(words.text, title: words.title, ok: alkuL("Скачать", "Download"), cancel: alkuL("Позже", "Later"), plain: true, for: window, closed: { [weak self] in self?.isAsking = false }) { [weak self] answer in
                self?.isAsking = false
                if answer.ok { _ = Platform.current.workspace.open(update.url) } else { self?.updates.later(update) }
            }
        }
    }

    static func person(_ account: Account) -> AlkuGramAccount {
        AlkuGramAccount(id: account.peerId.id._internalGetInt64Value()) { [weak account] parameter, completion in
            guard let account else { return completion(nil) }
            let engine = TelegramEngine(account: account)
            let address = engine.peers.resolvePeerByName(name: AlkuGramProof.bot, referrer: nil) |> mapToSignal { result -> Signal<EnginePeer?, NoError> in
                if case let .result(peer) = result { return .single(peer) }
                return .complete()
            } |> take(1) |> mapToSignal { bot -> Signal<String?, NoError> in
                guard let bot else { return .single(nil) }
                return engine.messages.requestWebView(peerId: bot.id, botId: bot.id, url: AlkuGramProof.page, payload: parameter, themeParams: nil, fromMenu: false, replyToMessageId: nil, threadId: nil)
                    |> map { $0.url } |> `catch` { _ -> Signal<String?, NoError> in .single(nil) }
            }
            _ = (address |> take(1) |> timeout(30, queue: .mainQueue(), alternate: .single(nil)) |> deliverOnMainQueue).start(next: { completion($0.flatMap(AlkuGramProof.initData)) })
        }
    }
}
