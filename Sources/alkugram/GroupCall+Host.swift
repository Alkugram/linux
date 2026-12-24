import AlkuCalls
import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import LoomUILinux
import TDClient

/// Video chats and live streams: opening them from the header bar, the menus, the profile, messages and links, and the
/// window of the one that is on (the Mac's calls.groupcall.loom in GroupCallScreenUI, always dark).
///
/// Everything starts with a click: `open(chat)` joins, muted, and `start(chat)` asks how to start one.
///   --group-demo <state>  (--demo only) shows a state with a scripted server and no media; the shot is of the window:
///     connecting, muted, active, speakers, locked, hand, video, pinned, screen, messages, admin, stream, waiting,
///     scheduled, scheduled-admin, new, settings, menu, menu-admin, invite, leave, joinas, link
///   --group-size <width>x<height>  its size
struct GroupCallParts {
    var environment: AppEnvironment
    var theme: AppTheme
    var context: LoomUIContext
    var menuDocument: Document
    var calls: CallController
    /// Opens the user's private call, when one is on.
    var cameras: CallEngine?
    var silent: Bool
}

/// The window's content: the document, and modals over it.
final class GroupCallRoot: LoomCoreView {
    let content: LoomView
    let modals: ModalHostView
    var onSize: ((CGSize) -> Void)?

    init(content: LoomView, modals: ModalHostView) {
        self.content = content
        self.modals = modals
        super.init(frame: .zero)
        addSubview(content)
        addSubview(modals)
    }
    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        ResizePass.run(in: self, window: true) {
            content.frame = CGRect(origin: .zero, size: newSize)
            modals.frame = content.frame
            onSize?(newSize)
        }
    }
}

final class GroupCallUI {
    let controller: GroupCallController
    let screen: GroupCallScreenLibrary
    private(set) var window: CallWindow?
    private(set) var root: GroupCallRoot?
    /// The modals of the call's window.
    private(set) var modals: ModalHost!
    private let ui = SettingsUILibrary()
    private(set) var pickers: PeerPicker!
    private(set) var menus: NativeMenus?
    let menu = MenuOverlay()

    let app: AppContext
    let parts: GroupCallParts
    private let theme: AppTheme
    let strings: Strings
    let send: (TDObject, @escaping (TDObject) -> Void) -> Void
    private let dates: DateSelector
    private var player: SoundPlayer?
    private var stream: GroupStream?
    private var levels: [Int64: Float] = [:]
    private var levelEmitters: [UUID: (Value) -> Void] = [:]
    private var settingsEmitters: [UUID: (Value) -> Void] = [:]
    /// Who the user may join as; nil until TDLib answered.
    private var speakers: [Int64]?
    private var credentials: (url: String, key: String)?
    private var credentialRevision = 0
    private var wasSounding = false
    private var opening = 0
    private var isWide = false
    private(set) var talk: PushToTalk!
    var initialSize: CGSize?

    init(app: AppContext, parts: GroupCallParts, controller: GroupCallController, send: @escaping (TDObject, @escaping (TDObject) -> Void) -> Void) {
        self.app = app
        self.parts = parts
        self.controller = controller
        self.send = send
        strings = app.strings
        dates = DateSelector(strings: app.strings)
        theme = AppTheme(palette: Palette.builtIn("nightAccent") ?? app.palette, scale: parts.theme.scale)
        theme.avatars = parts.theme.avatars
        screen = GroupCallScreenLibrary(account: app.account, controller: controller, avatars: app.avatars, strings: app.strings, icons: theme.icons, scale: theme.scale)
        modals = ModalHost(strings: strings) { [unowned self] name, libraries in try self.view(name, libraries) }
        pickers = PeerPicker(account: app.account, avatars: app.avatars, pane: app.pane, strings: strings, modals: modals)
        modals.onMenu = { [unowned self] items, pick in self.showMenu(items) { if let index = Int($0) { pick(index) } } }
        talk = PushToTalk(controller: controller, settings: .shared, strings: strings, callTitle: strings("Chat.GroupCall.Title"))
        talk.isWriting = { [unowned self] in root?.content.focusedFieldId != nil || modals.top?.view.focusedFieldId != nil }
        talk.onChange = { [unowned self] in emitSettings() }
        connect()
    }

    private func connect() {
        controller.onChange = { [weak self] in self?.update($0) }
        controller.onLevels = { [weak self] levels in
            guard let self else { return }
            self.levels = levels
            self.screen.setLevels(levels)
            self.emitLevel()
        }
        controller.onSound = { [weak self] in self?.play($0) }
        controller.onProblem = { [weak self] in self?.tell($0) }
        controller.onReplace = { [weak self] current, next, proceed in
            guard let self else { return }
            self.app.window.show()
            self.app.modals.openAlert(title: self.strings("Call.Confirm.Discard.Voice.Header"),
                                      text: self.strings("Call.Confirm.Discard.Voice.ToVoice.Text").replacingOccurrences(of: "%1$@", with: self.screen.name(current))
                                          .replacingOccurrences(of: "%2$@", with: self.screen.name(next)),
                                      buttons: self.yesNo(self.strings("Modal.Yes", fallback: "Yes"))) { button, _ in if button == "ok" { proceed() } }
        }
        controller.onStream = { [weak self] id in self?.watch(id) }
        screen.onFrame = { LoomTransaction.flush() }
        screen.onPeerMenu = { [weak self] in self?.openPeerMenu($0) }
        screen.onInvite = { [weak self] in self?.invite() }
        screen.onShareLink = { [weak self] in
            guard let self, let info = self.controller.state?.info else { return }
            guard !info.link.isEmpty else { return self.modals.toast(self.strings("Error.AnError", fallback: "An error occurred. Please try again later.")) }
            self.openLinkModal(info.link, id: info.id, owned: info.isOwned, shareMode: true)
        }
        screen.onSettings = { [weak self] in self?.openSettings() }
        screen.onFullScreen = { [weak self] in self?.toggleFullScreen() }
        screen.onConfirm = { [weak self] title, text, ok, option, done in
            guard let self else { done(nil); return }
            self.modals.openAlert(title: title, text: text, options: option.map { [(text: $0, on: false)] } ?? [], buttons: self.yesNo(ok)) { button, options in
                done(button == "ok" ? options.first ?? false : nil)
            }
        }
        // One conversation at a time: a private call and a video chat ask before they take each other's place.
        parts.calls.onOtherCall = { [weak self] user, proceed in
            guard let self, let current = self.controller.state, current.end == nil else { return false }
            self.app.window.show()
            self.app.modals.openAlert(title: self.strings("Call.Confirm.Discard.Voice.Header"),
                                      text: self.strings("Call.Confirm.Discard.Voice.ToCall.Text").replacingOccurrences(of: "%1$@", with: self.screen.name(current.chatId))
                                          .replacingOccurrences(of: "%2$@", with: self.screen.name(user)),
                                      buttons: self.yesNo(self.strings("Modal.Yes", fallback: "Yes"))) { button, _ in
                if button == "ok" { self.controller.leave(); proceed() }
            }
            return true
        }
        parts.calls.onAccept = { [weak self] in if self?.controller.state != nil { self?.controller.leave() } }
    }

    private func yesNo(_ ok: String) -> [ModalHost.Button] {
        [.init("ok", ok, .accent), .init("cancel", strings("Modal.Cancel", fallback: "Cancel"))]
    }

    // MARK: Opening

    func callId(_ chat: Int64) -> Int64 { app.account.store.videoChats[chat]?.int("group_call_id") ?? 0 }

    /// Joins a chat's video chat, or shows it when the user is in it. Asks as whom, when there is a choice not made yet.
    func open(_ chat: Int64, inviteHash: String = "") {
        let id = callId(chat)
        guard id != 0 else { start(chat); return }
        if controller.state?.info.id == id, controller.state?.end == nil { window?.show(); return }
        guard controller.isAllowed else { print("alkugram: video chats open in demo mode only for shots"); return }
        controller.setOwnId(app.account.store.myId ?? 0)
        opening += 1
        let current = opening
        let join = { [weak self] (peer: Int64?) in
            guard let self, self.opening == current else { return }
            self.free(chat) { self.controller.join(chatId: chat, groupCallId: id, joinAs: peer, inviteHash: inviteHash) }
        }
        if let chosen = app.account.store.videoChats[chat]?.object("default_participant_id") { join(GroupParticipant.peer(chosen)); return }
        loadSpeakers(chat) { [weak self] list in
            guard let self, self.opening == current else { return }
            if list.count > 1 { self.chooseSpeaker(chat, list) { join($0) } } else { join(nil) }
        }
    }

    /// Runs `body` once no private call is in the way.
    func free(_ chat: Int64, _ body: @escaping () -> Void) {
        guard let call = parts.calls.state, call.end == nil else { body(); return }
        app.window.show()
        app.modals.openAlert(title: strings("Call.Confirm.Discard.Call.Header"),
                             text: strings("Call.Confirm.Discard.Call.ToVoice.Text").replacingOccurrences(of: "%1$@", with: screen.name(call.userId))
                                 .replacingOccurrences(of: "%2$@", with: screen.name(chat)),
                             buttons: yesNo(strings("Modal.Yes", fallback: "Yes"))) { [weak self] button, _ in
            guard button == "ok" else { return }
            self?.parts.calls.hangUp()
            body()
        }
    }

    private func loadSpeakers(_ chat: Int64, _ done: @escaping ([Int64]) -> Void) {
        send(TDObject("getVideoChatAvailableParticipants", ["chat_id": chat])) { answer in
            done(answer.objects("senders").map { GroupParticipant.peer($0) }.filter { $0 != 0 })
        }
    }

    private func isChannel(_ chat: Int64) -> Bool { app.account.store.chats[chat]?.raw.object("type")?.bool("is_channel") == true }

    private func isCreator(_ chat: Int64) -> Bool {
        guard let type = app.account.store.chats[chat]?.raw.object("type") else { return false }
        if let id = type.int("supergroup_id") { return app.account.store.supergroups[id]?.object("status")?.type == "chatMemberStatusCreator" }
        if let id = type.int("basic_group_id") { return app.account.store.basicGroups[id]?.object("status")?.type == "chatMemberStatusCreator" }
        return false
    }

    /// The Mac's createVoiceChat: as whom, now or later, or with another program (RTMP).
    func start(_ chat: Int64) {
        guard controller.isAllowed else { print("alkugram: video chats start in demo mode only for shots"); return }
        controller.setOwnId(app.account.store.myId ?? 0)
        guard controller.engine != nil else { controller.create(chatId: chat); return } // says why not
        loadSpeakers(chat) { [weak self] list in
            guard let self else { return }
            let creator = self.isCreator(chat)
            let modal = self.openSpeakers(chat, list, schedules: true, cancel: creator ? self.strings("DisplayMeAs.StartWith") : nil) { peer, date in
                self.free(chat) { self.controller.create(chatId: chat, start: date, joinAs: peer) }
            }
            modal?.title = self.strings("DisplayMeAs.New.Title")
        }
    }

    private func chooseSpeaker(_ chat: Int64, _ list: [Int64], _ done: @escaping (Int64) -> Void) {
        openSpeakers(chat, list, schedules: false, cancel: nil) { peer, _ in done(peer) }
    }

    @discardableResult
    private func openSpeakers(_ chat: Int64, _ list: [Int64], schedules: Bool, cancel: String?, done: @escaping (Int64, Date?) -> Void) -> Modal? {
        let own = app.account.store.myId ?? 0, account = app.account, app = app
        let user = account.store.users[own]
        let others = list.filter { $0 != own }
        let type = account.store.chats[chat]?.raw.object("type")
        let data: [String: Value] = [
            "ready": .bool(true), "isGroup": .bool(type?.type == "chatTypeBasicGroup"),
            "isSupergroup": .bool(type?.type == "chatTypeSupergroup" && !isChannel(chat)),
            "account": list.isEmpty || list.contains(own) ? .record([
                "id": .string(String(own)), "avatar": .string(screen.avatar(own, size: 36)),
                "user": .record(["firstName": .string(user?.firstName ?? ""), "lastName": user?.raw.string("last_name").map { $0.isEmpty ? .null : .string($0) } ?? .null, "anonymous": .bool(false)]),
            ]) : .null,
            "peers": .list(others.map { id in
                .record(["id": .string(String(id)), "avatar": .string(screen.avatar(id, size: 36)), "title": .string(screen.name(id)), "isChannel": .bool(isChannel(id)),
                         "isGroup": .bool(!isChannel(id)), "isSupergroup": .bool(false), "subscribers": subscribers(id).map { .int($0) } ?? .null])
            }),
        ]
        let first = list.isEmpty || list.contains(own) ? own : list[0]
        return app.modals.open("calls.displayas", cancel: cancel, state: [
            "canBeScheduled": .bool(schedules), "selected": .string(String(first)), "scheduleDate": .int(Int(Date().timeIntervalSince1970) / 60 * 60 + 7200),
        ], libraries: ["calls", "dateSelector", "account", "navigate", "time"], implement: { [dates] libraries in
            libraries.implementSource("calls.displayAs") { _, _, emit in emit(.record(data)); return {} }
            libraries.implementAction("calls.startRTMP") { [weak self] args, call in
                let event = args.first?.text ?? "", date = args.count > 1 ? args[1].asDouble.map { Date(timeIntervalSince1970: $0) } : nil
                self?.startStream(chat, date) { call.send(event, [.bool($0)]) }
                call.reply()
            }
            dates.installSchedule(into: libraries, online: false, premium: false) { day, picked in
                app.modals.open("calendar.picker", state: dates.calendarState(for: day, scale: Double(app.modals.view.window?.backingScaleFactor ?? 2)), libraries: ["calendarPicker"],
                                implement: { dates.installMonths(into: $0) }) { value in
                    if let seconds = value?.asDouble { picked(Date(timeIntervalSince1970: seconds)); LoomTransaction.flush() }
                }
            }
        }) { value in
            guard case let .record(result)? = value, let peer = result["peerId"].flatMap({ Int64($0.text) }) else { return }
            done(peer, result["scheduleDate"]?.asDouble.map { Date(timeIntervalSince1970: $0) })
        }
    }

    private func subscribers(_ chat: Int64) -> Int? {
        guard let id = app.account.store.chats[chat]?.raw.object("type")?.int("supergroup_id") else { return nil }
        return app.account.store.supergroups[id]?.int("member_count").map { Int($0) }
    }

    /// "Stream With…": the address and key for another program, then the live stream starts. `done(true)`: started.
    private func startStream(_ chat: Int64, _ date: Date?, done: @escaping (Bool) -> Void) {
        var values: (url: String, key: String)?
        app.modals.open("calls.rtmpstart", state: ["peerId": .string(String(chat))], libraries: ["rtmp"], implement: { [send, app] libraries in
            libraries.implementSource("rtmp.credentials") { _, _, emit in
                send(TDObject("getVideoChatRtmpUrl", ["chat_id": chat])) { answer in
                    if let url = answer.string("url"), let key = answer.string("stream_key") {
                        values = (url, key)
                        emit(.record(["reference": .int(1), "keyLength": .int(key.count)]))
                    } else { emit(.record(["failed": .bool(true)])) }
                    LoomTransaction.flush()
                }
                return {}
            }
            libraries.implement("rtmp.credential") { args in .string((args.last?.text == "server-url" ? values?.url : values?.key) ?? "") }
            libraries.implementAction("rtmp.copyCredential") { args, call in app.actions.copy(args.first?.text ?? ""); call.reply() }
        }) { [weak self] value in
            done(value != nil)
            guard value != nil, let self else { return }
            self.free(chat) { self.controller.create(chatId: chat, start: date, stream: true) }
        }
    }

    /// A t.me/…?videochat link: shows what it is; the button joins.
    func openLink(_ chat: Int64, inviteHash: String) {
        let id = callId(chat)
        guard id != 0 else { app.modals.toast(strings("VoiceChat.Chat.Ended")); return }
        send(TDObject("getGroupCall", ["group_call_id": id])) { [weak self] call in
            guard let self, call.type == "groupCall" else { return }
            let title = call.string("title") ?? ""
            self.parts.theme.generated["joinVoiceChat"] = { [weak self] _ in
                guard let self else { return nil }
                return self.parts.theme.avatars?(self.screen.avatar(chat, size: 70))
            }
            self.app.modals.open("calls.joinvoicechat", state: [
                "callTitle": title.isEmpty ? .null : .string(title), "peer": .record(["title": .string(self.screen.name(chat))]),
                "participants": .int(Int(call.int("participant_count") ?? 0)),
            ]) { value in if value != nil { self.open(chat, inviteHash: inviteHash) } }
        }
    }

    // MARK: The window

    private func update(_ state: GroupCallState?) {
        let sounding = state != nil && state?.end == nil && state?.phase != .scheduled
        if sounding, !wasSounding { app.silence() }
        wasSounding = sounding
        // Once the window is there.
        DispatchQueue.main.async { [weak self] in self?.talk.update() }
        guard let state else { close(); return }
        if state.end != nil {
            // Said once, then the window goes.
            let end = state.end
            DispatchQueue.main.async { [weak self] in
                guard let self, self.controller.state?.end != nil else { return }
                self.controller.close()
                switch end {
                case .finished?: self.app.modals.toast(self.strings("VoiceChat.Chat.Ended"))
                case let .failed(message)? where !message.isEmpty: self.tell(.refused(message))
                default: break
                }
            }
            return
        }
        screen.update(state)
        if window == nil { openWindow() }
        if state.info.isStream, !isWide {
            // Known once TDLib has told about the call: a stream's window is as wide as its picture.
            isWide = true
            window?.contentMinSize = CGSize(width: 380, height: 380)
            if initialSize == nil { window?.setContentSize(CGSize(width: 700, height: 460)) }
        }
        emitSettings()
        LoomTransaction.flush()
    }

    private func close() {
        stream?.stop()
        stream = nil
        screen.update(nil)
        modals.closeAll()
        menu.close()
        menus = nil
        window?.close()
        window = nil
        root = nil
        speakers = nil
        credentials = nil
        isWide = false
        levels = [:]
        LoomTransaction.flush()
    }

    private var loomTheme: LoomTheme {
        var loom = theme.loomTheme
        let palette = theme.palette
        func color(_ name: String, _ alpha: Double = 1) -> LoomCGColor {
            let c = palette[name]
            return LoomCGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a * alpha)
        }
        for (name, value) in ["surface": color("grayBackground"), "card": color("background"), "background": color("listBackground"), "backdropTint": color("listBackground"),
                              "separator": color("border"), "secondary": color("grayText"), "accent": color("accent"), "link": color("accent"), "green": color("greenUI"),
                              "red": color("redUI"), "recording": color("redUI"), "decline": color("redUI", 0.3), "listGray": color("grayText"), "track": color("grayText"),
                              "highlight": color("listBackground", 0.25), "purple": LoomTheme.rgb(0x3252EF), "pink": LoomTheme.rgb(0xEF436C)] { loom.colors[name] = value }
        let images = loom.images
        loom.images = { [weak screen] name in
            ["gc.speakRim", "icon.callLevelOn", "icon.callLevelOff"].contains(name) ? screen?.image(name) : images?(name)
        }
        return loom
    }

    private func view(_ name: String, _ libraries: LoomLibraries) throws -> LoomView {
        let document = try Screens.compile(name, libraries: libraries)
        var native = parts.context
        native.libraries = libraries
        let view = LoomView(document: document, theme: loomTheme, environment: parts.environment, frame: .zero, native: native, trust: .app)
        view.install(libraries: libraries)
        if let background = document.meta["background"]?.asString { view.backgroundToken = background }
        return view
    }

    private func openWindow() {
        let libraries = Screens.declarations(GroupCallScreenLibrary.names)
        let size = initialSize ?? CGSize(width: 380, height: 600)
        screen.size = size
        screen.install(into: libraries)
        // Why a button does nothing now ("muted by an admin", "the limit of videos") is said in a notice or an alert.
        ui.install(into: libraries)
        modals.connect(ui)
        let view: LoomView
        do { view = try self.view("calls.groupcall", libraries) } catch {
            FileHandle.standardError.write(Data("alkugram: calls.groupcall.loom: \(error)\n".utf8))
            return
        }
        screen.onMessageField = { [weak view] in
            // The field is there once the document has been drawn with it.
            func focus(_ tries: Int) {
                guard let view, !view.focusField(id: "message-input"), tries > 0 else { LoomTransaction.flush(); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focus(tries - 1) }
            }
            DispatchQueue.main.async { focus(10) }
        }
        view.hostedLayers = { [weak screen] in screen?.hostedLayer($0) }
        view.backgroundToken = "background"
        let root = GroupCallRoot(content: view, modals: modals.view)
        root.onSize = { [weak self] in self?.screen.size = $0 }
        let window = CallWindow(title: strings("Chat.GroupCall.Title"), size: size)
        window.contentMinSize = CGSize(width: 380, height: 600)
        window.contentView = root
        // Closing the window leaves, as the red button does; managers are asked whether it ends for all.
        window.onCloseRequest = { [weak self] in self?.askToLeave() }
        window.onPointerInside = { [weak self] in self?.screen.pointerInside = $0 }
        window.onKey = { [weak self] event in
            guard let self else { return false }
            if self.menu.takesEscape(Int(event.keyCode)) { return true }
            if let used = self.modals.key(Int(event.keyCode)) { return used }
            return event.keyCode == 53 && self.screen.escape()
        }
        FullScreen.others.insert(strings("Chat.GroupCall.Title"))
        self.window = window
        self.root = root
        let menus = NativeMenus(window: window, view: root, style: { LoomMenuPresenter.Style(backdrop: .blur, dark: true, fill: LoomTheme.rgb(0x2B2B2B, 0.96)) }) { [parts, theme] in
            let view = LoomView(document: parts.menuDocument, theme: theme.loomTheme, environment: parts.environment, frame: .zero, native: parts.context, trust: .app)
            view.backgroundToken = "clear"
            return view
        }
        if let drawn = try? self.view("alkugram.app.menu", Screens.declarations([])) { drawMenus(menu, menus, over: root, theme.palette, view: drawn) }
        self.menus = menus
        window.show()
    }

    private func askToLeave() {
        guard let state = controller.state else { return }
        guard state.info.canManage, state.phase == .connected else { controller.leave(); return }
        modals.openAlert(title: strings("VoiceChat.End.Title"), text: strings("VoiceChat.End.Text"), options: [(text: strings("VoiceChat.End.Third"), on: false)],
                         buttons: yesNo(strings("VoiceChat.End.OK"))) { [weak self] button, options in
            if button == "ok" { self?.controller.leave(endForAll: options.first ?? false) }
        }
    }

    private func toggleFullScreen() {
        guard window != nil else { return }
        screen.isWindowFullScreen.toggle()
        FullScreen.set(screen.isWindowFullScreen, titled: strings("Chat.GroupCall.Title"))
    }

    private func showMenu(_ items: [MenuItem], pick: @escaping (String) -> Void) {
        guard let window else { return }
        menu.open(items, at: menuPoint ?? window.clicked ?? window.mouseLocationOutsideOfEventStream, in: window.contentSize,
                  title: { [strings] in $0.key.isEmpty ? $0.fallback : strings($0.key, fallback: $0.fallback) }, pick: pick)
        LoomTransaction.flush()
    }
    /// Where a shot's menu opens, as no pointer is over the window.
    var menuPoint: CGPoint?

    // MARK: Sounds and problems

    private func play(_ sound: GroupCallController.Sound) {
        guard !parts.silent else { return }
        let name: String
        switch sound {
        case .joined: name = "call_up"
        case .left: name = "call_down"
        case .unmuted: name = "voip_group_unmuted"
        case .reconnecting: name = "reconnecting"
        case .recording: name = "voip_group_recording_started"
        }
        guard let url = GroupCallScreenLibrary.sound(name), let player = SoundPlayer(path: url.path) else { return }
        self.player = player
        player.play()
    }

    func tell(_ problem: GroupCallController.Problem) {
        let text: String
        switch problem {
        case let .noEngine(reason):
            FileHandle.standardError.write(Data("alkugram: video chats: \(reason)\n".utf8))
            text = strings("AlkuGram.VideoChat.NoEngine", fallback: "Video chats need the call library, which is not installed.")
        case .noCamera: text = strings("AlkuGram.VideoChat.NoCamera", fallback: "The camera is not available.")
        case let .refused(message): text = Self.explain(message, strings)
        }
        if window != nil { modals.toast(text) } else { app.window.show(); app.modals.info(text: text) }
        LoomTransaction.flush()
    }

    static func explain(_ message: String, _ strings: Strings) -> String {
        if message.contains("ANONYMOUS_FORBIDDEN") || message.contains("ANONYMOUS_CALLS_DISABLED") { return strings("VoiceChat.AnonymousDisabledAlertText") }
        if message.contains("PARTICIPANTS_TOO_MUCH") { return strings("VoiceChat.Join.Error.TooMany") }
        if message.contains("GROUPCALL_FORBIDDEN") || message.contains("GROUPCALL_INVALID") || message.contains("GROUPCALL_ALREADY_DISCARDED") { return strings("VoiceChat.Chat.Ended") }
        return message.isEmpty ? strings("UnknownError", fallback: "An error occurred.") : message
    }

    // MARK: A live stream

    private func watch(_ id: Int64?) {
        stream?.stop()
        stream = nil
        screen.setStream(nil)
        guard let id else { return }
        let stream = GroupStream(groupCallId: id, output: controller.outputDevice, silent: parts.silent, send: send)
        self.stream = stream
        stream.onStart = { [weak self, weak stream] in if let stream, self?.stream === stream { self?.screen.setStream(stream.frames) } }
        stream.onStop = { [weak self, weak stream] in if let stream, self?.stream === stream { self?.screen.setStream(nil) } }
        stream.start()
    }

    // MARK: Someone's menu

    func openPeerMenu(_ id: Int64) {
        guard let state = controller.state, let person = state.participants.first(where: { $0.peerId == id }) else { return }
        let items = Self.menu(person, manages: state.info.canManage, removes: state.info.isOwned, pinned: { screen.isPinned($0) })
        if items.contains(where: { $0.id == "volume" }) {
            menus?.fields = ["volume": ["kind": .string("slider"), "value": .double(person.isMutedForMe ? 0 : Double(person.volume) / 10000), "min": .double(0), "max": .double(2)]]
            var last: Double?, sent: DispatchWorkItem?
            menus?.onSlide = { [weak self] value in
                guard let self else { return }
                last = value
                self.menus?.update("volume", ["value": .double(value)])
                self.screen.movingVolume = (id, value)
                self.controller.setVolume(id, value, final: false)
                // The server hears of it once the slider rests.
                sent?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    self?.screen.movingVolume = nil
                    if let last { self?.controller.setVolume(id, last, final: true) }
                }
                sent = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
                LoomTransaction.flush()
            }
        }
        showMenu(items) { [weak self] in self?.pick($0, person) }
    }

    /// The Mac's order: profile | volume, hand, pinning, muting | removing.
    static func menu(_ p: GroupParticipant, manages: Bool, removes: Bool = false, pinned: (String) -> Bool) -> [MenuItem] {
        var groups: [[MenuItem]] = [[MenuItem("profile", "VoiceChat.OpenProfile", "Open Profile", icon: "menu_open_profile")], [], []]
        if !p.isSelf, !p.isMuted || p.canUnmuteSelf { groups[1].append(MenuItem("volume", "", "", kind: .info)) }
        if p.isSelf, p.handRaised { groups[1].append(MenuItem("hand", "VoiceChat.DownHand", "Cancel request to speak", icon: "menu_unblock")) }
        if let camera = p.camera?.endpoint {
            groups[1].append(pinned(camera) ? MenuItem("unpin", "VoiceChat.UnpinVideo", "Unpin Video", icon: "menu_unpin")
                : MenuItem("pin:" + camera, "VoiceChat.PinVideo", "Pin Video", icon: "menu_pin"))
        }
        if let shared = p.screen?.endpoint, !p.isSelf {
            groups[1].append(pinned(shared) ? MenuItem("unpin", "VoiceChat.UnpinScreencast", "Unpin Screencast", icon: "menu_sharescreen_slash")
                : MenuItem("pin:" + shared, "VoiceChat.PinScreencast", "Pin Screencast", icon: "menu_sharescreen"))
        }
        if !p.isSelf {
            if p.canUnmuteForMe { groups[1].append(MenuItem("unmute", "VoiceChat.UnmuteForMe", "Unmute For Me", icon: "menu_speaker")) }
            else if p.canMuteForMe { groups[1].append(MenuItem("mute", "VoiceChat.MuteForMe", "Mute For Me", icon: "menu_mute")) }
            if p.canUnmuteForAll { groups[1].append(MenuItem("unmute", "VoiceChat.UnmutePeer", "Allow To Speak", icon: "menu_voice")) }
            else if p.canMuteForAll { groups[1].append(MenuItem("mute", "VoiceChat.MutePeer", "Mute", icon: "menu_mute")) }
            // TDLib says with these whether the user stands over them; admins can't be muted for all.
            if removes || manages && p.peerId > 0 && (p.canMuteForAll || p.canUnmuteForAll) {
                groups[2].append(MenuItem("remove", "VoiceChat.RemovePeer", "Remove", destructive: true, icon: "menu_delete"))
            }
        }
        return Array(groups.filter { !$0.isEmpty }.joined(separator: [.separator]))
    }

    private func pick(_ action: String, _ person: GroupParticipant) {
        let id = person.peerId
        switch action {
        case "profile":
            app.window.show()
            if screen.isWindowFullScreen { toggleFullScreen() }
            app.openProfile(id)
        case "hand": controller.setHand(false)
        case "unpin": screen.pin(nil)
        case "mute": controller.setMuted(id, true)
        case "unmute": controller.setMuted(id, false)
        case "remove":
            if controller.state?.isConference == true {
                modals.openAlert(text: strings("VoiceChat.RemovePeer.Confirm").replacingOccurrences(of: "%1$@", with: screen.name(id)), buttons: [
                    .init("ok", strings("VoiceChat.RemovePeer.Confirm.OK"), .red), .init("cancel", strings("VoiceChat.RemovePeer.Confirm.Cancel")),
                ]) { [weak self] button, _ in if button == "ok" { self?.controller.ban(id) } }
                return
            }
            guard let chat = controller.state?.chatId else { return }
            let text = strings(isChannel(chat) ? "VoiceChat.RemovePeer.Confirm.Channel" : "VoiceChat.RemovePeer.Confirm").replacingOccurrences(of: "%1$@", with: screen.name(id))
            modals.openAlert(text: text, buttons: [.init("ok", strings("VoiceChat.RemovePeer.Confirm.OK"), .red), .init("cancel", strings("VoiceChat.RemovePeer.Confirm.Cancel"))]) { [weak self] button, _ in
                guard button == "ok", let self else { return }
                self.send(TDObject("banChatMember", ["chat_id": chat, "member_id": GroupParticipant.sender(id), "banned_until_date": 0, "revoke_messages": false])) { answer in
                    if answer.type == "error" { self.tell(.refused(answer.string("message") ?? "")) }
                }
            }
        default: if action.hasPrefix("pin:") { screen.pin(String(action.dropFirst(4))) }
        }
        LoomTransaction.flush()
    }

    // MARK: Inviting

    func invite() {
        guard let state = controller.state else { return }
        if state.isConference { inviteToConference(state); return }
        let chat = state.chatId, here = Set(state.participants.map(\.peerId))
        let isPublic = app.account.store.chats[chat]?.raw.object("type")?.int("supergroup_id").flatMap { app.account.store.supergroups[$0]?.object("usernames")?["active_usernames"] as? [Any] }?.isEmpty == false
        // Who manages the call picks between a link to listen and one to speak.
        func copy(_ speaker: Bool) {
            controller.link(speaker: speaker) { [weak self] url in
                guard let self, let url else { return }
                self.app.actions.copy(url)
                self.modals.toast(self.strings("Share.Link.Copied"))
                LoomTransaction.flush()
            }
        }
        var actions: [PeerPickerRequest.Action] = []
        if isPublic || state.info.canManage {
            actions = state.info.canManage && state.info.mutesNew
                ? [.init(title: strings("VoiceChat.Invite.CopySpeakersLink"), icon: "icon.fastCopyLink") { copy(true) },
                   .init(title: strings("VoiceChat.Invite.CopyListenersLink"), icon: "icon.fastCopyLink") { copy(false) }]
                : [.init(title: strings("VoiceChat.Invite.CopyInviteLink"), icon: "icon.fastCopyLink") { copy(false) }]
        }
        if isChannel(chat) {
            var request = PeerPickerRequest(title: strings("VoiceChat.Invite.Channels.Title"), ok: strings("VoiceChat.Invite.Invite"), limit: 0)
            request.canPost = true
            request.excluded = [chat]
            request.actions = actions
            pickers.open(request) { [weak self] peers in if let peers, !peers.isEmpty { self?.sendLink(to: peers) } }
            return
        }
        var request = PeerPickerRequest(title: strings("VoiceChat.Invite.Title"), source: .members(of: chat), kinds: .users, limit: 0)
        request.excluded = here.union([app.account.store.myId ?? 0])
        request.actions = actions
        pickers.open(request) { [weak self] peers in
            guard let self, let peers, !peers.isEmpty else { return }
            self.controller.invite(peers) { answer in
                guard answer.type != "error" else { return }
                self.modals.toast(self.strings("AlkuGram.VideoChat.Invited", fallback: "Invitations sent."))
                LoomTransaction.flush()
            }
        }
    }

    /// Asked first: this writes to other chats.
    private func sendLink(to peers: [Int64]) {
        modals.openAlert(title: strings("VoiceChat.Invite.Confirm.Header"), text: strings("VoiceChat.Invite.Confirm.Text"), buttons: yesNo(strings("VoiceChat.Invite.Confirm.OK"))) { [weak self] button, _ in
            guard button == "ok", let self else { return }
            self.controller.link(speaker: false) { url in
                guard let url else { return }
                Task { @MainActor in
                    for peer in peers {
                        guard let chat = await self.pickers.chat(for: peer) else { continue }
                        self.send(TDObject("sendMessage", ["chat_id": chat, "input_message_content": [
                            "@type": "inputMessageText", "text": ["@type": "formattedText", "text": url, "entities": []] as [String: Any], "clear_draft": false] as [String: Any]])) { _ in }
                    }
                    self.modals.toast(self.strings("AlkuGram.VideoChat.Invited", fallback: "Invitations sent."))
                }
            }
        }
    }

    // MARK: Settings

    func openSettings() {
        guard let state = controller.state else { return }
        let chat = state.chatId
        if speakers == nil, !state.isConference {
            loadSpeakers(chat) { [weak self] in
                self?.speakers = $0
                self?.emitSettings()
            }
        }
        if state.info.isStream, isCreator(chat), credentials == nil { loadCredentials(replace: false) }
        modals.open("calls.groupsettings", button: strings("Navigation.Done", fallback: "Done"), libraries: ["calls", "groupcall", "time"], implement: { [weak self] in self?.implementSettings($0) }) { _ in }
        modals.top?.view.handle("presented")
    }

    private func loadCredentials(replace: Bool) {
        guard let chat = controller.state?.chatId else { return }
        send(TDObject(replace ? "replaceVideoChatRtmpUrl" : "getVideoChatRtmpUrl", ["chat_id": chat])) { [weak self] answer in
            guard let self else { return }
            guard let url = answer.string("url"), let key = answer.string("stream_key") else {
                if replace { self.tell(.refused(answer.string("message") ?? "")) }
                return
            }
            self.credentials = (url, key)
            self.credentialRevision += 1
            self.emitSettings()
        }
    }

    private func emitSettings() {
        guard !settingsEmitters.isEmpty else { return }
        let value = settings()
        for emit in settingsEmitters.values { emit(value) }
        LoomTransaction.flush()
    }

    private func settings() -> Value {
        guard let state = controller.state else { return .record(["ready": .bool(false)]) }
        let info = state.info, own = app.account.store.myId ?? 0
        let others = (speakers ?? []).filter { $0 != own }
        return .record([
            "ready": .bool(true), "title": .string(info.title), "canManage": .bool(info.canManage), "isStream": .bool(info.isStream),
            "scheduledAt": info.scheduled.map { .double($0.timeIntervalSince1970) } ?? .null, "peer": .record(["isCreator": .bool(isCreator(state.chatId))]),
            "callPeer": .record(["isChannel": .bool(isChannel(state.chatId)), "isGigagroup": .bool(false)]),
            "hasActiveVideo": .bool(state.participants.contains { $0.camera != nil || $0.screen != nil }),
            "recordingStart": screen.recordingSince.map { .double($0.timeIntervalSince1970.rounded()) } ?? .null, "timeOffset": .int(0),
            "mutedByDefault": info.canChangeMutesNew ? .bool(info.mutesNew) : .null,
            "messagesEnabled": .record(["canChange": .bool(info.canChangeMessages), "isEnabled": .bool(info.messagesAllowed)]), "joinAs": .string(String(state.joinAs)),
            "account": .record(["id": .string(String(own)), "title": .string(screen.name(own)), "avatar": .string(screen.avatar(own, size: 36))]),
            "peers": speakers == nil ? .null : .list(others.map { id in
                .record(["id": .string(String(id)), "title": .string(screen.name(id)), "avatar": .string(screen.avatar(id, size: 36)), "kind": .string(isChannel(id) ? "channel" : "group"),
                         "subscribers": subscribers(id).map { .int($0) } ?? .null])
            }),
            "mode": .string(talk.mode.rawValue), "shortcut": talk.key.map { .string($0.title) } ?? .null, "shortcutInfo": talk.globalText.map { .string($0) } ?? .null, "noise": .bool(controller.noiseSuppression), "permission": .bool(true), "hasShortcuts": .bool(true),
            "credentials": credentials.map { .record(["keyLength": .int($0.key.count), "revision": .int(credentialRevision)]) } ?? .null,
        ])
    }

    private func devices() -> Value {
        func list(_ devices: [CallDevice]) -> Value { .list(devices.filter { !$0.id.isEmpty }.map { .record(["id": .string($0.id), "title": .string($0.name)]) }) }
        return .record(["ready": .bool(true), "input": list(parts.cameras?.devices(input: true) ?? []), "output": list(parts.cameras?.devices(input: false) ?? []),
                        "selected": .record(["input": .string(controller.inputDevice), "output": .string(controller.outputDevice)])])
    }

    /// The meter shows what the call hears; it opens no microphone for itself.
    private func emitLevel() {
        guard !levelEmitters.isEmpty else { return }
        let level = controller.state?.muted == false ? Double(levels[controller.state?.joinAs ?? 0] ?? 0) : 0
        for emit in levelEmitters.values { emit(.double(min(36, level * 36))) }
        LoomTransaction.flush()
    }

    private func implementSettings(_ libraries: LoomLibraries) {
        libraries.implementSource("groupcall.state") { [weak self] _, _, emit in
            let id = UUID()
            self?.settingsEmitters[id] = emit
            if let self { emit(self.settings()) }
            return { [weak self] in self?.settingsEmitters[id] = nil }
        }
        libraries.implementSource("groupcall.captions") { _, _, emit in emit(.null); return {} }
        var deviceEmitters: [UUID: (Value) -> Void] = [:]
        libraries.implementSource("calls.devices") { [weak self] _, _, emit in
            let id = UUID()
            deviceEmitters[id] = emit
            if let self { emit(self.devices()) }
            return { deviceEmitters[id] = nil }
        }
        libraries.implementSource("calls.inputLevel") { [weak self] _, _, emit in
            let id = UUID()
            self?.levelEmitters[id] = emit
            emit(.double(0))
            return { [weak self] in self?.levelEmitters[id] = nil }
        }
        func action(_ name: String, _ body: @escaping (GroupCallUI, [Value]) -> Void) {
            libraries.implementAction(name) { [weak self] args, call in
                if let self { body(self, args) }
                call.reply()
            }
        }
        action("calls.setDevice") { me, args in
            guard args.count == 2 else { return }
            if let kind = CallDevices.Kind(rawValue: args[0].text) { chooseCallDevice(kind, args[1].text) }
            if args[0].text == "input" { me.controller.setDevices(input: args[1].text) } else { me.controller.setDevices(output: args[1].text) }
            for emit in deviceEmitters.values { emit(me.devices()) }
        }
        action("groupcall.setTitle") { me, args in
            // Typing only fills the field; the end of it is sent.
            guard args.count == 2, args[1].isTruthy, let info = me.controller.state?.info, info.canManage, args[0].text != info.title else { return }
            me.controller.setTitle(args[0].text)
        }
        action("groupcall.joinAs") { me, args in if let id = args.first.flatMap({ Int64($0.text) }) { me.controller.setJoinAs(id) } }
        action("groupcall.setComments") { $0.controller.setMessagesAllowed($1.first?.isTruthy == true) }
        action("groupcall.setMuted") { $0.controller.setMutesNew($1.first?.isTruthy == true) }
        action("groupcall.setNoise") { me, args in me.controller.setNoiseSuppression(args.first?.isTruthy == true); me.emitSettings() }
        action("groupcall.record") { me, args in
            guard args.first?.isTruthy == true else { me.controller.stopRecording(); return }
            let portrait = args.count > 2 ? args[2] : .null
            me.controller.startRecording(title: args.count > 1 && args[1] != .null ? args[1].text : "", video: portrait != .null, portrait: portrait.isTruthy)
        }
        action("groupcall.resetLink") { me, _ in me.controller.revokeLinks() }
        action("groupcall.revokeKey") { me, _ in me.loadCredentials(replace: true) }
        action("groupcall.end") { me, _ in me.controller.leave(endForAll: true) }
        action("groupcall.copy") { me, args in
            if let values = me.credentials { me.app.actions.copy(args.first?.text == "server-url" ? values.url : values.key) }
        }
        libraries.implement("groupcall.credential") { [weak self] args in
            guard let values = self?.credentials else { return .string("") }
            return .string(args.first?.text == "server-url" ? values.url : values.key)
        }
        action("groupcall.setMode") { me, args in if let mode = PushToTalk.Mode(rawValue: args.first?.text ?? "") { me.talk.mode = mode } }
        libraries.implementAction("groupcall.recordShortcut") { [weak self] args, call in
            let event = args.first?.text ?? ""
            self?.talk.record { [weak self] in call.send(event, []); self?.emitSettings() }
            call.reply()
        }
        action("groupcall.stopShortcut") { me, _ in me.talk.stopRecording() }
        for name in ["checkPermission", "openPermissions", "setCaptions"] { action("groupcall." + name) { _, _ in } }
        libraries.implementAction("groupcall.confirm") { [weak self] args, call in
            guard let self, args.count >= 4 else { return }
            let red = ["endCall", "revokeKey"].contains(args[0].text)
            self.modals.openAlert(title: args[1].text, text: args[2].text, buttons: [
                .init("ok", args[3].text, red ? .red : .accent), .init("cancel", args.count > 4 ? args[4].text : self.strings("Modal.Cancel", fallback: "Cancel")),
            ]) { button, _ in if button == "ok" { call.send(args[0].text, []) } }
        }
    }
}
