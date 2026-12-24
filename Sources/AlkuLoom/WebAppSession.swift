import AlkuCore
import AlkuTheme
import Foundation
import TDClient

/// The window of a mini app (WebKitGTK in Sources/alkugram/WebApps+Host.swift, a stand-in in tests).
@MainActor
public protocol WebAppWindow: AnyObject {
    /// An event of the page's top frame: where that page is, its name and JSON, and where the window is now.
    var onMessage: ((_ sender: String, _ event: String, _ json: String, _ current: String?) -> Void)? { get set }
    /// "main", "secondary", "back", "settings", "reload", "close" (the user wants to close), "size", "fullscreen", "windowed",
    /// "closed", "crashed".
    var onEvent: ((String) -> Void)? { get set }
    /// The page wants to open an address outside its window.
    var onOutside: ((String) -> Void)? { get set }
    var size: (width: Double, height: Double) { get }
    func load(_ url: String)
    func run(_ script: String)
    func setButton(_ name: String, visible: Bool, active: Bool, busy: Bool, text: String, color: String?, textColor: String?)
    func setBackground(_ color: String)
    /// Asks in a dialog of the app's own, never in the page. Answers the button's index, nil when it was closed.
    func ask(_ title: String, _ text: String, _ buttons: [String]) async -> Int?
    func setFullscreen(_ on: Bool)
    /// Fetches a file as the page would, to a temporary path; nil when it failed. One at a time.
    func download(_ url: String) async -> String?
    /// Leaves the screen with its dialogs, which answer nil.
    func setHidden(_ hidden: Bool)
    func close()
}

/// The web engine's sandbox cannot start: no page is opened without it.
public struct WebAppNoSandbox: Error { public init() {} }

/// Opens mini apps and games. The first time a bot's app opens the user is asked; before that click neither TDLib nor
/// the bot hears of it.
@MainActor
public final class WebApps {
    let account: Account
    let strings: Strings
    let modals: ModalHost
    let bots: BotActions
    public var palette: Palette
    /// The bots whose apps the user agreed to open.
    let consent: URL
    let folder: URL
    public var makeWindow: ((_ bot: Int64, _ title: String) throws -> WebAppWindow)?
    /// Whether pages can be shown, and safely.
    public var checkEngine: () throws -> Void = {}
    public var openTelegramLink: (String) -> Void = { _ in }
    public var openOutside: (String) -> Void = { _ in }
    public var log: (String) -> Void = { _ in }
    /// Brings the main window forward: choices of chats and places are made there.
    public var showMain: () -> Void = {}
    /// Pays an invoice of a mini app in the main window (Payments+Host.swift).
    public var openInvoice: ((_ slug: String, _ done: @escaping (Invoices.Status) -> Void) -> Void)?
    public var readClipboard: (@escaping (String?) -> Void) -> Void = { $0(nil) }
    /// Opens the story editor with a file and a caption.
    public var composeStory: ((_ path: String, _ caption: String) -> Void)?
    /// SecureStorage, and the camera window that reads QR codes until it is closed.
    public var secrets: WebAppSecrets?
    public var scanCode: ((_ found: @escaping (String) -> Void) async -> Void)?
    public var stopScan: () -> Void = {}
    /// A file from an app is in the Downloads folder.
    public var saved: (String) -> Void = { _ in }
    public private(set) var sessions: [WebAppSession] = []
    private var asking = false
    /// The joins that wait for a guard bot's word.
    private var joins: Set<Int64> = []
    /// A guard bot let the user into this chat.
    public var onJoined: (Int64) -> Void = { _ in }
    /// The passcode's lock screen is there: windows hide, dialogs end, pages are not heard and no app opens.
    public var isLocked = false {
        didSet { if isLocked != oldValue { for session in sessions { session.window.setHidden(isLocked) } } }
    }

    public init(account: Account, strings: Strings, modals: ModalHost, bots: BotActions, palette: Palette, folder: URL) {
        self.account = account
        self.strings = strings
        self.modals = modals
        self.bots = bots
        self.palette = palette
        self.folder = folder
        consent = folder.appendingPathComponent("allowed.json")
    }

    private var agreed: Set<Int64> {
        get { (try? JSONDecoder().decode(Set<Int64>.self, from: Data(contentsOf: consent))) ?? [] }
        set {
            try? FileManager.default.createDirectory(at: consent.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? JSONEncoder().encode(newValue).write(to: consent, options: .atomic)
        }
    }

    public func open(_ request: WebAppRequest) async {
        guard let makeWindow, !asking, !isLocked else { return }
        guard account.store.chats[request.chat]?.type != "chatTypeSecret" else { bots.unsupported(); return }
        asking = true
        defer { asking = false }
        let name = account.store.users[request.bot]?.name ?? request.title
        guard await Lockdown.opensMiniApp(name, game: request.source == .game), !isLocked else { return }
        // Without an engine nobody is asked anything.
        do { try checkEngine() } catch { failed(error, name); return }
        if !agreed.contains(request.bot) {
            let info = strings("WebApp.FirstOpen.Info", fallback: "%@ would like to open its web app to proceed.\n\nIt will be able to access your IP address and basic device info.")
            let more = strings("AlkuGram.Bot.App.Account", fallback: "It will also see your name, username and Telegram ID.")
            guard await modals.confirm(title: strings("WebApp.FirstOpen.Title", fallback: "Launch App"), text: info.replacingFirst("%@", with: name) + "\n\n" + more,
                                       ok: strings("Bot.LaunchApp", fallback: "Launch")) else { return }
            agreed.insert(request.bot)
        }
        guard let address = await address(request), WebAppBridge.origin(address.url) != nil else {
            modals.toast(strings("UnknownError", fallback: "An error occurred, please try again later."))
            return
        }
        guard request.source != .joinGuard || joins.contains(request.query) else { return } // decided meanwhile
        // It was locked while Telegram answered.
        guard !isLocked else {
            if address.launch != 0 { account.client.send(TDObject("closeWebApp", ["web_app_launch_id": address.launch])) }
            return
        }
        do {
            let window = try makeWindow(request.bot, name)
            let session = WebAppSession(self, request, window, name: name, address: address)
            sessions.append(session)
            session.start()
        } catch {
            if address.launch != 0 { account.client.send(TDObject("closeWebApp", ["web_app_launch_id": address.launch])) }
            failed(error, name)
        }
    }

    /// Joining `chat` (0: not known, a link's) needs the approval of a guard bot: opens its page. What the bot decided comes
    /// with `updateChatJoinResult`, whether or not its window is still open.
    public func openGuard(bot: Int64, query: Int64) async {
        joins.insert(query)
        _ = await account.privateChat(bot) // its name, for the question
        var request = WebAppRequest(bot: bot, chat: bot, url: "", title: strings("Presence.bot", fallback: "bot"), source: .joinGuard)
        request.query = query
        await open(request)
    }

    public func handle(_ update: TDObject) {
        guard update.type == "updateChatJoinResult", let query = update.int("query_id"), joins.remove(query) != nil else { return }
        for session in sessions where session.request.source == .joinGuard && session.request.query == query { session.close() }
        switch update.object("result")?.type {
        case "chatJoinRequestResultApproved": if let chat = update.int("chat_id"), chat != 0 { onJoined(chat) }
        case "chatJoinRequestResultQueued": modals.toast(strings("RequestJoin.Sent", fallback: "Join request sent"))
        default: modals.info(text: strings("UnknownError", fallback: "An error occurred, please try again later."))
        }
    }

    private func failed(_ error: Error, _ name: String) {
        log("mini app: \(error)")
        if error is WebAppNoSandbox {
            modals.info(title: name, text: strings("AlkuGram.Bot.App.NoSandbox", fallback: "The sandbox that keeps mini apps apart from your files cannot start on this system (bubblewrap needs user namespaces), so the app was not opened."))
            return
        }
        modals.info(title: name, text: strings("AlkuGram.Bot.App.NoEngine", fallback: "Mini apps need WebKitGTK. Install the package libwebkitgtk-6.0-4 and try again."))
    }

    func failedDownload() { modals.toast(strings("AlkuGram.Bot.App.DownloadFailed", fallback: "The file could not be downloaded.")) }

    struct Address {
        var url: String
        var sameOrigin: Bool
        var launch: Int64 = 0
    }

    private func address(_ request: WebAppRequest) async -> Address? {
        let parameters: [String: Any] = ["@type": "webAppOpenParameters", "theme": Self.theme(palette).merging(["@type": "themeParameters"]) { $1 }, "application_name": "tdesktop",
                                         "mode": ["@type": "webAppOpenModeCompact"]]
        func answer(_ object: TDObject?, launch: Int64 = 0) -> Address? {
            guard let object, let url = object.string("url"), !url.isEmpty else { return nil }
            return Address(url: url, sameOrigin: object.bool("require_same_origin"), launch: launch)
        }
        switch request.source {
        case .game: return Address(url: request.url, sameOrigin: true)
        case .keyboardButton, .inlineQuery, .sideMenu:
            return answer(await bots.request(TDObject("getWebAppUrl", ["bot_user_id": request.bot, "url": request.url, "parameters": parameters])))
        case .joinGuard:
            return answer(await bots.request(TDObject("getGuardBotWebAppUrl", ["query_id": String(request.query), "parameters": parameters])))
        case .link where request.app.isEmpty:
            return answer(await bots.request(TDObject("getMainWebApp", ["chat_id": 0, "bot_user_id": request.bot, "start_parameter": request.start, "parameters": parameters]))?.object("url"))
        case .link:
            return answer(await bots.request(TDObject("getWebAppLinkUrl", ["chat_id": 0, "bot_user_id": request.bot, "web_app_short_name": request.app, "start_parameter": request.start,
                                                                          "allow_write_access": false, "parameters": parameters])))
        case .inlineButton, .menuButton:
            let info = await bots.request(TDObject("openWebApp", ["chat_id": request.chat, "bot_user_id": request.bot, "url": request.url, "parameters": parameters]))
            return answer(info?.object("url"), launch: info?.int("launch_id") ?? 0)
        }
    }

    func ended(_ session: WebAppSession) { sessions.removeAll { $0 === session } }

    public func closeAll() { for session in sessions { session.close() } }

    /// The colours of the app's theme, as TDLib takes them (generateWebAppThemeParams).
    static func theme(_ palette: Palette) -> [String: Any] {
        colors(palette).reduce(into: [:]) { $0[$1.td] = Int($1.color.hex.dropFirst().prefix(6), radix: 16) ?? 0 }
    }

    /// And as pages do.
    static func pageTheme(_ palette: Palette) -> [String: Any] {
        colors(palette).reduce(into: [:]) { $0[$1.page] = "#" + $1.color.hex.dropFirst().prefix(6) }
    }

    private static func colors(_ p: Palette) -> [(td: String, page: String, color: RGBA)] {
        [("background_color", "bg_color", p["background"]), ("text_color", "text_color", p["text"]), ("hint_color", "hint_color", p["grayText"]),
         ("link_color", "link_color", p["link"]), ("button_color", "button_color", p["accent"]), ("button_text_color", "button_text_color", p["underSelectedColor"]),
         ("secondary_background_color", "secondary_bg_color", p["listBackground"]), ("header_background_color", "header_bg_color", p["listBackground"]),
         ("accent_text_color", "accent_text_color", p["accent"]), ("section_background_color", "section_bg_color", p["background"]),
         ("section_header_text_color", "section_header_text_color", p["listGrayText"]), ("subtitle_text_color", "subtitle_text_color", p["grayText"]),
         ("destructive_text_color", "destructive_text_color", p["redUI"]), ("bottom_bar_background_color", "bottom_bar_bg_color", p["grayForeground"]),
         ("section_separator_color", "section_separator_color", p["border"])]
    }
}

/// One open mini app: the page's events in, answers out.
@MainActor
public final class WebAppSession {
    unowned let apps: WebApps
    let request: WebAppRequest
    public let window: WebAppWindow
    let name: String
    let address: WebApps.Address
    private let launchOrigin: String
    /// A request with dialogs or a download is under way.
    var busy = false
    /// The QR scanner is open for this page.
    var scanning = false
    /// The user let this window fill the screen.
    var mayFill = false
    private var confirmsClosing = false
    /// A dialog is open: another one is refused, so a page cannot pile them up.
    private var asking = false
    private var sentData = false
    private(set) var ended = false
    /// An invoice of this app is open in the main window.
    var isPaying = false

    init(_ apps: WebApps, _ request: WebAppRequest, _ window: WebAppWindow, name: String, address: WebApps.Address) {
        self.apps = apps
        self.request = request
        self.window = window
        self.name = name
        self.address = address
        launchOrigin = WebAppBridge.origin(address.url) ?? ""
    }

    var strings: Strings { apps.strings }

    func start() {
        window.onMessage = { [weak self] sender, event, json, current in self?.receive(event, json, sender: sender, current: current) }
        window.onEvent = { [weak self] in self?.event($0) }
        window.onOutside = { [weak self] url in Task { @MainActor in await self?.openLink(url) } }
        window.setBackground("#" + apps.palette["background"].hex.dropFirst().prefix(6))
        apps.log("mini app opened: \(launchOrigin)")
        window.load(address.url)
    }

    public func close() {
        guard !ended else { return }
        ended = true
        if scanning { apps.stopScan() }
        if address.launch != 0 { apps.account.client.send(TDObject("closeWebApp", ["web_app_launch_id": address.launch])) }
        window.close()
        apps.ended(self)
    }

    public func themeChanged() { send("theme_changed", ["theme_params": WebApps.pageTheme(apps.palette)]) }

    private func event(_ name: String) {
        switch name {
        case "main": send("main_button_pressed", nil)
        case "secondary": send("secondary_button_pressed", nil)
        case "back": send("back_button_pressed", nil)
        case "settings": send("settings_button_pressed", nil)
        case "size": viewport()
        case "fullscreen", "windowed": send("fullscreen_changed", ["is_fullscreen": name == "fullscreen"])
        case "closed": close()
        case "crashed":
            close()
            apps.modals.toast(strings("UnknownError", fallback: "An error occurred, please try again later."))
        case "close":
            guard confirmsClosing else { close(); return }
            Task { @MainActor in
                if await ask(self.name, strings("Webpage.Confirm.Close", fallback: "Changes that you made may not be saved."), ok: strings("Webpage.Confirm.Ok", fallback: "Close Anyway")) { close() }
            }
        default: break
        }
    }

    // MARK: Out

    func send(_ event: String, _ data: [String: Any]?, to origin: String? = nil) {
        guard !ended else { return }
        window.run(WebAppBridge.script(event, data, origin: origin ?? launchOrigin))
    }

    func refuse(_ event: String, _ data: [String: Any], to origin: String) {
        if let answer = WebAppBridge.refusal(event, data) { send(answer.event, answer.data, to: origin) }
    }

    private func viewport(to origin: String? = nil) {
        let size = window.size
        send("viewport_changed", ["width": size.width, "height": size.height, "is_state_stable": true, "is_expanded": true], to: origin)
    }

    // MARK: Dialogs

    func ask(_ title: String, _ text: String, ok: String) async -> Bool {
        guard !asking, !apps.isLocked else { return false }
        asking = true
        defer { asking = false }
        return await window.ask(title, text, [strings("Modal.Cancel", fallback: "Cancel"), ok]) == 1 && !ended && !apps.isLocked
    }

    private func openLink(_ url: String) async {
        if LinkAction.isTelegram(url) {
            guard await ask(name, url, ok: strings("Webpage.ModalController.OpenLink", fallback: "Open Link")) else { return }
            apps.openTelegramLink(url)
            return
        }
        if Lockdown.rule(.links) == .never { apps.showMain(); Lockdown.openLink(url) {}; return }
        guard let address = LinkAction.external(url),
              await ask(strings("Webpage.ModalController.OpenLinkTitle", fallback: "Open Link?"), address, ok: strings("Webpage.ModalController.OpenLink", fallback: "Open Link")) else { return }
        apps.openOutside(address)
    }

    // MARK: In

    private func receive(_ event: String, _ json: String, sender: String, current: String?) {
        guard !ended, !apps.isLocked, json.utf8.count <= 1 << 20 else { return }
        let data = (try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)) as? [String: Any] ?? [:]
        guard WebAppBridge.allowed.contains(event), WebAppBridge.accepts(event, sameOrigin: address.sameOrigin, launch: launchOrigin, sender: sender, current: current),
              (request.source == .game) == WebAppBridge.games.contains(event) || event == "iframe_ready" else {
            apps.log("mini app: \(event.prefix(60)) refused")
            if sender == current { refuse(event, data, to: sender) }
            return
        }
        if request.source == .game { if event != "iframe_ready" { game(event) }; return }
        if self.request(event, data, sender) { return }
        switch event {
        case "web_app_close": close()
        case "web_app_request_theme": send("theme_changed", ["theme_params": WebApps.pageTheme(apps.palette)], to: sender)
        case "web_app_request_viewport", "web_app_expand": viewport(to: sender)
        case "web_app_request_safe_area": send("safe_area_changed", ["top": 0, "bottom": 0, "left": 0, "right": 0], to: sender)
        case "web_app_request_content_safe_area": send("content_safe_area_changed", ["top": 0, "bottom": 0, "left": 0, "right": 0], to: sender)
        case "web_app_setup_closing_behavior": confirmsClosing = data["need_confirmation"] as? Bool ?? false
        case "web_app_set_background_color": if let color = WebAppBridge.color(data["color"]) { window.setBackground(color) }
        case "web_app_setup_main_button", "web_app_setup_secondary_button":
            let text = String((data["text"] as? String ?? "").prefix(64))
            window.setButton(event == "web_app_setup_main_button" ? "main" : "secondary", visible: data["is_visible"] as? Bool ?? false && !text.isEmpty, active: data["is_active"] as? Bool ?? true,
                             busy: data["is_progress_visible"] as? Bool ?? false, text: text, color: WebAppBridge.color(data["color"]), textColor: WebAppBridge.color(data["text_color"]))
        case "web_app_setup_back_button", "web_app_setup_settings_button":
            window.setButton(event == "web_app_setup_back_button" ? "back" : "settings", visible: data["is_visible"] as? Bool ?? false, active: true, busy: false, text: "", color: nil, textColor: nil)
        case "web_app_open_popup": Task { @MainActor in await popup(data, sender) }
        case "web_app_open_link": if let url = data["url"] as? String { Task { @MainActor in await openLink(url) } }
        case "web_app_open_tg_link":
            // A path of t.me and nothing else. The app's own dialogs guard what such a link does.
            guard let path = data["path_full"] as? String, path.hasPrefix("/"), !path.hasPrefix("//") else { return }
            Task { @MainActor in await openLink("https://t.me" + path) }
        case "web_app_request_phone": Task { @MainActor in await phone(sender) }
        case "web_app_request_write_access": Task { @MainActor in await writeAccess(sender) }
        case "web_app_invoke_custom_method": Task { @MainActor in await custom(data, sender) }
        case "web_app_switch_inline_query": switchInline(data)
        case "web_app_data_send":
            // Only an app opened by a keyboard's button has this, once.
            guard request.source == .keyboardButton, !sentData, let text = data["data"] as? String, !text.isEmpty, text.utf8.count <= 4096 else { return }
            sentData = true
            apps.account.client.send(TDObject("sendWebAppData", ["bot_user_id": request.bot, "button_text": request.title, "data": text]))
            close()
        default: break
        }
    }

    private func popup(_ data: [String: Any], _ sender: String) async {
        let buttons = (data["buttons"] as? [[String: Any]] ?? []).prefix(3)
        guard !asking, let message = data["message"] as? String, !message.isEmpty else { send("popup_closed", [:], to: sender); return }
        asking = true
        defer { asking = false }
        let texts = buttons.map { button -> String in
            switch button["type"] as? String {
            case "ok": return strings("Modal.OK", fallback: "OK")
            case "close": return strings("WebApp.Close", fallback: "Close")
            case "cancel": return strings("Modal.Cancel", fallback: "Cancel")
            default: return String((button["text"] as? String ?? "OK").prefix(64))
            }
        }
        // The bot's name comes first: the words are the page's, not this app's.
        let title = String((data["title"] as? String ?? "").prefix(64))
        let answer = await window.ask(name, (title.isEmpty ? "" : title + "\n\n") + message.prefix(256), texts.isEmpty ? [strings("Modal.OK", fallback: "OK")] : Array(texts))
        let id = answer.flatMap { buttons.indices.contains($0) ? buttons[$0]["id"] as? String : nil }
        send("popup_closed", id.map { ["button_id": $0] } ?? [:], to: sender)
    }

    private func phone(_ sender: String) async {
        let store = apps.account.store
        guard let me = store.myId.flatMap({ store.users[$0]?.raw }), let phone = me.string("phone_number"), !phone.isEmpty,
              await ask(strings("Confirm.Header.PermissionInlineBotContact", fallback: "Share Your Phone Number?"),
                        name + "\n\n" + strings("Confirm.Desc.PermissionInlineBotContact", fallback: "The bot will know your phone number."), ok: strings("AlkuGram.Bot.Share", fallback: "Share")),
              let chat = await apps.bots.request(TDObject("createPrivateChat", ["user_id": request.bot, "force": false]))?.int("id") else {
            send("phone_requested", ["status": "cancelled"], to: sender)
            return
        }
        let contact: [String: Any] = ["@type": "contact", "phone_number": phone, "first_name": me.string("first_name") ?? "", "last_name": me.string("last_name") ?? "", "vcard": "", "user_id": store.myId ?? 0]
        let sent = await apps.bots.request(SendOptions().message(["@type": "inputMessageContact", "contact": contact], to: chat)) != nil
        send("phone_requested", ["status": sent ? "sent" : "cancelled"], to: sender)
    }

    private func writeAccess(_ sender: String) async {
        var allowed = await apps.bots.request(TDObject("canBotSendMessages", ["bot_user_id": request.bot])) != nil
        if !allowed, await ask(name, strings("WebApp.AddToAttachmentAllowMessages", fallback: "Allow %@ to send me messages").replacingFirst("%@", with: name), ok: strings("WebApp.Access.Allow", fallback: "Allow")) {
            allowed = await apps.bots.request(TDObject("allowBotToSendMessages", ["bot_user_id": request.bot])) != nil
        }
        send("write_access_requested", ["status": allowed ? "allowed" : "cancelled"], to: sender)
    }

    /// The bot's own storage at Telegram (CloudStorage) and other methods between the app and its bot.
    private func custom(_ data: [String: Any], _ sender: String) async {
        guard let id = data["req_id"] as? String, let method = data["method"] as? String else { return }
        let answer = await apps.bots.request(TDObject("sendWebAppCustomRequest", ["bot_user_id": request.bot, "method": method, "parameters": WebAppBridge.json(data["params"] ?? [String: Any]())]))
        if let text = answer?.string("result"), let result = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed) {
            send("custom_method_invoked", ["req_id": id, "result": result], to: sender)
        } else {
            send("custom_method_invoked", ["req_id": id, "error": "UNKNOWN_ERROR"], to: sender)
        }
    }

    /// Only fills the field; the user sends.
    private func switchInline(_ data: [String: Any]) {
        guard apps.account.store.users[request.bot]?.raw.object("type")?.bool("is_inline") == true else { return }
        let types = data["chat_types"] as? [String] ?? [], query = String((data["query"] as? String ?? "").prefix(256)), bots = apps.bots, bot = request.bot
        let target: ReplyMarkup.InlineTarget = types.isEmpty ? .current : .chosen(users: types.contains("users"), bots: types.contains("bots"), groups: types.contains("groups"), channels: types.contains("channels"))
        close()
        Task { @MainActor in await bots.switchInline(query, target, bot: bot) }
    }
}
