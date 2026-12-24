import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// Voice and round video messages (docs/parity.md, P7). The microphone and the camera open only after the user's press
/// on the composer's button, and close with a pause, a send, a cancel, another chat or the window. In shots and in demo
/// mode the devices are scripted ones: nothing real is ever opened there.
///   --recording              demo: a locked voice recording
///   --record <steps>         demo: real pointer events, comma separated: hold, up:<points>, side:<points>, wait:<s>, release,
///                            tap (the button), click:<send|pause|once|delete|play|outside|menu>, trim:<from>:<to> (0…1), chat:<id>, close
///   --record-problem mic|camera|nocamera   demo: that device fails

/// What went wrong, for the user.
func recordingFailure(_ failure: RecordingController.Failure, _ strings: Strings) -> String {
    switch failure {
    case .microphone: return strings("RequestAcces.Error.HaveNotAccess.VoiceMessages")
    case .camera: return strings("RequestAcces.Error.HaveNotAccess.VideoMessages")
    case .noCamera: return strings("VoiceChat.Tooltip.NoCameraFound")
    case .disk, .encoding: return strings("UnknownError")
    }
}

/// The composer's recorder: its kind (voice, round) is the story viewer's too.
private(set) var chatRecordingUI: RecordingUI?

func installRecording(_ app: AppContext, typing: ActivitySender, stopPlayback: @escaping () -> Void, theme: AppTheme) {
    let scripted = ScriptedCapture(), system = SystemCaptureDevices()
    let real = app.demo == nil && shot == nil
    // The microphone and the camera chosen for calls.
    system.microphone = { callDevices.active(.input) }
    system.camera = { callDevices.active(.camera) }
    let files = RecordingFiles()
    if real { files.clean() }
    let controller = RecordingController(account: app.account, devices: real ? system : scripted, files: files)
    let ui = RecordingUI(controller: controller, strings: app.strings, palette: { app.palette }, scale: theme.scale)
    chatRecordingUI = ui
    let pointer = RecordingPointer(ui: ui)
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { raw?($0); files.handle($0) }

    // MARK: Views
    theme.generated["recording"] = { $0.hasPrefix("recording:thumb:") ? ui.thumbnail($0) : ui.image($0) }
    theme.generated["videoRecorder"] = { ui.image($0) }
    func view(_ name: String) -> LoomView {
        let libraries = Screens.declarations(["chatInputRecording", "videoRecorder", "ui"])
        ui.install(into: libraries)
        do {
            let view = try app.makeView(name, libraries: libraries)
            view.hostedLayers = { ui.hostedLayer($0) }
            view.passesThroughUnpainted = true
            // Its images are known to the theme only now.
            LiveRestyle.apply(theme.loomTheme, to: view)
            return view
        } catch { fail("\(name).loom: \(error)") }
    }
    let panel = view("chat.input.recording.panel"), overlay = view("chat.input.recording.overlay"), round = view("recorder.video")
    let panelHost = FloatingHost(panel) { _ in ui.panelFrame }
    let roundHost = FloatingHost(round) { _ in
        CGRect(x: floor(app.shell.chatFrame.midX - 150), y: floor(app.shell.chatFrame.midY - 150), width: 300, height: 300)
    }
    let overlayHost = RecordingOverlayHost(overlay, ui: ui)
    for host in [roundHost, panelHost, overlayHost] as [LoomCoreView] { host.isHidden = true; app.addOverlay(host) }

    var privacy: [Int64: Bool] = [:]
    /// When slow mode lets the next message through, by supergroup.
    var slowMode: [Int64: Date] = [:]
    func readSlowMode(_ group: Int64, _ info: TDObject?) {
        guard let info else { return }
        slowMode[group] = Date().addingTimeInterval((info.fields["slow_mode_delay_expires_in"] as? NSNumber)?.doubleValue ?? info.fields["slow_mode_delay_expires_in"] as? Double ?? 0)
    }
    let slowUpdates = app.account.onRawUpdate
    app.account.onRawUpdate = { update in
        slowUpdates?(update)
        if update.type == "updateSupergroupFullInfo", let group = update.int("supergroup_id") { readSlowMode(group, update.object("supergroup_full_info")) }
    }
    // A call needs the microphone, and a locked window must not listen: what was said so far is kept, paused.
    app.onSilence { controller.pause(); stopPlayback() }
    var shown = "", wasActive = false, blink = true, blinkAt = 0.0
    func publish() {
        ui.window = app.shell.bounds.size
        ui.chat = app.shell.chatFrame
        let active = controller.isActive
        if active, !wasActive { ui.began(); stopPlayback() }
        let structure = [active ? "on" : "off", "\(controller.phase)", "\(controller.locked)", "\(controller.once)", "\(controller.trim)", "\(controller.isPreviewing)",
                         "\(ui.drag)", "\(ui.mode)", "\(ui.chat)", controller.phase == .paused ? "\(Int(controller.position))" : ""].joined(separator: "|")
        if structure != shown {
            shown = structure
            inputView.runtime.set("rec", ui.composer())
            for host in [panelHost, overlayHost, roundHost] as [LoomCoreView] { host.isHidden = !active || host === roundHost && controller.kind != .round }
            if active {
                for host in [panelHost, roundHost] { host.relayout() }
                panel.handle("update", [ui.panel()])
                overlay.handle("update", [ui.overlay()])
            }
        }
        if active {
            if controller.phase != .paused {
                panel.handle("timer", [.string(ui.timer)])
                let now = ProcessInfo.processInfo.systemUptime
                if now - blinkAt > 0.75 { blinkAt = now; blink.toggle(); panel.handle("blink", [.double(blink ? 1 : 0.3)]) }
            } else {
                panel.handle("progress", [.double(ui.progress)])
            }
            ui.publishRound()
        }
        wasActive = active
        LoomTransaction.flush()
    }
    controller.onChange = { publish() }

    // MARK: Starting and ending
    func schedule() {
        controller.pause()
        app.pane.askSchedule { schedule in
            guard controller.isActive else { return }
            controller.send(options: app.pane.optionsForSending { $0.schedule = schedule })
        }
    }
    func finish() {
        guard app.demo != nil || shot == nil else { controller.cancel(); return }
        if app.pane.place == .scheduled { schedule(); return }
        if controller.kind == .voice { app.launchVoice?(overlay, CGPoint(x: ui.circle.midX, y: ui.circle.midY)) }
        controller.send(options: app.pane.optionsForSending())
    }
    func start(locked: Bool = false) {
        guard let id = app.pane.writeChatId, let chat = app.account.store.chats[id], app.demo != nil || shot == nil, !app.modals.isOpen else { return }
        let type = chat.raw.object("type")
        let group = type?.type == "chatTypeSupergroup" ? app.account.store.supergroups[type?.int("supergroup_id") ?? 0] : nil
        if let why = RecordingRules.refusal(ui.mode, chat: chat, status: group?.object("status"), privacy: privacy[id] ?? false,
                                            slowMode: slowMode[type?.int("supergroup_id") ?? 0]?.timeIntervalSinceNow ?? 0, strings: app.strings) {
            pointer.reset()
            app.modals.info(text: why)
            return
        }
        ui.canOnce = type?.type == "chatTypePrivate" && chat.userId != app.account.store.myId
        if !controller.start(ui.mode, in: id, locked: locked) { pointer.reset() }
    }
    controller.onLimit = { finish() }
    controller.onActivity = { on, kind, chat in
        // Told to others in normal runs only (Account.setRunMode, ChatRules).
        if on { typing.recording(video: kind == .round, in: chat, topic: app.pane.sendDefaults.topic) } else { typing.stop() }
    }
    controller.onFailure = { failure in
        pointer.reset()
        app.modals.info(text: recordingFailure(failure, app.strings))
    }
    func ask(_ text: String, ok: String, destructive: Bool, _ body: @escaping () -> Void) {
        Task { @MainActor in
            guard await app.modals.confirm(text: text, ok: ok, destructive: destructive) else { return }
            body()
            LoomTransaction.flush()
        }
    }
    func discard() {
        let take = controller.duration
        ask(app.strings("Chat.Recording.Cancel"), ok: app.strings("Alert.Discard"), destructive: true) { if controller.duration >= take { controller.cancel() } }
    }
    func toggle() {
        guard !controller.isActive, app.pane.chatId != nil else { return }
        ui.mode = ui.mode == .voice ? .round : .voice
        LocalSettings.shared.set("recording.video", ui.mode == .round)
        app.modals.toast(app.strings(ui.mode == .voice ? "App.Tooltip.VoiceRecord" : "App.Tooltip.VideoRecord"))
        publish()
    }
    if LocalSettings.shared.bool("recording.video") { ui.mode = .round }
    pointer.onStart = { start() }
    pointer.onSend = { finish() }
    pointer.onDiscard = { discard() }
    pointer.onToggle = { toggle() }
    ui.onDelete = { controller.cancel() }
    ui.onPause = {
        guard controller.phase == .paused else { controller.pause(); return }
        guard controller.isTrimmed else { controller.resume(); return }
        ask(app.strings("ChatInput.RecordingView.ResumeDiscardTrimmed"), ok: app.strings("ChatInput.RecordingView.Resume"), destructive: false) { controller.resume() }
    }
    ui.pointerX = { Double(app.window.pointer.x - ui.panelFrame.minX) }

    // MARK: Pointer and keys
    /// The composer's button at a point, when nothing lies over it.
    func onButton(_ point: CGPoint) -> Bool {
        let input = inputView
        guard !app.menu.isOpen, !app.modals.isOpen, let button = input.element(id: "voice"),
              input.convert(input.rect(of: button), to: app.shell).contains(point) else { return false }
        // The pointer's hit test, not drag-and-drop's (AppWindow.sendEvent).
        ShellView.pointerEvents += 1
        defer { ShellView.pointerEvents -= 1 }
        var hit = app.shell.hitTest(point)
        while let view = hit { if view === input { return true }; hit = view.superview }
        return false
    }
    func openMenu(_ point: CGPoint) {
        guard app.pane.room == nil else { return }
        var items = [MenuItem("silent", "Chat.Send.WithoutSound", "Send Without Sound", icon: "menu_mute")]
        if app.account.store.chats[controller.chatId]?.raw.object("type")?.type != "chatTypeSecret" {
            items.append(MenuItem("schedule", "Chat.Send.ScheduledMessage", "Schedule Message", icon: "menu_schedule_message"))
        }
        app.showMenu(items, at: point) { picked in
            guard controller.isActive else { return }
            if picked == "schedule" {
                schedule()
            } else {
                controller.send(options: app.pane.optionsForSending { $0.silent = true })
            }
        }
    }
    let before = app.window.onDivider
    app.window.onDivider = { event in
        let point = event.locationInWindow
        app.window.pointer = point
        let covered = app.menu.isOpen || app.modals.isOpen || dateSelector.isOpen
        switch event.type {
        case .leftMouseDown where !covered: if pointer.down(at: point, onButton: onButton(point)) { return true }
        case .leftMouseDragged: if pointer.dragged(to: point) { publish(); return true }
        case .leftMouseUp: if pointer.up(at: point) { publish(); return true }
        case .rightMouseDown where !covered && controller.isActive:
            if controller.locked, ui.sends(at: point) { openMenu(point) }
            return true
        default: break
        }
        return before?(event) ?? false
    }
    app.onKey { event in
        // Ctrl+R records hands-free, as the button locked does.
        let mods = event.modifierFlags.intersection([.control, .command, .option, .shift])
        if mods == .control || mods == .command, event.charactersIgnoringModifiers?.lowercased() == "r", app.shell.page == "chats", app.shell.detail == nil,
           app.pane.chatId != nil, app.pane.editing == nil, !app.menu.isOpen, !dateSelector.isOpen, app.pane.canWrite {
            if !controller.isActive { start(locked: true) }
            return true
        }
        guard controller.isActive, !app.menu.isOpen, !dateSelector.isOpen else { return false }
        switch event.keyCode {
        case 53: if controller.locked { discard() } else { controller.cancel() }
        case 36, 76: if controller.locked { finish() }
        case 49: if controller.locked { if controller.phase == .paused { controller.togglePreview() } else { controller.pause() } }
        default: return event.modifierFlags.intersection([.control, .command, .option]).isEmpty
        }
        return true
    }

    // MARK: What ends a recording by itself
    let willSwitch = app.pane.onWillSwitch
    app.pane.onWillSwitch = { pointer.reset(); controller.cancel(); willSwitch?() }
    NotificationCenter.default.addObserver(forName: LoomWindow.willCloseNotification, object: app.window, queue: nil) { _ in pointer.reset(); controller.cancel() }
    let didSwitch = app.pane.onSwitch
    app.pane.onSwitch = { id in
        didSwitch?(id)
        // Whether the other person takes voice messages at all.
        if app.demo == nil, let id, let type = app.account.store.chats[id]?.raw.object("type"), type.type == "chatTypeSupergroup", !type.bool("is_channel"),
           let group = type.int("supergroup_id") {
            app.account.client.send(TDObject("getSupergroupFullInfo", ["supergroup_id": group])) { if $0.type == "supergroupFullInfo" { readSlowMode(group, $0) } }
        }
        guard let id, privacy[id] == nil, let user = app.account.store.chats[id]?.userId else { return }
        app.account.client.send(TDObject("getUserFullInfo", ["user_id": user])) { result in
            if result.type == "userFullInfo" { privacy[id] = result.bool("has_restricted_voice_and_video_note_messages") }
        }
    }
    app.onChatLayout { publish() }
    let size = app.shell.onChatSize
    app.shell.onChatSize = { size?($0); if controller.isActive { publish() } }
    let emit = inputView.onEmit
    inputView.onEmit = { name, args in
        emit?(name, args)
        // The keyboard's or a screen reader's press; the pointer's go through RecordingPointer.
        if name == "composer", args.first?.asString == "voice" { toggle() }
    }
    publish()

    // MARK: Demo
    guard app.demo != nil else { return }
    switch app.option("--record-problem") {
    case "mic": scripted.microphoneProblem = "refused"
    case "camera": scripted.cameraProblem = "refused"
    case "nocamera": scripted.hasCamera = false
    default: break
    }
    controller.onChange = {
        publish()
        if !controller.isActive, controller.isCapturing || scripted.openMicrophones + scripted.openCameras > 0 { print("alkugram: a device is still open") }
    }
    guard let steps = app.flag("--recording") ? "hold,up:140,release" : app.option("--record") else { return }
    app.after(1.2) {
        var at = CGPoint.zero
        func send(_ type: LoomInputEvent.EventType, _ point: CGPoint) {
            at = point
            app.window.sendEvent(LoomInputEvent(type: type, locationInWindow: point, timestamp: ProcessInfo.processInfo.systemUptime, window: app.window))
            LoomTransaction.flush()
        }
        func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        for step in steps.split(separator: ",") {
            let parts = step.split(separator: ":").map(String.init), value = parts.count > 1 ? Double(parts[1]) ?? 0 : 0
            switch parts[0] {
            case "tap": send(.leftMouseDown, ui.centre); send(.leftMouseUp, ui.centre)
            case "hold": send(.leftMouseDown, ui.centre); await wait(0.5)
            case "up": for i in 1...5 { send(.leftMouseDragged, CGPoint(x: ui.centre.x, y: ui.centre.y - value * Double(i) / 5)); await wait(0.03) }
            case "side": send(.leftMouseDragged, CGPoint(x: ui.centre.x - value, y: at.y))
            case "release": send(.leftMouseUp, at)
            case "wait": await wait(value)
            case "click":
                guard let point = ui.place(parts.count > 1 ? parts[1] : "") else { print("alkugram: record: no \(step)"); continue }
                if parts[1] == "menu" { send(.rightMouseDown, point) } else { send(.leftMouseDown, point); send(.leftMouseUp, point) }
            case "trim":
                for (isEnd, to) in [(false, value), (true, parts.count > 2 ? Double(parts[2]) ?? 1 : 1)] {
                    guard let from = ui.place(isEnd ? "trimEnd" : "trimStart"), let end = ui.place("trimEnd"), let begin = ui.place("trimStart") else { continue }
                    let target = CGPoint(x: isEnd ? from.x - (end.x - begin.x) * (1 - to) : from.x + (end.x - begin.x) * to, y: from.y)
                    send(.leftMouseDown, from)
                    for i in 1...4 { send(.leftMouseDragged, CGPoint(x: from.x + (target.x - from.x) * Double(i) / 4, y: from.y)); await wait(0.03) }
                    send(.leftMouseUp, target)
                }
            case "chat": app.openChat(Int64(value))
            case "lock":
                await withCheckedContinuation { done in windowLock?.store.set("1234") { _ in done.resume() } }
                windowLock?.lock()
            case "call": app.silence()
            case "close": NotificationCenter.default.post(name: LoomWindow.willCloseNotification, object: app.window)
            default: print("alkugram: record: unknown step \(step)")
            }
            await wait(0.15)
            let left = (try? FileManager.default.contentsOfDirectory(atPath: files.folder.path))?.count ?? 0
            print("alkugram: record \(step): \(controller.phase) \(controller.kind) locked \(controller.locked) \(String(format: "%.1f", controller.duration)) s, open mics \(scripted.openMicrophones) cameras \(scripted.openCameras), files \(left)" +
                (controller.phase == .paused ? String(format: ", kept %.1f–%.1f, at %.1f%@", controller.trim.lowerBound, controller.trim.upperBound, controller.position, controller.isPreviewing ? " playing" : "") : ""))
        }
    }
}
