import AlkuCalls
import AlkuCore
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore

/// Feeds the Mac's call window, `call.peer.loom` (libraries peerCallChrome and peerCallVideo), with the controller's
/// call, as PeerCallChromeLoomLibrary, PeerCallVideoLoomLibrary and PeerCallLogic do. Left out, as this client has
/// neither: Share Screen, turning the call into a group call, captions.
public final class CallScreenLibrary {
    public static let names = ["peerCallChrome", "peerCallVideo", "motion", "ui"]

    private let account: Account
    private let controller: CallController
    private let avatars: Avatars
    private let strings: Strings
    private let icons: IconStore
    private let scale: Double

    /// The gear: the call's devices.
    public var onSettings: (() -> Void)?
    /// A video frame changed a layer (the host flushes layers to the screen).
    public var onFrame: (() -> Void)?

    public var size = CGSize(width: 720, height: 560) { didSet { if size != oldValue { publish(animated: false) } } }
    /// Whether the pointer is over the window: over a full-window video the buttons hide when it leaves.
    public var pointerInside = true { didSet { if pointerInside != oldValue { publish() } } }

    private var state: CallState?
    private var stateEmitters: [UUID: (Value) -> Void] = [:]
    private var videoEmitters: [UUID: (Value) -> Void] = [:]
    private var images: [String: LoomCGImage] = [:]
    private var keyRevealed = false
    private var attractSince: Double?
    private var tooltip: Int?
    private var tooltipTimer: Timer?
    private var corner = "bottomRight"
    /// The user's own picture is the small one until they swap.
    private var ownIsSmall = true
    let incoming = CallVideoLayer(), own = CallVideoLayer()

    private let tooltipFont = LoomShapedFont.systemFont(ofSize: 13, weight: .medium)

    public init(account: Account, controller: CallController, avatars: Avatars, strings: Strings, icons: IconStore, scale: Double) {
        self.account = account
        self.controller = controller
        self.avatars = avatars
        self.strings = strings
        self.icons = icons
        self.scale = scale
    }

    // MARK: Document

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("peerCallChrome.state") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.stateEmitters[id] = emit
            emit(self.chrome(animated: false))
            return { [weak self] in self?.stateEmitters[id] = nil }
        }
        libraries.implementSource("peerCallVideo.state") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.videoEmitters[id] = emit
            emit(self.videos(duration: 0))
            return { [weak self] in self?.videoEmitters[id] = nil }
        }
        libraries.implementSource("peerCallChrome.captions") { _, _, emit in emit(.list([])); return {} }
        libraries.implementSource("peerCallChrome.elapsed") { args, _, emit in
            guard let start = args.first?.asDouble, start.isFinite else { return {} }
            let seconds = { max(0, floor(Date().timeIntervalSince1970 - start)) }
            let timer = Timer(fire: Date(timeIntervalSince1970: start + seconds() + 1), interval: 1, repeats: true) { _ in emit(.double(seconds())) }
            RunLoop.main.add(timer, forMode: .common)
            emit(.double(seconds()))
            return { timer.invalidate() }
        }
        libraries.implement("peerCallChrome.participantTextSize") { [tooltipFont] args in
            let size = Self.measure(args.first?.text ?? "", tooltipFont)
            return .record(["width": .num(size.width), "height": .num(size.height)])
        }
        libraries.implementAction("peerCallChrome.action") { [weak self] args, call in
            self?.perform(args.first?.text ?? "")
            call.reply()
        }
        libraries.implementAction("peerCallChrome.settings") { [weak self] _, call in
            if self?.isActive == true { self?.onSettings?() }
            call.reply()
        }
        libraries.implementAction("peerCallChrome.invite") { _, call in call.reply() }
        libraries.implementAction("peerCallChrome.toggleSecretKey") { [weak self] _, call in
            self?.toggleKey()
            call.reply()
        }
        libraries.implementAction("peerCallVideo.swap") { [weak self] _, call in
            guard let self else { return }
            self.ownIsSmall.toggle()
            self.publish()
            call.reply()
        }
        libraries.implementAction("peerCallVideo.snap") { [weak self] args, call in
            guard let self, let corner = args.first?.text, ["topLeft", "topRight", "bottomLeft", "bottomRight"].contains(corner) else { return }
            self.corner = corner
            let value = self.videos(duration: 0.35)
            for emit in self.videoEmitters.values { emit(value) }
            call.reply()
        }
    }

    /// The video views (`Media("peerCall:video:<id>")`).
    public func hostedLayer(_ element: Element) -> LoomHostedLayer? {
        switch element.style.image {
        case "peerCall:video:incoming": return incoming
        case "peerCall:video:own": return own
        default: return nil
        }
    }

    // MARK: State

    /// The controller's call changed (nil: the window is about to close, it keeps showing the last state).
    public func update(_ call: CallState?) {
        guard let call else {
            setTooltips([])
            for layer in [incoming, own] { layer.clear() }
            state = nil
            keyRevealed = false
            ownIsSmall = true
            attractSince = nil
            corner = "bottomRight"
            return
        }
        let first = state == nil
        state = call
        if call.emojis.isEmpty { keyRevealed = false }
        controller.media?.frames.observe { [weak self] in self?.show($0, in: \.incoming) }
        controller.camera?.frames.observe { [weak self] in self?.show($0, in: \.own) }
        if call.remoteVideo != .active { incoming.clear() }
        if !call.videoOn { own.clear() }
        if call.phase == .ringing { attractSince = attractSince ?? ProcessInfo.processInfo.systemUptime } else { attractSince = nil }
        var tooltips: [Int] = []
        if let since = call.since {
            if (call.signalBars ?? 4) < 2, Date().timeIntervalSince(since) > 4 { tooltips.append(0) }
            if call.remoteBatteryLow { tooltips.append(1) }
        }
        setTooltips(tooltips)
        publish(animated: !first)
    }

    /// The theme's provider for `peerCall:` images.
    public func image(_ name: String) -> LoomCGImage? {
        if let image = images[name] { return image }
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count > 1 else { return nil }
        let image: LoomCGImage?
        switch parts[1] {
        case "settings", "invite", "micro": image = icons.image("icon.call." + parts[1])
        case "action" where parts.count == 5: image = button(parts[2], cutOut: parts[4] == "active")
        case "actionMask" where parts.count == 4: image = button(parts[2], cutOut: true)
        case "secretKey": image = keyImage(String(name.dropFirst("peerCall:secretKey:".count)))
        default: image = nil
        }
        images[name] = image
        return image
    }

    public func toggleKey() {
        keyRevealed = !keyRevealed && state?.emojis.isEmpty == false
        publish()
    }

    /// Escape hides the key; Space and Return show or hide it. True when the key took the press.
    public func key(_ code: Int) -> Bool {
        guard keyRevealed || ([49, 36].contains(code) && state?.emojis.isEmpty == false), [49, 36, 53].contains(code) else { return false }
        toggleKey()
        return true
    }

    /// A button by its id ("mute", "video", "accept", "redial", "end").
    public func perform(_ action: String) {
        guard let call = state, actions(call).contains(where: { $0.id == action && $0.enabled }) else { return }
        switch action {
        case "mute": controller.toggleMute()
        case "video": controller.toggleCamera()
        case "accept": controller.accept()
        case "redial": controller.redial()
        case "end": controller.hangUp()
        default: break
        }
    }

    private struct Action {
        var id: String
        var title: String
        var active = false
        var enabled = true
        var attract = false
    }

    /// peerCallActionSpecs.
    private func actions(_ call: CallState) -> [Action] {
        let ended = call.end != nil
        let redial = call.outgoing && call.end?.canRedial == true
        var result: [Action] = []
        if call.videoAvailable, call.phase != .ringing, !redial {
            result.append(Action(id: "video", title: strings("Call.Video"), active: call.videoOn, enabled: call.since != nil))
        }
        result.append(Action(id: "mute", title: strings("Call.Mute"), active: call.muted && !ended, enabled: !ended))
        if call.phase == .ringing { result.append(Action(id: "accept", title: strings("Call.Accept"), attract: true)) }
        if redial { result.append(Action(id: "redial", title: strings("Call.Recall"))) }
        result.append(Action(id: "end", title: strings("Call.End"), enabled: !ended || redial))
        return result
    }

    private var isActive: Bool {
        guard let call = state else { return false }
        return call.end == nil && call.phase != .ringing
    }

    static func status(_ call: CallState, account name: String?, strings: Strings) -> String {
        switch call.phase {
        case let .requesting(ringing): return strings(ringing ? "Call.StatusRinging" : "Call.StatusRequesting")
        case .ringing:
            guard let name else { return strings("Call.StatusCalling") }
            return strings("Call.StatusCallingAccount").replacingOccurrences(of: "%@", with: name)
        case .connecting, .reconnecting: return strings("Call.StatusConnecting")
        case .active: return ""
        case .ended(.busy): return strings("Call.StatusBusy")
        case .ended(.disconnected), .ended(.failed): return strings("Call.StatusFailed")
        case .ended(.movedToGroup): return strings("Call.StatusSwitchingToConference")
        case .ended: return strings("Call.StatusEnded")
        }
    }

    /// colorSets_fallback, picked as PeerCallState.stateIndex does: blue and violet before the call and after it,
    /// green while it goes well, red with a weak network.
    static func colors(_ call: CallState) -> [String] {
        let weak: Bool
        switch call.phase {
        case .requesting, .ringing, .ended: return ["#568fd6", "#626ed5", "#a667d5", "#7664da"]
        case .connecting: weak = false
        case let .active(since): weak = (call.signalBars ?? 4) < 2 && Date().timeIntervalSince(since) > 2
        case .reconnecting: weak = true
        }
        return weak ? ["#c0508d", "#f09536", "#ce5081", "#fc7c4c"] : ["#acbd65", "#459f8d", "#53a4d1", "#3e917a"]
    }

    /// The page writes the problems as hashtags after the comment, as the Mac sends them; TDLib takes them as types.
    public static func feedback(_ text: String) -> (comment: String, problems: [String]) {
        let types = ["#echo": "callProblemEcho", "#noise": "callProblemNoise", "#interruptions": "callProblemInterruptions",
                     "#distorted_speech": "callProblemDistortedSpeech", "#silent_local": "callProblemSilentLocal",
                     "#silent_remote": "callProblemSilentRemote", "#dropped": "callProblemDropped",
                     "#distorted_video": "callProblemDistortedVideo", "#pixelated_video": "callProblemPixelatedVideo"]
        var lines = text.components(separatedBy: "\n")
        guard let last = lines.last else { return ("", []) }
        let words = last.split(separator: " ").map(String.init)
        guard !words.isEmpty, words.allSatisfy({ types[$0] != nil }) else { return (text, []) }
        lines.removeLast()
        return (lines.joined(separator: "\n"), words.compactMap { types[$0] })
    }

    private static func measure(_ text: String, _ font: LoomShapedFont) -> CGSize {
        text.isEmpty ? .zero : CGSize(width: ChatPaneLibrary.width(text, font), height: ceil(font.ascent + font.descent))
    }

    private var showsLargeVideo: Bool { (ownIsSmall ? incoming : own).size != nil }

    private func chrome(animated: Bool) -> Value {
        guard let call = state else { return .record(["actions": .list([])]) }
        let user = account.store.users[call.userId]
        let me = account.store.myId.flatMap { account.store.users[$0] }
        let title = user?.name ?? ""
        let titleFont = LoomShapedFont.systemFont(ofSize: 26, weight: .medium)
        let titleSize = Self.measure(title, titleFont)
        let status = Self.status(call, account: me.map { $0.username ?? $0.name }, strings: strings)
        let timerFont = LoomShapedFont.systemFont(ofSize: 13)
        let compact = user.map { $0.firstName.isEmpty ? $0.lastName : $0.firstName } ?? ""
        let hidden = showsLargeVideo && !pointerInside && isActive

        var timerStart = 0.0
        var timerSize = CGSize.zero
        var kind = "text"
        if case let .active(since) = call.phase {
            kind = "timer"
            timerStart = since.timeIntervalSince1970
            timerSize = Self.measure(Date().timeIntervalSince(since) >= 3600 ? "0:00:00" : "00:00", timerFont)
        }
        var tooltips: [Value] = []
        func microphone(_ id: Int, _ text: String) {
            let size = Self.measure(text, tooltipFont)
            tooltips.append(.record(["id": .int(id), "textWidth": .num(size.width), "textHeight": .num(size.height)]))
        }
        if isActive, call.muted { microphone(0, strings("Call.Toast.MicroOff.Your")) }
        if isActive, !call.remoteAudio { microphone(1, strings("Call.Toast.MicroOff").replacingOccurrences(of: "%@", with: compact)) }
        let notice = tooltip == 0 ? strings("Call.Toast.WeakNetwork")
            : tooltip == 1 ? strings("Call.Toast.LowBattery").replacingOccurrences(of: "%@", with: compact) : ""
        let noticeSize = Self.measure(notice, tooltipFont)
        let titleOfAction = LoomShapedFont.systemFont(ofSize: 12)
        let actions: [Value] = self.actions(call).map { action in
            .record([
                "id": .string(action.id), "title": .string(action.title), "titleWidth": .num(min(100, Self.measure(action.title, titleOfAction).width)),
                "active": .bool(action.active), "interactive": .bool(true), "hasActiveImage": .bool(true), "enabled": .bool(action.enabled),
                "loading": .bool(false), "attract": .bool(action.attract), "attractSince": action.attract ? attractSince.map(Value.double) ?? .null : .null,
            ])
        }
        return .record([
            "width": .num(size.width), "height": .num(size.height), "backingScale": .double(scale),
            "title": .string(title), "titleHeight": .num(titleSize.height * max(1, ceil(titleSize.width / 300))),
            "statusKind": .string(kind), "statusText": .string(status),
            "statusTextHeight": .num(Self.measure(status, LoomShapedFont.systemFont(ofSize: 15)).height),
            "timerStart": .double(timerStart), "timerTextWidth": .num(timerSize.width), "timerTextHeight": .num(timerSize.height),
            "reception": call.signalBars.map(Value.int) ?? .null,
            "statusTooltip": .string(notice), "statusTooltipWidth": .num(noticeSize.width), "statusTooltipHeight": .num(noticeSize.height),
            "participants": .null, "tooltips": .list(tooltips), "actions": .list(actions),
            "isConference": .bool(false), "supportsConferenceCalls": .bool(false), "isActive": .bool(isActive), "hideOutside": .bool(hidden),
            "secretKey": .string(call.since == nil ? "" : call.emojis.joined(separator: " ")), "keyRevealed": .bool(keyRevealed),
            "largeVideo": .bool(showsLargeVideo), "retiringVideoShadow": .bool(false), "insertingAvatar": .bool(false), "metal": .bool(false),
            "backgroundColors": .list(Self.colors(call).map(Value.string)), "avatar": .string(avatars.name(forUser: user, id: call.userId, size: 120)),
            "keyAnimationDuration": .double(animated ? 0.2 : 0), "compactTitle": .string(compact), "secretKeyOKColor": .string("#868686"),
            "settingsWidth": .int(30), "settingsHeight": .int(30), "inviteWidth": .int(24), "inviteHeight": .int(24),
            "microWidth": .int(24), "microHeight": .int(24),
        ])
    }

    /// The large video first, then the small one; each only once it has a picture.
    private func videos(duration: Double) -> Value {
        let pair = [("incoming", incoming, !ownIsSmall), ("own", own, ownIsSmall)].sorted { !$0.2 && $1.2 }
        let list: [Value] = pair.compactMap { id, layer, small in
            guard let size = layer.size else { return nil }
            return .record(["id": .string(id), "small": .bool(small),
                            "resolution": .record(["width": .num(size.width), "height": .num(size.height)])])
        }
        return .record(["width": .num(size.width), "height": .num(size.height), "duration": .double(duration), "corner": .string(corner), "videos": .list(list)])
    }

    private func publish(animated: Bool = true) {
        guard state != nil else { return }
        let chrome = chrome(animated: animated), videos = videos(duration: animated ? 0.2 : 0)
        for emit in stateEmitters.values { emit(chrome) }
        for emit in videoEmitters.values { emit(videos) }
    }

    /// Weak network and low battery, one after the other every 4 seconds.
    private func setTooltips(_ list: [Int]) {
        if list.isEmpty {
            tooltip = nil
            tooltipTimer?.invalidate()
            tooltipTimer = nil
        } else if tooltip == nil || !list.contains(tooltip!) || (list.count > 1 && tooltipTimer == nil) {
            tooltip = tooltip.flatMap { list.contains($0) ? $0 : nil } ?? list[0]
            tooltipTimer?.invalidate()
            tooltipTimer = list.count < 2 ? nil : Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
                self?.tooltip = self?.tooltip == 0 ? 1 : 0
                self?.publish()
            }
        }
    }

    private func show(_ frame: CallFrame, in path: KeyPath<CallScreenLibrary, CallVideoLayer>) {
        guard let state, path == \.incoming ? state.remoteVideo == .active : state.videoOn else { return }
        if self[keyPath: path].show(frame) { publish() }
        onFrame?()
    }

    // MARK: Pictures

    /// makeNormalAction: the glyph in the middle of 50 points; makeActiveAction: a white disc without the glyph.
    private func button(_ action: String, cutOut: Bool) -> LoomCGImage? {
        let name = ["end": "decline", "screencast": "screen"][action] ?? action
        guard let icon = icons.pixels("icon.call." + name) else { return nil }
        let side = Int((50 * scale).rounded())
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        if cutOut {
            let r = Double(side) / 2
            for y in 0..<side {
                for x in 0..<side {
                    let d = r - ((Double(x) + 0.5 - r) * (Double(x) + 0.5 - r) + (Double(y) + 0.5 - r) * (Double(y) + 0.5 - r)).squareRoot()
                    let a = UInt8(max(0, min(1, d + 0.5)) * 255)
                    for c in 0..<4 { pixels[(y * side + x) * 4 + c] = a }
                }
            }
        }
        let dx = (side - icon.width) / 2, dy = (side - icon.height) / 2
        for y in max(0, -dy)..<min(icon.height, side - dy) {
            for x in max(0, -dx)..<min(icon.width, side - dx) {
                let from = (y * icon.width + x) * 4, to = ((y + dy) * side + x + dx) * 4
                for c in 0..<4 {
                    pixels[to + c] = cutOut ? UInt8(Int(pixels[to + c]) * (255 - Int(icon.pixels[from + 3])) / 255) : icon.pixels[from + c]
                }
            }
        }
        return LoomCGImage.bgra(pixels, width: side, height: side)
    }

    /// generateSecretKey: the four emoji, a space apart, in 50 points.
    private func keyImage(_ key: String) -> LoomCGImage? {
        guard !key.isEmpty, let layout = try? FontSystem.createTextLayout(key) else { return nil }
        try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(50 * scale), 400, false, 0, 0, 0)
        guard let line = try? layout.createLine(0, layout.length) else { return nil }
        let width = Int(ceil(Double(line.width))), height = Int(ceil(Double(line.ascent) + Double(line.descent)))
        guard width > 0, height > 0, let canvas = Canvas(width: width, height: height) else { return nil }
        for run in 0..<16 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, 0, Double(line.ascent)), LoomLinux.Color(r: 1, g: 1, b: 1, a: 1)) }
        return LoomCGImage.bgra(canvas.pixels(), width: width, height: height)
    }
}

/// One side's video: a layer whose contents are the newest frame.
public final class CallVideoLayer: LoomHostedLayer {
    public let layer = LoomCALayer()
    /// The picture's size; nil before the first frame.
    public private(set) var size: CGSize?

    init() { layer.contentsGravity = .resizeAspect }

    public func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        layer.contentsScale = scale
        layer.cornerRadius = element.style.cornerRadius
        layer.masksToBounds = element.style.cornerRadius > 0
    }

    /// True when the picture's size is new.
    func show(_ frame: CallFrame) -> Bool {
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        layer.contents = LoomCGImage.bgra(frame.pixels, width: frame.width, height: frame.height)
        LoomCATransaction.commit()
        let next = CGSize(width: frame.width, height: frame.height)
        defer { size = next }
        return size != next
    }

    func clear() {
        layer.contents = nil
        size = nil
    }
}

/// Plays a call's tones as PCallSession does: ringback, connecting and the ringtone repeat until the tone changes,
/// busy plays three times, the rest once.
public final class CallTones {
    private var player: SoundPlayer?
    private var timer: Timer?

    public init() {}

    static func file(_ tone: CallTone) -> (name: String, ext: String, times: Int) {
        switch tone {
        case .ringback: return ("voip_ringback", "caf", .max)
        case .busy: return ("voip_busy", "caf", 3)
        case .connecting: return ("voip_connecting", "mp3", .max)
        case .failed: return ("voip_fail", "caf", 1)
        case .ended: return ("voip_end", "caf", 1)
        case .ringing: return ("opening", "m4a", .max)
        }
    }

    public static func url(_ tone: CallTone) -> URL? {
        let file = file(tone)
        return Bundle.module.url(forResource: file.name, withExtension: file.ext, subdirectory: "Mac/Sounds")
    }

    public func play(_ tone: CallTone?) {
        timer?.invalidate()
        timer = nil
        player = nil
        guard let tone, let url = Self.url(tone), let player = SoundPlayer(path: url.path) else { return }
        self.player = player
        var left = Self.file(tone).times
        player.play()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self, weak player] timer in
            guard let self, let player, self.player === player else { timer.invalidate(); return }
            guard player.ended else { return }
            left -= 1
            if left > 0 { player.seek(0); player.play() } else { timer.invalidate(); self.player = nil }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
