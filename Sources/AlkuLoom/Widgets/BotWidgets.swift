import AlkuCore
import AlkuTheme
#if BOT_WIDGETS
import CWidgetSandbox
#endif
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The page that shows one widget: it runs the sandbox's renderer and nothing of the bot's (CAlkuWeb/widgetpage.c).
public protocol BotWidgetPage: AnyObject {
    /// What the renderer said (JSON).
    var onMessage: ((String) -> Void)? { get set }
    var onPicture: ((LoomCGImage) -> Void)? { get set }
    var onFail: ((String) -> Void)? { get set }
    /// The pointer moved over it, in the window's points.
    var onPointer: ((CGPoint) -> Void)? { get set }
    func send(_ json: String)
    func setDark(_ dark: Bool)
    /// In the window's points.
    func place(_ frame: CGRect)
    /// Whether the pointer is the page's there.
    func setTouchable(_ on: Bool)
    func setVisible(_ on: Bool)
    func close()
}

/// The widgets of an account's bots: which run, what they may do and what they keep. Main thread.
public final class BotWidgets {
    let account: Account
    let strings: Strings
    private let folder: URL
    /// The colours in use.
    public var palette: () -> Palette
    /// Opens a page; nil when this computer cannot show one.
    public var makePage: ((_ renderer: String, _ dark: Bool) -> BotWidgetPage?)?
    /// Whether widgets can be shown at all (WebKitGTK is here and keeps pages apart); asked once, before the first.
    public var works: () -> Bool = { false }
    /// A message's widget has another height.
    public var onResize: ((BotWidget.Place) -> Void)?
    /// It asked for a link to be opened, after a press.
    public var onLink: ((BotWidget.Place, _ url: String, _ inTelegram: Bool) -> Void)?
    public var onCopy: ((String) -> Void)?
    /// The pointer moved over a page, which has it in place of the window.
    public var onPointer: ((CGPoint) -> Void)?
    public var log: (String) -> Void = { _ in }

    private var runs: [BotWidget.Place: BotWidgetRun] = [:]
    /// The running ones, the last seen at the end; each is a WebKit process.
    private var alive: [BotWidget.Place] = []
    static let most = 8
    /// How long an unseen one goes on.
    static var rest: TimeInterval = 30
    private lazy var working = works()

    static let bundles = Bundle.module.resourceURL?.appendingPathComponent("WidgetBundles")
    static let renderer = bundles.flatMap { try? String(contentsOf: $0.appendingPathComponent("renderer-bundle.js"), encoding: .utf8) }

    public init(account: Account, strings: Strings, palette: @escaping () -> Palette) {
        self.account = account
        self.strings = strings
        self.palette = palette
        folder = account.config.directory.appendingPathComponent("widget-storage", isDirectory: true)
    }

    /// Switched on in AlkuGram ▸ Chats, and this computer can.
    public var isOn: Bool { !AlkuGramSwitch.disableBotWidgets.isOn && Self.renderer != nil && working }

    /// Lockdown Mode: a widget in a message runs by itself, so only where mini apps are allowed; one in a profile was asked for by
    /// opening it (ChatCompactWidgetMediaItem and UserInfoState.showsBotInfo on the Mac).
    static func allows(_ place: BotWidget.Place) -> Bool {
        if case .message = place { return Lockdown.rule(.miniApps, .baseline) == .allow }
        return Lockdown.rule(.miniApps, .extended) != .never
    }

    /// Ends the ones that may not run any more: Lockdown Mode, or their chat was hidden.
    public func stopBarred() {
        let veil = account.client.veil
        for place in Array(runs.keys) {
            let chat: Int64
            switch place { case let .message(id, _): chat = id; case let .profile(bot): chat = bot }
            if !Self.allows(place) || veil.conceals(chat) { end(place) }
        }
    }

    /// The widget's run: the same as long as its script is.
    public func run(_ widget: BotWidget, incoming: Bool = true) -> BotWidgetRun? {
        guard isOn else { stop(); return nil }
        guard Self.allows(widget.place) else { end(widget.place); return nil }
        if let run = runs[widget.place], run.widget.runs(like: widget), run.incoming == incoming { run.update(widget); return run }
        end(widget.place)
        let run = BotWidgetRun(widget, incoming: incoming, owner: self)
        runs[widget.place] = run
        return run
    }

    public func run(at place: BotWidget.Place) -> BotWidgetRun? { runs[place] }
    /// The ones on the screen.
    public var visible: [BotWidgetRun] { runs.values.filter(\.isVisible) }

    /// Ends every widget (switched off, or the account closes).
    public func stop() {
        for place in Array(runs.keys) { end(place) }
    }

    private func end(_ place: BotWidget.Place) {
        runs.removeValue(forKey: place)?.stop()
        alive.removeAll { $0 == place }
    }

    func began(_ run: BotWidgetRun) {
        alive.removeAll { $0 == run.widget.place }
        alive.append(run.widget.place)
        for place in alive where alive.count > Self.most {
            guard let old = runs[place], !old.isVisible else { continue }
            old.stop()
            alive.removeAll { $0 == place }
        }
    }

    /// The pointer is nobody's until it moves again.
    public func releasePointer() { for run in runs.values { run.setTouched(at: nil) } }

    public func paletteChanged() { for run in runs.values { run.applyTheme() } }

    /// `chatwidget:` and `profilewidget:` slots.
    public func hostedLayer(_ element: Element) -> LoomHostedLayer? {
        let name = element.style.image
        guard name.hasPrefix("chatwidget:") || name.hasPrefix("profilewidget:"), let run = runs.values.first(where: { $0.widget.place.name == name }) else { return nil }
        return BotWidgetLayer(run)
    }

    /// Deleted messages take what their widgets kept with them.
    public func handle(_ update: TDObject) {
        guard update.type == "updateDeleteMessages", update.bool("is_permanent"), let chat = update.int("chat_id") else { return }
        for id in update.ints("message_ids") {
            let place = BotWidget.Place.message(chat: chat, id: id)
            end(place)
            session[place] = nil
            if FileManager.default.fileExists(atPath: file(place).path) { try? FileManager.default.removeItem(at: file(place)) }
        }
    }

    // MARK: What a widget keeps (HTMLWidgetStorage)

    private var session: [BotWidget.Place: [String: String]] = [:]
    static let longestFile = 256 * 1024
    private func file(_ place: BotWidget.Place) -> URL { folder.appendingPathComponent(place.file) }

    func storage(_ place: BotWidget.Place) -> [String: Any] {
        var local: [String: String] = [:]
        if let data = try? Data(contentsOf: file(place)), data.count <= Self.longestFile { local = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:] }
        return ["local": local, "session": session[place] ?? [:]]
    }

    func store(_ area: String, _ values: [String: String], _ place: BotWidget.Place) {
        guard area == "local" else { session[place] = values; return }
        guard !values.isEmpty else { try? FileManager.default.removeItem(at: file(place)); return }
        guard let data = try? JSONEncoder().encode(values), data.count <= Self.longestFile else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: file(place), options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(place).path)
    }
}

/// One widget: its script in the sandbox and its page, from when it is first seen until it has long been out of sight.
/// Its last picture stays.
public final class BotWidgetRun {
    public private(set) var widget: BotWidget
    let incoming: Bool
    private unowned let owner: BotWidgets
    private var sandbox: Sandbox?
    private var page: BotWidgetPage?
    public private(set) var picture: LoomCGImage?
    /// The content's height as the page last told it.
    private var measured: CGFloat?
    public private(set) var isVisible = false
    /// It asked for its public data to be looked after.
    private(set) var watches = false
    private var poll: Timer?
    private var resting: Timer?
    /// Why it stopped by itself; it is not started again until the chat is opened anew.
    public private(set) var dead: String?
    weak var layer: BotWidgetLayer?
    /// The view it is drawn in.
    public var view: LoomPlatformView? { layer?.host }
    /// Where it is in the window (set by the app).
    private var frame = CGRect.zero
    private var safeArea: [String: Any] = [:]
    private var viewport: Double = 0
    /// Its mark that a press may send something to the bot, in the widget's own coordinates.
    public var notice: CGRect?

    init(_ widget: BotWidget, incoming: Bool, owner: BotWidgets) {
        self.widget = widget
        self.incoming = incoming
        self.owner = owner
    }

    deinit { poll?.invalidate(); resting?.invalidate() }

    public var isRunning: Bool { sandbox != nil }

    /// ChatCompactWidgetContent.size.
    func size(in room: CGFloat) -> CGSize {
        var width = floor(max(room, 40))
        if widget.width > 0 { width = min(width, max(CGFloat(widget.width), BotWidget.narrowest)) }
        let height = widget.height > 0 ? CGFloat(widget.height) : measured ?? 120
        return CGSize(width: width, height: min(max(height, BotWidget.heights.lowerBound), BotWidget.heights.upperBound).rounded(.up))
    }

    func update(_ widget: BotWidget) {
        guard widget != self.widget else { return }
        self.widget = widget
        sandbox?.call { alkuwidget_data($0, Self.json(widget.data)) }
    }

    // MARK: On and off the screen

    func setVisible(_ on: Bool) {
        guard on != isVisible else { return }
        isVisible = on
        resting?.invalidate()
        if on {
            start()
            owner.began(self)
        } else {
            page?.setTouchable(false)
            let timer = Timer.after(BotWidgets.rest) { [weak self] _ in self?.stop() }
            RunLoop.main.add(timer, forMode: .common)
            resting = timer
        }
        page?.setVisible(on)
        sandbox?.call { alkuwidget_visible($0, on ? 1 : 0) }
        watch()
    }

    private func start() {
        guard sandbox == nil, dead == nil, let bundles = BotWidgets.bundles else { return }
        var options: [String: Any] = ["width": Double(frame.width > 0 ? frame.width : 320), "visible": true, "locale": BotWidget.locale(owner.strings.language),
                                      "context": widget.context(owner.account.store), "data": widget.data, "storage": owner.storage(widget.place), "theme": theme,
                                      "safeArea": safeArea, "viewportHeight": viewport]
        // A page without a script has nothing that can stop.
        let scripted = widget.html.range(of: #"<script\b|\son[a-z]+\s*="#, options: [.regularExpression, .caseInsensitive]) != nil
        options["stoppedLabel"] = scripted ? owner.strings("HTMLBubble.State.WidgetStopped", fallback: "Widget stopped") : ""
        let sandbox = Sandbox(html: widget.html, options: Self.json(options), folder: bundles.path)
        sandbox.onEvent = { [weak self, weak sandbox] name, value in
            guard let self, let sandbox, self.sandbox === sandbox else { return }
            self.handle(name, value)
        }
        self.sandbox = sandbox
        sandbox.start()
    }

    /// The picture stays; the next time it is seen the widget begins anew with what it kept.
    func stop() {
        resting?.invalidate()
        poll?.invalidate()
        poll = nil
        watches = false
        page?.close()
        page = nil
        sandbox?.end()
        sandbox = nil
        requests.removeAll()
    }

    private func die(_ reason: String) {
        guard dead == nil else { return }
        dead = reason
        owner.log("widget stopped: \(reason)")
        // The page keeps what it shows.
        poll?.invalidate()
        poll = nil
    }

    // MARK: What the sandbox says

    private func handle(_ name: String, _ value: String) {
        switch name {
        case "load":
            guard page == nil, let renderer = BotWidgets.renderer, let page = owner.makePage?(renderer, owner.palette().isDark) else { die("no page"); return }
            self.page = page
            page.onMessage = { [weak self] json in self?.sandbox?.call { alkuwidget_receive($0, json) } }
            page.onPicture = { [weak self] image in
                self?.picture = image
                self?.layer?.show(image)
            }
            page.onPointer = { [weak self] in self?.owner.onPointer?($0) }
            page.onFail = { [weak self] reason in
                guard let self else { return }
                self.page?.close()
                self.page = nil
                self.die(reason)
            }
            if frame.width > 0 { page.place(frame) }
            page.setVisible(isVisible)
        case "render": page?.send(value)
        case "scheme": page?.setDark(value == "dark")
        case "change":
            guard let change = Self.object(value) else { return }
            if let reason = change["dead"] as? String { die(reason) }
            let height = CGFloat((change["height"] as? NSNumber)?.doubleValue ?? 0)
            if height > 0, abs(height - (measured ?? 0)) > 0.5 {
                measured = height
                owner.onResize?(widget.place)
            }
        case "action":
            guard isVisible, let action = Self.object(value), let url = action["url"] as? String else { return }
            owner.onLink?(widget.place, url, action["kind"] as? String == "openTelegramLink")
        case "request":
            if let request = Self.object(value), let id = (request["id"] as? NSNumber)?.intValue, let data = request["data"] as? String { ask(id, data) }
        case "storage":
            if let commit = Self.object(value), let area = commit["area"] as? String, let values = commit["values"] as? [String: String] { owner.store(area, values, widget.place) }
        case "copy":
            if case let .message(chat, _) = widget.place, owner.account.keepsContent(chat) { return }
            owner.onCopy?(value)
        case "watch":
            watches = value == "1"
            watch()
        case "failed": die(value)
        default: break
        }
    }

    // MARK: The bot

    private var requests: Set<Int> = []

    private func respond(_ id: Int, failure: String? = nil, _ result: String? = nil) {
        guard requests.remove(id) != nil else { return }
        sandbox?.call { alkuwidget_respond($0, Int32(id), failure, result) }
    }

    /// One question to the bot. The sandbox has checked the widget's right to it; so does this.
    private func ask(_ id: Int, _ data: String) {
        requests.insert(id)
        guard widget.canQuery, owner.isOn else { respond(id, failure: "failed"); return }
        let type: [String: Any] = ["@type": "widgetQueryTypeData", "with_wallet": false], bytes = Data(data.utf8).base64EncodedString()
        let request: TDObject
        switch widget.place {
        case let .message(chat, message): request = TDObject("getWidgetQueryAnswer", ["chat_id": chat, "message_id": message, "query_type": type, "data": bytes])
        case let .profile(bot): request = TDObject("getBotProfileWidgetQueryAnswer", ["bot_user_id": bot, "query_type": type, "data": bytes])
        }
        let account = owner.account
        Task { @MainActor [weak self] in
            do {
                let answer = try await account.client.request(request)
                self?.respond(id, answer.string("data")?.nonEmpty)
            } catch let error as TDError {
                self?.respond(id, failure: error.code == 502 ? "timeout" : error.code == 429 ? "rate" : "failed")
            } catch { self?.respond(id, failure: "failed") }
        }
    }

    /// Asks for a shared widget's public data while it is seen and wants it.
    private func watch() {
        guard watches, isVisible, widget.isShared, dead == nil, sandbox != nil else { poll?.invalidate(); poll = nil; return }
        if poll == nil { askPublicData() }
    }

    private func askPublicData() {
        let request: TDObject
        switch widget.place {
        case let .message(chat, message): request = TDObject("getWidgetPublicData", ["chat_id": chat, "message_id": message])
        case let .profile(bot): request = TDObject("getBotProfileWidgetPublicData", ["bot_user_id": bot])
        }
        // Until the answer says when to ask again.
        poll?.invalidate()
        plan(60)
        let account = owner.account
        Task { @MainActor [weak self] in
            guard let answer = try? await account.client.request(request), let self, self.poll != nil else { return }
            var widget = self.widget
            widget.publicData = answer.string("data") ?? ""
            self.update(widget)
            self.plan(max(1, Double(answer.int("poll_period") ?? 60)))
        }
    }

    private func plan(_ seconds: Double) {
        poll?.invalidate()
        let timer = Timer.after(seconds) { [weak self] _ in self?.poll = nil; self?.watch() }
        RunLoop.main.add(timer, forMode: .common)
        poll = timer
    }

    // MARK: How it looks

    private var theme: [String: Any] { BotWidget.theme(owner.palette(), incoming: incoming, fontSize: Double(ChatFont.size)) }
    func applyTheme() { let json = Self.json(theme); sandbox?.call { alkuwidget_theme($0, json) } }

    /// The time stands over the widget's corner: its size, or nil (HTMLBubbleState.widgetContentSafeArea).
    func setStamp(_ size: CGSize?) {
        var area: [String: Any] = [:]
        if let size, size.width > 0 { area = ["bottom": Double(min(64, ceil(size.height + 8))), "cornerRight": Double(min(200, ceil(size.width + (widget.canQuery ? 24 : 0) + 8)))] }
        setSafeArea(area)
    }

    func setSafeArea(_ area: [String: Any]) {
        guard Self.json(area) != Self.json(safeArea) else { return }
        safeArea = area
        sandbox?.call { alkuwidget_safe_area($0, Self.json(area)) }
    }

    /// The least height of a profile's widget.
    func setViewport(_ height: Double) {
        guard height != viewport else { return }
        viewport = height
        sandbox?.call { alkuwidget_viewport($0, height) }
    }
    /// How tall a profile's widget is.
    var pageHeight: CGFloat { max(CGFloat(viewport), measured ?? 0) }

    public func place(_ frame: CGRect) {
        guard frame != self.frame, frame.width >= 1, frame.height >= 1 else { return }
        self.frame = frame
        page?.place(frame)
    }

    func resize(_ size: CGSize) { place(CGRect(origin: frame.origin, size: size)) }

    /// Whether the pointer at a point of the window (nil: nowhere) is the page's: `free` when nothing else is there. A pointer
    /// elsewhere finds the page ready, as a press may follow its first move there at once.
    public func setTouched(at point: CGPoint?, free: Bool = false) {
        guard let point, isVisible, dead == nil else { page?.setTouchable(false); return }
        page?.setTouchable(!frame.contains(point) || free && notice?.contains(CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)) != true)
    }

    /// Where its layer is.
    public func frame(in view: LoomCoreView) -> CGRect? {
        guard let layer = layer?.layer, layer.superlayer != nil, let target = view.layer else { return nil }
        return layer.convert(layer.bounds, to: target)
    }

    /// The value of a script run in the widget (tests).
    func probe(_ script: String) -> String? { sandbox?.probe(script) }

    static func json(_ value: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
    static func object(_ json: String) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] }

    /// The C++ sandbox: every call to it is on its own queue, and what it says comes to the main one.
    private final class Sandbox {
        private let queue = DispatchQueue(label: "alkugram.widget", qos: .userInitiated)
        private var widget: OpaquePointer?
        private var ended = false
        private let html: String, options: String, folder: String
        var onEvent: ((String, String) -> Void)?

        init(html: String, options: String, folder: String) {
            self.html = html
            self.options = options
            self.folder = folder
        }

        func start() {
            queue.async { [self] in
                guard !ended else { return }
                let context = Unmanaged.passRetained(self).toOpaque()
                widget = alkuwidget_new(html, options, folder, alkuwidget_callbacks(context: context, event: { context, name, value in
                    guard let context, let name, let value else { return }
                    let me = Unmanaged<Sandbox>.fromOpaque(context).takeUnretainedValue()
                    let event = String(cString: name), text = String(cString: value)
                    DispatchQueue.main.async { me.onEvent?(event, text) }
                }))
                if let widget { alkuwidget_start(widget) } else {
                    Unmanaged<Sandbox>.fromOpaque(context).release()
                    DispatchQueue.main.async { self.onEvent?("failed", "the sandbox did not start") }
                }
            }
        }

        func call(_ body: @escaping (OpaquePointer) -> Void) { queue.async { [self] in if let widget { body(widget) } } }

        func probe(_ script: String) -> String? {
            queue.sync {
                guard let widget, let text = alkuwidget_probe(widget, script) else { return nil }
                defer { free(text) }
                return String(cString: text)
            }
        }

        func end() {
            onEvent = nil
            queue.async { [self] in
                ended = true
                guard let widget else { return }
                self.widget = nil
                alkuwidget_free(widget)
                Unmanaged.passUnretained(self).release()
            }
        }
    }
}

/// The slot of a widget in a document: its last picture, and whether it is on the screen.
final class BotWidgetLayer: LoomHostedLayer {
    let layer = LoomCALayer()
    private let run: BotWidgetRun
    private(set) weak var host: LoomPlatformView?

    init(_ run: BotWidgetRun) {
        self.run = run
        layer.contentsGravity = .resize
        layer.contents = run.picture
        run.layer = self
    }

    func hosted(in view: LoomPlatformView?) { host = view }
    var playsMedia: Bool { true }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        layer.contentsScale = scale
        // Its size is known before the app has placed it.
        run.resize(size)
    }

    func setPlayable(_ playable: Bool) {
        // A row that is drawn anew has a new layer before the old one goes.
        guard run.layer === self else { return }
        run.setVisible(playable)
    }

    func show(_ image: LoomCGImage) {
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        layer.contents = image
        LoomCATransaction.commit()
        LoomTransaction.flush()
    }
}
