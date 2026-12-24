import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// Voice and round messages in reply to a story (the Mac's StoryRecordingView): hold the button at the end of the reply
/// field, let go to send, go up to lock, let go elsewhere to cancel; a click changes between voice and round messages.
/// The devices open as for the composer's recorder: after the press only, and scripted ones in demo mode.
///   --story <chat> --story-record <steps>   demo, real pointer events, comma separated: hold, up:<points>, side:<points>,
///                                           wait:<s>, release, tap, click:<send|outside>, key:<code>, shut
func installStoryRecording(_ app: AppContext) {
    let scripted = ScriptedCapture(), system = SystemCaptureDevices(), real = app.demo == nil && shot == nil
    system.microphone = { callDevices.active(.input) }
    system.camera = { callDevices.active(.camera) }
    let files = RecordingFiles(), dark = Palette.builtIn("dark") ?? app.palette
    let controller = RecordingController(account: app.account, devices: real ? system : scripted, files: files)
    let theme = AppTheme(palette: dark, scale: Double(app.window.backingScaleFactor))
    let ui = RecordingUI(controller: controller, strings: app.strings, palette: { dark }, scale: theme.scale)
    let recording = StoryRecording(ui: ui, strings: app.strings, palette: dark), pointer = RecordingPointer(ui: ui)
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { raw?($0); files.handle($0) }

    // MARK: Views
    theme.generated["storyRecording"] = { recording.picture($0) }
    theme.generated["videoRecorder"] = { ui.image($0) }
    func view(_ name: String) -> LoomView {
        let libraries = Screens.declarations(["chatInputRecording", "videoRecorder", "ui"])
        ui.install(into: libraries)
        do {
            let view = try app.makeView(name, libraries: libraries)
            view.hostedLayers = { ui.hostedLayer($0) }
            view.passesThroughUnpainted = true
            LiveRestyle.apply(theme.loomTheme, to: view)
            view.isHidden = true
            storyViewer.host.addSubview(view)
            return view
        } catch { fail("\(name).loom: \(error)") }
    }
    let round = view("recorder.video"), hud = view("stories.viewer.recording"), lock = view("stories.viewer.recording"), circle = view("stories.viewer.recording")
    hud.layer?.cornerRadius = 25
    hud.layer?.masksToBounds = true

    func publish() {
        let active = controller.isActive
        if active, !stories.isRecording { ui.began() }
        stories.isRecording = active
        for view in [hud, circle] { view.isHidden = !active }
        round.isHidden = !active || controller.kind != .round
        lock.isHidden = !active || !recording.showsLock
        guard active else { return }
        let bar = stories.layout.input, story = stories.layout.story
        recording.place(over: bar, window: app.shell.bounds.size)
        hud.frame = bar
        circle.frame = recording.circle
        lock.frame = recording.lock
        round.frame = CGRect(x: floor(story.midX - 150), y: floor(story.midY - 150), width: 300, height: 300)
        hud.handle("update", [recording.hud(bar.size)])
        circle.handle("update", [recording.overlay()])
        if recording.showsLock { lock.handle("update", [recording.lockRecord()]) }
        ui.publishRound()
        LoomTransaction.flush()
    }
    controller.onChange = { publish() }

    // MARK: Starting and ending
    var refuses: [Int64: Bool] = [:]
    func refusal(_ chat: ChatSummary) -> String? {
        RecordingRules.refusal(ui.mode, chat: chat, status: nil, privacy: refuses[chat.id] ?? false, strings: app.strings)
    }
    /// Whether the author takes voice messages at all: asked at the press, before anything is recorded for long.
    func askPrivacy(_ chat: ChatSummary) {
        guard refuses[chat.id] == nil, let user = chat.userId else { return }
        app.account.client.send(TDObject("getUserFullInfo", ["user_id": user])) { result in
            guard result.type == "userFullInfo" else { return }
            refuses[chat.id] = result.bool("has_restricted_voice_and_video_note_messages")
            guard controller.isActive, controller.chatId == chat.id, let why = refusal(chat) else { return }
            pointer.reset()
            controller.cancel()
            stories.showToast(why)
        }
    }
    func start(locked: Bool = false) {
        guard stories.offersRecording, stories.mayReply, let item = stories.current, let chat = app.account.store.chats[item.chatId], !app.modals.isOpen else { pointer.reset(); return }
        askPrivacy(chat)
        if let why = refusal(chat) {
            pointer.reset()
            stories.showToast(why)
            return
        }
        voice.pause()
        recording.place(over: stories.layout.input, window: app.shell.bounds.size)
        if !controller.start(ui.mode, in: item.chatId, locked: locked) { pointer.reset() }
    }
    func finish() {
        guard stories.mayReply, let item = stories.current, item.chatId == controller.chatId else { controller.cancel(); return }
        var options = SendOptions()
        options.reply = .story(item.id, poster: item.chatId)
        if controller.send(options: options) {
            print("alkugram: story: a \(controller.kind) message in reply to \(item.chatId):\(item.id)")
            stories.showToast(app.strings("Story.Tooltip.MediaSent"))
        }
    }
    func discard() {
        Task { @MainActor in
            guard await app.modals.confirm(text: app.strings("Chat.Recording.Cancel"), ok: app.strings("Alert.Discard"), destructive: true) else { return }
            controller.cancel()
            LoomTransaction.flush()
        }
    }
    func toggle() {
        guard !controller.isActive, stories.offersRecording else { return }
        ui.mode = ui.mode == .voice ? .round : .voice
        LocalSettings.shared.set("recording.video", ui.mode == .round)
        chatRecordingUI?.mode = ui.mode
        chatRecordingUI?.controller.onChange?()
        stories.recordsVideo = ui.mode == .round
    }
    controller.onLimit = { finish() }
    controller.onFailure = { pointer.reset(); stories.showToast(recordingFailure($0, app.strings)) }
    stories.onRecordType = { toggle() }
    pointer.onStart = { start() }
    pointer.onSend = { finish() }
    pointer.onDiscard = { discard() }
    pointer.onToggle = { toggle() }

    // MARK: Pointer and keys
    /// Nothing of the app's lies over the story.
    var isOnTop: Bool { stories.isOpen && !app.menu.isOpen && !app.modals.isOpen && app.shell.overlays.last { !$0.isHidden && !($0 is ModalHostView) } === storyViewer.host }
    func onButton(_ point: CGPoint) -> Bool {
        guard stories.offersRecording, let button = storyViewer.input.element(id: "reply.action") else { return false }
        return storyViewer.input.convert(storyViewer.input.rect(of: button), to: app.shell).contains(point)
    }
    let before = app.window.onDivider
    app.window.onDivider = { event in
        guard stories.isOpen else { return before?(event) ?? false }
        let point = event.locationInWindow
        switch event.type {
        case .leftMouseDown where isOnTop: if pointer.down(at: point, onButton: onButton(point)) { return true }
        case .leftMouseDragged: if pointer.dragged(to: point) { publish(); return true }
        case .leftMouseUp: if pointer.up(at: point) { publish(); return true }
        case .rightMouseDown where controller.isActive && isOnTop: return true
        default: break
        }
        return before?(event) ?? false
    }
    app.onKey { event in
        guard isOnTop else { return false }
        if !controller.isActive {
            let mods = event.modifierFlags.intersection([.control, .command, .option, .shift])
            guard mods == .control || mods == .command, event.charactersIgnoringModifiers?.lowercased() == "r", stories.offersRecording else { return false }
            start(locked: true)
            return true
        }
        switch event.keyCode {
        case 53: if controller.locked { discard() } else { pointer.reset(); controller.cancel() }
        case 36, 76: if controller.locked { finish() }
        default: break
        }
        return true
    }

    // MARK: What ends a recording by itself
    let opened = stories.onOpen
    stories.onOpen = { open in
        opened?(open)
        ui.mode = LocalSettings.shared.bool("recording.video") ? .round : .voice
        stories.recordsVideo = ui.mode == .round
        if !open { pointer.reset(); controller.cancel() }
    }
    let laidOut = stories.onLayout
    stories.onLayout = { layout in
        laidOut?(layout)
        if controller.isActive { recording.place(over: layout.input, window: app.shell.bounds.size); hud.frame = layout.input }
    }
    // A call needs the microphone and a locked window must not listen: what was said is kept and can still be sent.
    app.onSilence { controller.pause() }
    NotificationCenter.default.addObserver(forName: LoomWindow.willCloseNotification, object: app.window, queue: nil) { _ in pointer.reset(); controller.cancel() }

    // MARK: Demo
    guard app.demo != nil, let steps = app.option("--story-record") else { return }
    app.after(2) {
        var at = CGPoint.zero
        func send(_ type: LoomInputEvent.EventType, _ point: CGPoint) {
            at = point
            app.window.sendEvent(LoomInputEvent(type: type, locationInWindow: point, timestamp: ProcessInfo.processInfo.systemUptime, window: app.window))
            LoomTransaction.flush()
        }
        func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        for step in steps.split(separator: ",") {
            let parts = step.split(separator: ":").map(String.init), value = parts.count > 1 ? Double(parts[1]) ?? 0 : 0
            recording.place(over: stories.layout.input, window: app.shell.bounds.size)
            let button = ui.centre
            switch parts[0] {
            case "tap": send(.leftMouseDown, button); send(.leftMouseUp, button)
            case "hold": send(.leftMouseDown, button); await wait(0.5)
            case "up": for i in 1...5 { send(.leftMouseDragged, CGPoint(x: button.x, y: button.y - value * Double(i) / 5)); await wait(0.03) }
            case "side": send(.leftMouseDragged, CGPoint(x: button.x - value, y: at.y))
            case "release": send(.leftMouseUp, at)
            case "wait": await wait(value)
            case "click":
                let point = parts.last == "send" ? button : CGPoint(x: stories.layout.story.midX, y: 200)
                send(.leftMouseDown, point); send(.leftMouseUp, point)
            case "key": app.window.sendEvent(LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: 0, window: app.window, keyCode: UInt16(value)))
            case "shut": stories.close()
            default: print("alkugram: story record: unknown step \(step)")
            }
            await wait(0.15)
            print("alkugram: story record \(step): \(controller.phase) \(ui.mode) locked \(controller.locked) \(String(format: "%.1f", controller.duration)) s, open mics \(scripted.openMicrophones) cameras \(scripted.openCameras), story \(stories.current?.id ?? 0)")
        }
    }
}
