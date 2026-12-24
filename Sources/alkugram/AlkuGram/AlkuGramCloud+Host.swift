import AlkuCore
import AlkuDesktop
import AlkuLoom
import Foundation
import LoomPlatform
import LoomUI
import TDClient

/// What AlkuGram does with its own servers (docs/alkugram-service.md): the update notice. Everything asks `AlkuGramService`,
/// which lets nothing out in shots, demo mode and tests (`OutsideGate`).
@MainActor func installAlkuGramCloud(_ app: AppContext) {
    let service = AlkuGramCloudDemo.service(app) ?? AlkuGramService()
    // The keyring is not even looked for while there is nothing to keep in it.
    var keyring: Keyring?
    if service.isOpen { if demo { keyring = MemoryKeyring() } else { keyring = SecretService.onSessionBus() } }
    let cloud = AlkuGramCloud(app.account, service: service, keyring: keyring, clientKey: demo ? { .success(AlkuGramCloudDemo.key) } : { AlkuGramClientKey.load() })
    alkuGramCloud = cloud
    let pages = app.settings.alkuExtraPages
    app.settings.alkuExtraPages = { cloud.pages() + pages() }

    // MARK: Updates
    func checkUpdates(force: Bool) {
        Task { @MainActor in
            let outcome = await cloud.updates.check(force: force)
            guard let words = cloud.updates.words(outcome) else { return }
            guard case let .available(update) = outcome else {
                if force { app.modals.info(title: words.title, text: words.text) }
                LoomTransaction.flush()
                return
            }
            // Behind the passcode the notice waits.
            func tell() {
                let later = update.isRequired ? [] : [ModalHost.Button("later", alkuL("Позже", "Later"))]
                app.modals.openAlert(title: words.title, text: words.text, buttons: [.init("open", alkuL("Открыть страницу", "Open the Page"), .accent)] + later) { button, _ in
                    MainActor.assumeIsolated { if button == "open" { openExternal(update.url) } else { cloud.updates.later(update) } }
                }
                LoomTransaction.flush()
            }
            if let lock = windowLock, lock.isLocked { lock.whenUnlocked { tell() } } else { tell() }
        }
    }
    cloud.onCheckUpdates = { checkUpdates(force: true) }

    // MARK: Statistics and crash reports
    let reports = cloud.reports
    reports.accounts = { 1 + otherAccounts().count }
    cloud.onShowReport = { title, text in
        Task { @MainActor in
            _ = await app.modals.present("alkugram.report", title: title, button: "OK", state: ["lines": .list(text.components(separatedBy: "\n").map { .string($0) })])
            LoomTransaction.flush()
        }
    }
    // A report that waits from the last run, or nothing to do with the switch off.
    reports.launched()

    // MARK: The Alk badge
    let presence = cloud.presence
    PeerMarks.usesAlkuGram = { id in MainActor.assumeIsolated { presence.uses(id) } }
    presence.onChange = { [weak app] in
        chatList.setNeedsUpdate()
        app?.pane.update()
        profile.refreshAlkuGram()
        app?.settings.alkuGramChanged()
        LoomTransaction.flush()
    }
    let hidden = cloud.hidden
    installHiddenMessages(app, cloud)
    let changed = LocalSettings.shared.onChange
    LocalSettings.shared.onChange = { key in
        changed?(key)
        if [AlkuGramSwitch.sendStats.key, AlkuGramSwitch.sendCrashes.key].contains(key) { MainActor.assumeIsolated { reports.settingsChanged() } }
        if [AlkuGramSwitch.hiddenEnabled.key, AlkuGramSwitch.hiddenRevealOnHold.key].contains(key) {
            MainActor.assumeIsolated { hidden.settingsChanged() }
            if key == AlkuGramSwitch.hiddenEnabled.key { Task { @MainActor in await hidden.update(force: true); alkuGramOthersDue?(true) } }
        }
        guard [AlkuGramSwitch.showAlkuGramPresence.key, AlkuGramSwitch.showAlkBadges.key].contains(key) else { return }
        MainActor.assumeIsolated { presence.onChange?() }
        Task { @MainActor in await presence.update(force: true); alkuGramOthersDue?(true) }
    }

    guard service.isOpen else { return }
    app.after(10) { Task { @MainActor in await reports.sendCrash(); await reports.sendStatistics() } }
    var isReady = app.account.store.myId != nil
    func ask() { Task { @MainActor in await presence.update(); await hidden.update(); alkuGramOthersDue?(false) } }
    func start() { app.after(1) { ask() } }
    if isReady { start() }
    app.onAccountChange { [weak app] _ in
        guard !isReady, app?.account.store.myId != nil else { return }
        isReady = true
        start()
    }
    app.after(5) { checkUpdates(force: false) }
    NotificationCenter.default.addObserver(forName: LoomWindow.didBecomeKeyNotification, object: app.window, queue: nil) { _ in
        MainActor.assumeIsolated { checkUpdates(force: false); Task { @MainActor in await reports.sendStatistics() }; if isReady { ask() } }
    }
}

nonisolated(unsafe) var alkuGramCloud: AlkuGramCloud?

/// AlkuGram's servers in demo mode: a stand-in inside the program.
///   --alku-server <update|required|current|unknown>   starts it; the word is what it says of a newer build ("unknown": it knows no Linux)
@MainActor enum AlkuGramCloudDemo {
    static var standIn: AlkuGramStandIn?
    /// Invented.
    nonisolated static var key: AlkuGramClientKey { AlkuGramClientKey(hex: String(repeating: "5a", count: 32))! }

    static func service(_ app: AppContext) -> AlkuGramService? {
        guard demo, let mode = app.option("--alku-server") else { return nil }
        standIn = AlkuGramStandIn { request in
            print("alkugram: stand-in server: \(request.method) \(request.path) \(String(decoding: request.body, as: UTF8.self).prefix(300))")
            if request.path.hasPrefix("/shop/v1/app/latest") {
                if mode == "unknown" { return .init(400, ["detail": "platform must be ios or android"]) }
                let newer = mode == "update" || mode == "required"
                return .init(200, ["platform": "linux", "build": newer ? 12 : AlkuGramVersion.build, "version": "0.2", "url": "https://example.org/alkugram-linux", "min_build": mode == "required" ? 10 : 0,
                                   "notes": alkuL("Скрытые сообщения, значок Alk и быстрее список чатов.", "Hidden messages, the Alk badge and a faster chat list.")])
            }
            if request.path == "/presence/session" { return .init(200, ["token": "demo-token", "expires": 604_800]) }
            // Marina, Lena and Igor, of the invented people, use AlkuGram.
            if request.path == "/presence" { return .init(200, ["v": 3, "h": [2001, 2003, 2005].map { AlkuGramCloud.demoHash($0) }], headers: ["Etag": "\"demo\""]) }
            if request.path == "/keys/register", let key = request.object["publicKey"] as? String {
                DispatchQueue.main.async { receive(app, for: key) }
                return .init(204)
            }
            // Marina and Lena have keys.
            if request.path == "/keys/lookup" { return .init(200, [2001, 2003].reduce(into: [String: [String]]()) { $0["\($1)"] = [AlkuGramCloud.demoKey($1)] }) }
            return .init(request.path == "/shop/v1/stats/ping" || request.path == "/shop/v1/crash" ? 200 : request.path == "/keys/remove" ? 204 : 404)
        }
        // After the demo's other scripts, which answer the same requests.
        if let server = app.demo?.server { app.after(0.1) {
            server.on("searchPublicChat", when: { $0.string("username") == AlkuGramCloud.demoBot.name }) { _ in
                TDObject("chat", ["id": AlkuGramCloud.demoBot.id, "title": "Alku Helper", "type": ["@type": "chatTypePrivate", "user_id": AlkuGramCloud.demoBot.id]])
            }
            let id = AlkuGramCloud.demoBot.id
            server.on("openWebApp", when: { $0.int("bot_user_id") == id }) { request in
                TDObject("webAppInfo", ["launch_id": "77", "url": ["@type": "webAppUrl", "url": (request.string("url") ?? "") + "#tgWebAppData=user%3Dinvented%26hash%3D00&tgWebAppVersion=9.0", "require_same_origin": false]])
            }
        } }
        return standIn.map { AlkuGramService(standIn: $0.port) }
    }
    /// Marina writes something hidden for the key that was just published.
    private static func receive(_ app: AppContext, for key: String) {
        guard let text = AlkuGramCloud.demoHidden(alkuL("Встречаемся в семь у станции, остальным не говори", "Meet me at seven by the station, don’t tell the others"), cover: alkuL("ладно 👍", "alright 👍"), for: key) else { return }
        let message: [String: Any] = [
            "@type": "message", "id": 899_999, "chat_id": 2001, "sender_id": ["@type": "messageSenderUser", "user_id": 2001], "date": Int(Date().timeIntervalSince1970), "is_outgoing": false,
            "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text, "entities": [Any]()] as [String: Any]] as [String: Any],
        ]
        app.demo?.server.push(TDObject("updateNewMessage", ["message": message]))
        app.demo?.server.push(TDObject("updateChatLastMessage", ["chat_id": 2001, "last_message": message, "positions": app.account.store.chats[2001]?.raw.objects("positions").map(\.fields) ?? []]))
    }
}
