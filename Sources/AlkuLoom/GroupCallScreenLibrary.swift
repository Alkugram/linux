import AlkuCalls
import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// Feeds the Mac's group call window, `calls.groupcall.loom` (library groupCallScreen), with the controller's call, as
/// GroupCallLoomLibrary does. Left out: captions, screen sharing.
public final class GroupCallScreenLibrary {
    public static let names = ["groupCallScreen", "motion", "ui"]
    /// The endpoint of a live stream's picture.
    public static let streamEndpoint = "unified"

    private let account: Account
    public let controller: GroupCallController
    private let avatars: Avatars
    private let strings: Strings
    private let icons: IconStore
    private let scale: Double

    public var onSettings: (() -> Void)?
    public var onInvite: (() -> Void)?
    /// Share Invite Link, under the people of a conference call.
    public var onShareLink: (() -> Void)?
    /// Someone's row, tile or message was clicked: open their menu at the pointer.
    public var onPeerMenu: ((Int64) -> Void)?
    /// The message field was opened and takes the keys.
    public var onMessageField: (() -> Void)?
    public var onFullScreen: (() -> Void)?
    /// Asks a question; the answer has the option's state, nil when refused.
    public var onConfirm: ((_ title: String, _ text: String, _ ok: String, _ option: String?, _ done: @escaping (Bool?) -> Void) -> Void)?
    /// A video frame or an icon changed a layer (the host flushes layers to the screen).
    public var onFrame: (() -> Void)?

    public var size = CGSize(width: 380, height: 600) { didSet { if size != oldValue { publish() } } }
    public var pointerInside = true { didSet { if pointerInside != oldValue { publish() } } }
    public var isWindowFullScreen = false { didSet { if isWindowFullScreen != oldValue { publish(); syncIcons() } } }
    /// Someone's volume while the menu's slider moves, 0 to 2.
    public var movingVolume: (peerId: Int64, volume: Double)? { didSet { publish() } }

    private var state: GroupCallState?
    private var emitters: [UUID: (Value) -> Void] = [:]
    private var levels: [Int64: Float] = [:]
    private var messageInput = false
    private var showsKey = false
    private var hidesPeople = false
    private var pinned: String?
    private var focused: (endpoint: String, since: Date)?
    private var unpinned = Set<String>()
    private var seenScreens = Set<String>()
    private var openedAt = Date()
    private var recordingStart: Date?
    private var dismissedCameraHint = false
    private var hintSince: Date?
    private var ticker: Timer?
    private var speakIcon: GroupCallSpeakIcon?
    private let speakLayer = GroupCallIconLayer(inset: 10, white: true)
    private let cameraLayer = GroupCallIconLayer()
    private var cameraShown: Bool?
    private var wave: String?
    /// The pictures of an endpoint, as a tile and as a row of the list.
    private var videos: [String: [String: CallVideoLayer]] = [:]
    /// The newest picture of each, for a layer that comes later (a shared screen may send its next one much later).
    private var newest: [String: CallFrame] = [:]
    private var stream: CallFrames?

    public init(account: Account, controller: GroupCallController, avatars: Avatars, strings: Strings, icons: IconStore, scale: Double) {
        self.account = account
        self.controller = controller
        self.avatars = avatars
        self.strings = strings
        self.icons = icons
        self.scale = scale
        for layer in [speakLayer, cameraLayer] { layer.onFrame = { [weak self] in self?.onFrame?() } }
    }

    // MARK: Document

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("groupCallScreen.state") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.emitters[id] = emit
            emit(self.record())
            return { [weak self] in self?.emitters[id] = nil }
        }
        libraries.implement("groupCallScreen.captionLayout") { _ in .null }
        libraries.implement("groupCallScreen.hasScreencastPicker") { _ in .bool(false) }
        func action(_ name: String, _ body: @escaping (GroupCallScreenLibrary, [Value]) -> Void) {
            libraries.implementAction("groupCallScreen." + name) { [weak self] args, call in
                if let self { body(self, args) }
                call.reply()
            }
        }
        action("leave") { $0.controller.leave(endForAll: $1.first?.isTruthy == true) }
        action("openSettings") { me, _ in me.onSettings?() }
        action("toggleSpeaker") { me, _ in me.controller.toggleMute() }
        action("raiseHand") { me, _ in me.controller.setHand(true) }
        action("playRaiseHandAnimation") { me, _ in me.waveHand() }
        action("startVoiceChat") { me, _ in me.controller.startScheduled() }
        action("toggleReminder") { me, _ in me.controller.toggleReminder() }
        action("toggleWindowFullScreen") { me, _ in me.onFullScreen?() }
        action("togglePeersHidden") { me, _ in me.hidesPeople.toggle(); me.publish() }
        action("stopRecording") { me, _ in me.controller.stopRecording() }
        action("shareVideo") { me, _ in me.controller.toggleCamera() }
        action("cancelShareVideo") { me, _ in me.controller.toggleCamera() }
        action("inviteMembers") { me, _ in me.onInvite?() }
        action("shareInviteLinks") { me, _ in me.onShareLink?() }
        action("openPeerMenu") { me, args in if let id = args.first.flatMap({ Int64($0.text) }) { me.onPeerMenu?(id) } }
        action("focusVideo") { me, args in me.focus(args.first?.text ?? "") }
        action("pinVideo") { me, args in me.pin(args.first?.text) }
        action("unpinVideo") { me, _ in me.pin(nil) }
        action("dismissTooltip") { me, _ in me.dismissedCameraHint = true; me.publish() }
        action("setShowConferenceKey") { me, args in me.showsKey = args.first?.isTruthy == true; me.publish() }
        action("setMessageInputOpen") { me, args in
            me.messageInput = args.first?.isTruthy == true
            me.publish()
            if me.messageInput { me.onMessageField?() }
        }
        action("sendMessage") { me, args in
            me.controller.sendMessage(args.first?.text ?? "")
            me.messageInput = false
            me.publish()
        }
        action("loadMore") { me, _ in me.controller.loadMore() }
        for (name, count) in [("confirm", 4), ("confirmOption", 5)] {
            libraries.implementAction("groupCallScreen." + name) { [weak self] args, call in
                guard args.count >= count else { return }
                self?.onConfirm?(args[1].text, args[2].text, args[3].text, count == 5 ? args[4].text : nil) { option in
                    guard let option else { return }
                    call.send(args[0].text, count == 5 ? [.bool(option)] : [])
                }
            }
        }
    }

    public func hostedLayer(_ element: Element) -> LoomHostedLayer? {
        let name = element.style.image
        switch name {
        case "gcSpeakIcon": return speakLayer
        case "gcCallAction:video": return cameraLayer
        case "gcTitleSpeaking": return GroupCallStillLayer(icons.image("gc.videoStatusUnmutedGreen"))
        default:
            let parts = name.split(separator: ":", maxSplits: 2).map(String.init)
            guard parts.count == 3, parts[0] == "gcVideo" else { return nil }
            if let layer = videos[parts[2]]?[parts[1]] { return layer }
            let layer = CallVideoLayer()
            videos[parts[2], default: [:]][parts[1]] = layer
            if let frame = newest[parts[2]] { _ = layer.show(frame) }
            observe(parts[2])
            return layer
        }
    }

    /// What the Mac draws in code: `gc.speakRim`, the glass edge of the round button (a hairline that is bright at two sides),
    /// and the settings' level meter.
    public func image(_ name: String) -> LoomCGImage? {
        switch name {
        case "gc.speakRim": return rim
        case "icon.callLevelOn": return levelBars.on
        case "icon.callLevelOff": return levelBars.off
        default: return icons.image(name)
        }
    }

    private lazy var levelBars: (on: LoomCGImage?, off: LoomCGImage?) = (CallDevices.levelBar(icons.color("accent"), scale), CallDevices.levelBar(icons.color("grayText"), scale))

    private lazy var rim: LoomCGImage? = {
        let side = Int(48 * scale), r = Double(side) / 2, line = 0.66 * scale
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let dx = Double(x) + 0.5 - r, dy = Double(y) + 0.5 - r, d = (dx * dx + dy * dy).squareRoot()
                let cover = max(0, min(1, min(d - (r - line) + 0.5, r - d + 0.5)))
                guard cover > 0 else { continue }
                // Bright at the top left and the bottom right, clear between.
                let bright = max(0, min(1, 0.5 + 1.4 * dx * dy / (r * r)))
                let a = UInt8(cover * bright * 0.9 * 255)
                for c in 0..<4 { pixels[(y * side + x) * 4 + c] = a }
            }
        }
        return LoomCGImage.bgra(pixels, width: side, height: side)
    }()

    // MARK: State

    /// The controller's call changed; nil: the window is about to close.
    public func update(_ call: GroupCallState?) {
        guard let call else {
            ticker?.invalidate()
            ticker = nil
            state = nil
            for layers in videos.values { for layer in layers.values { layer.clear() } }
            videos = [:]
            newest = [:]
            (levels, pinned, focused, unpinned, seenScreens) = ([:], nil, nil, [], [])
            (messageInput, showsKey, hidesPeople, dismissedCameraHint, hintSince, recordingStart) = (false, false, false, false, nil, nil)
            (speakIcon, cameraShown, movingVolume, stream) = (nil, nil, nil, nil)
            return
        }
        if state == nil { openedAt = Date() }
        if call.info.recordDuration == 0 { recordingStart = nil } else if state?.info.recordDuration != call.info.recordDuration || recordingStart == nil {
            recordingStart = Date().addingTimeInterval(-Double(call.info.recordDuration))
        }
        state = call
        // A new screen comes to the front unless the user took it from there.
        let screens = Set(call.participants.compactMap { $0.isSelf ? nil : $0.screen?.endpoint })
        for screen in screens.subtracting(seenScreens) where pinned == nil && !unpinned.contains(screen) { pinned = screen }
        seenScreens = screens
        let all = Set(endpoints().map(\.endpoint))
        if let pinned, !all.contains(pinned) { self.pinned = nil }
        if let focused, !all.contains(focused.endpoint) { self.focused = nil }
        for endpoint in videos.keys where !all.contains(endpoint) { videos[endpoint] = nil }
        for endpoint in newest.keys where !all.contains(endpoint) { newest[endpoint] = nil }
        for endpoint in all { observe(endpoint) }
        syncIcons()
        syncTicker()
        publish()
    }

    public func setLevels(_ levels: [Int64: Float]) {
        let quiet = levels.values.allSatisfy { $0 < 0.01 } && self.levels.values.allSatisfy { $0 < 0.01 }
        self.levels = levels
        // Whoever speaks takes the large place five seconds after the user put someone there.
        if let focused, Date().timeIntervalSince(focused.since) > 5,
           let next = state?.participants.first(where: { $0.isSpeaking && !$0.isSelf && $0.camera != nil && $0.camera?.endpoint != focused.endpoint && $0.screen?.endpoint != focused.endpoint }) {
            self.focused = (next.camera!.endpoint, Date())
        } else if quiet { return }
        publish()
    }

    /// A live stream's picture.
    public func setStream(_ frames: CallFrames?) {
        stream = frames
        observe(Self.streamEndpoint)
        publish()
    }

    public static func sound(_ name: String) -> URL? { Bundle.module.url(forResource: name, withExtension: "mp3", subdirectory: "Mac/Sounds") }

    public var recordingSince: Date? { recordingStart }
    public func isPinned(_ endpoint: String) -> Bool { pinned == endpoint }

    public func pin(_ endpoint: String?) {
        if let endpoint {
            pinned = endpoint
            focused = nil
        } else {
            if let pinned { unpinned.insert(pinned) }
            pinned = nil
        }
        publish()
    }

    func focus(_ endpoint: String) {
        if endpoint.isEmpty || focused?.endpoint == endpoint { focused = nil } else { focused = (endpoint, Date()) }
        if let pinned { unpinned.insert(pinned) }
        pinned = nil
        publish()
    }

    /// Escape: closes the message field, then leaves full screen. True when it did something.
    public func escape() -> Bool {
        if showsKey { showsKey = false; publish(); return true }
        if messageInput { messageInput = false; publish(); return true }
        if isWindowFullScreen { onFullScreen?(); return true }
        return false
    }

    private func observe(_ endpoint: String) {
        let frames = endpoint == Self.streamEndpoint ? stream : controller.frames(endpoint)
        frames?.observe { [weak self] frame in
            guard let self else { return }
            self.newest[endpoint] = frame
            guard let layers = self.videos[endpoint] else { return }
            for layer in layers.values { _ = layer.show(frame) }
            self.onFrame?()
        }
    }

    // MARK: Icons

    private func syncIcons() {
        guard let state else { return }
        let next = GroupCallSpeakIcon(scheduled: state.phase == .scheduled, reminds: state.info.remind, canManage: state.info.canManage, isMuted: state.muted,
                                      raisesHand: !state.canUnmute && state.phase != .scheduled, isStream: state.info.isStream, isFullScreen: isWindowFullScreen)
        if let old = speakIcon { if let step = next.change(from: old) { wave = nil; speakLayer.show(step) } } else { speakLayer.show(next.initial) }
        speakIcon = next
        if cameraShown != state.videoOn {
            let name = state.videoOn ? "cameraoff" : "cameraon"
            cameraLayer.show(cameraShown == nil ? .last(name) : .play(name))
            cameraShown = state.videoOn
        }
    }

    private func waveHand() {
        guard wave == nil else { return }
        let name = "voice_chat_raise_hand_\([1, 2, 3, 4, 7].randomElement()!)"
        wave = name
        speakLayer.show(.play(name)) { [weak self] in self?.wave = nil }
    }

    private func syncTicker() {
        let needed = state?.phase == .scheduled || (state?.info.isStream == true && stream == nil)
        if needed, ticker == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.publish() }
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        } else if !needed {
            ticker?.invalidate()
            ticker = nil
        }
    }

    private func publish() {
        guard state != nil, !emitters.isEmpty else { return }
        let value = record()
        for emit in emitters.values { emit(value) }
        onFrame?()
    }

    // MARK: People

    private struct Tile { var person: GroupParticipant; var endpoint: String; var isScreen: Bool; var isPaused: Bool }

    /// Every camera and screen, screens first within a person.
    private func endpoints() -> [Tile] {
        guard let state else { return [] }
        if state.info.isStream {
            return stream == nil ? [] : [Tile(person: GroupParticipant(peerId: state.chatId), endpoint: Self.streamEndpoint, isScreen: false, isPaused: false)]
        }
        return state.participants.sorted { $0.peerId < $1.peerId }.flatMap { person in
            [person.screen.map { Tile(person: person, endpoint: $0.endpoint, isScreen: true, isPaused: $0.isPaused) },
             person.camera.map { Tile(person: person, endpoint: $0.endpoint, isScreen: false, isPaused: $0.isPaused) }].compactMap { $0 }
        }
    }

    public func name(_ id: Int64, short: Bool = false) -> String {
        // A conference call is no chat's.
        if id == 0 { return strings("Call.GroupCall", fallback: "Group Call") }
        guard id > 0 else { return account.store.chats[id]?.title ?? "" }
        guard let user = account.store.users[id] else { return account.store.chats[id]?.title ?? "" }
        return short && !user.firstName.isEmpty ? user.firstName : user.name
    }

    public func avatar(_ id: Int64, size: Int) -> String {
        if account.store.users[id] == nil, let chat = account.store.chats[id] { return avatars.name(for: chat, size: size) }
        return avatars.name(forUser: account.store.users[id], id: id, size: size)
    }

    private func status(_ p: GroupParticipant) -> (text: String, color: String) {
        if p.handRaised, p.isMuted { return (strings("VoiceChat.Status.WantsSpeak"), "accent") }
        if p.isMutedForMe { return (strings("VoiceChat.Status.MutedForYou"), "red") }
        if p.isSpeaking, !p.isMuted { return (strings("VoiceChat.Status.Speaking"), "green") }
        return (p.bio.isEmpty ? strings("VoiceChat.Status.Listening") : p.bio, "secondary")
    }

    private func member(_ p: GroupParticipant, key: String, endpoint: String?, known: Bool, vertical: Bool, videoMode: Bool, line: Bool) -> Value {
        let locked = p.isMuted && !p.canUnmuteSelf, muted = p.isMuted || p.isMutedForMe
        let tone = p.isMutedForMe ? "Red" : p.isSpeaking ? "Green" : p.handRaised && p.isMuted ? "Accent" : "Gray"
        let status = known ? self.status(p) : (strings("VoiceChat.Status.Connecting").lowercased(), "secondary")
        let volume = movingVolume?.peerId == p.peerId ? Int(movingVolume!.volume * 10000) : p.volume
        let volumeText = volume != 10000 && !locked && !p.isMutedForMe && (p.isSpeaking || movingVolume?.peerId == p.peerId) ? "\(volume / 100)%" : ""
        var icons: [String] = []
        let hasVideo = p.camera != nil || p.screen != nil
        if known, hasVideo || !volumeText.isEmpty || videoMode {
            if videoMode { icons.append("gc.videoStatus" + (muted ? "Muted" + (p.isMutedForMe || locked ? "Red" : "Gray") : "Unmuted" + (tone == "Red" ? "Gray" : tone))) }
            if hasVideo {
                if let video = p.camera, endpoint == nil || endpoint == video.endpoint { icons.append("gc.statusVideo" + tone) }
                if let video = p.screen, endpoint == nil || endpoint == video.endpoint { icons.append("gc.statusScreencast" + tone) }
            } else if p.isMutedForMe { icons.append("gc.statusMutedRed") } else if !videoMode { icons.append("gc.statusUnmuted" + tone) }
        }
        var box = [!known || muted ? "gc.videoBoxMuted" : "gc.videoBoxUnmuted"]
        if let video = p.camera, endpoint == nil || endpoint == video.endpoint { box.append("gc.videoBoxVideo") }
        if let video = p.screen, endpoint == nil || endpoint == video.endpoint { box.append("gc.videoBoxScreencast") }
        let button = !known ? "gc.smallMuted" : p.isSpeaking && !muted ? "gc.smallSpeaking" : !muted ? "gc.smallUnmuted"
            : locked && p.handRaised ? "gc.smallRaisedHand" : locked || p.isMutedForMe ? "gc.smallMutedLocked" : "gc.smallMuted"
        let speaks = p.isSpeaking && !p.isMuted
        let user = account.store.users[p.peerId]
        return .record([
            "key": .string(key), "peerId": .string(String(p.peerId)), "title": .string(name(p.peerId)), "compactTitle": .string(name(p.peerId, short: true)),
            "avatar": .string(avatar(p.peerId, size: 48)), "isActive": .bool(true), "isVertical": .bool(vertical), "endpoint": .string(endpoint ?? ""),
            "isSpeaking": .bool(speaks), "mutedByYou": .bool(p.isMutedForMe), "speakingBlob": .bool(speaks && !p.isMutedForMe),
            "audioLevel": .double(Double(levels[p.peerId] ?? 0)), "activityColor": .string(p.isMutedForMe ? "red" : speaks ? "green" : "accent"),
            "statusText": .string(status.0), "statusColor": .string(status.1), "volumeText": .string(volumeText),
            "volumeColor": .string(volume == 0 ? "secondary" : status.1), "statusIcons": .list(icons.map(Value.string)), "videoBoxIcons": .list(box.map(Value.string)),
            "buttonIcon": .string(button), "canManageAction": .bool(!p.isSelf && state?.info.canManage == true), "canInviteAction": .bool(false),
            "badge": .string(user?.raw.object("verification_status")?.bool("is_verified") == true ? "icon.peerVerified" : user?.raw.bool("is_premium") == true ? "gc.premium" : ""),
            "mark": .string(""), "markWidth": .int(16), "drawLine": .bool(line),
        ])
    }

    // MARK: The record

    /// Under an hour "mm:ss", under a day "hh:mm:ss", else in days, as the Mac's timerText.
    func countdown(_ seconds: Int) -> String {
        let s = abs(seconds)
        if s >= 86400 { return strings.plural("Timer.Days", s / 86400) }
        let clock = String(format: "%02d:%02d", s / 60 % 60, s % 60)
        return s >= 3600 ? String(format: "%02d:", s / 3600) + clock : clock
    }

    private func date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = TimeFormat.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    func record() -> Value {
        guard let state else { return .record(["ready": .bool(false)]) }
        let info = state.info, isStream = info.isStream, scheduled = state.phase == .scheduled
        let fullSize = size.width >= 500, wide = isStream || fullSize
        let tiles = endpoints(), hasVideo = !tiles.isEmpty
        // A pinned or focused one, or the only one, takes the area.
        let main = pinned ?? focused?.endpoint
        let mainIndex = tiles.firstIndex { $0.endpoint == main } ?? (tiles.count == 1 ? 0 : nil)
        let area = GroupCallTiles.area(window: size, full: wide, sidebar: !hidesPeople && !isStream)
        let frames = GroupCallTiles.frames(tiles.count, wide: wide, in: area, pinned: mainIndex)
        ask(tiles, frames, mainIndex)

        var tileValues: [Value] = []
        for (i, tile) in tiles.enumerated() where i < frames.count {
            let p = tile.person, frame = frames[i]
            videos[tile.endpoint]?["main"]?.layer.contentsGravity = wide || tile.isScreen ? .resizeAspect : .resizeAspectFill
            videos[tile.endpoint]?["list"]?.layer.contentsGravity = .resizeAspectFill
            tileValues.append(.record([
                "key": .string("\(p.peerId)_\(tile.endpoint)"), "endpoint": .string(tile.endpoint), "peerId": .string(String(p.peerId)),
                "name": p.isSelf ? .null : .string(name(p.peerId)), "isMuted": .bool(p.isMuted || p.isMutedForMe), "isSpeaking": .bool(p.isSpeaking && !p.isMuted),
                "mutedByYou": .bool(p.isMutedForMe), "isFocused": .bool(focused?.endpoint == tile.endpoint || tiles.count == 1), "isPinned": .bool(pinned == tile.endpoint),
                "isAlone": .bool(tiles.count == 1), "isStream": .bool(isStream), "isScreencast": .bool(tile.isScreen), "selfPresentation": .bool(false),
                "isPaused": .bool(tile.isPaused), "x": .double(frame.minX), "y": .double(frame.minY), "w": .double(frame.width), "h": .double(frame.height),
            ]))
        }

        var people = state.participants
        if !people.contains(where: \.isSelf), !isStream {
            var own = GroupParticipant(peerId: state.joinAs)
            own.isSelf = true
            own.isMuted = true
            own.canUnmuteSelf = true
            people.insert(own, at: 0)
        }
        // Whoever has the key is shown, even when nothing else is known of them.
        for id in state.keyHolders where !people.contains(where: { $0.peerId == id }) { people.append(GroupParticipant(peerId: id)) }
        // Beside a large video the others with one are pictures, above the rest.
        let stage = fullSize && main != nil && mainIndex != nil
        func isVertical(_ p: GroupParticipant) -> Bool {
            guard stage, p.camera != nil || p.screen != nil else { return false }
            return p.camera?.endpoint != main && p.screen?.endpoint != main || p.camera != nil && p.screen != nil
        }
        let vertical = people.filter(isVertical), listed = isStream ? [] : vertical + people.filter { !isVertical($0) }
        var members: [Value] = []
        for (i, p) in listed.enumerated() {
            let known = state.participants.contains { $0.peerId == p.peerId }, line = i != listed.count - 1
            if isVertical(p) {
                for endpoint in [p.screen?.endpoint, p.camera?.endpoint].compactMap({ $0 }) where endpoint != main {
                    members.append(member(p, key: "\(p.peerId)_\(endpoint)", endpoint: endpoint, known: known, vertical: true, videoMode: hasVideo, line: line))
                }
            } else {
                members.append(member(p, key: String(p.peerId), endpoint: nil, known: known, vertical: false, videoMode: hasVideo, line: line))
            }
        }

        // The people come before the call's own count does.
        let count = max(info.participantCount, state.participants.count)
        let own = state.own, locked = !state.canUnmute && !scheduled
        let speakers = people.filter { p in
            guard hasVideo, !p.isSelf, p.isSpeaking, !p.isMuted, hidesPeople || !fullSize else { return false }
            return main == nil ? p.camera == nil && p.screen == nil : p.camera?.endpoint != main && p.screen?.endpoint != main
        }
        let blob = scheduled ? "disabled" : state.phase != .connected ? "connecting" : !state.muted ? "unmuted" : state.canUnmute ? "muted" : "disabled"
        let remaining = info.scheduled.map { Int($0.timeIntervalSinceNow.rounded()) } ?? 0
        let noStream = isStream && !scheduled && !hasVideo
        let peer = account.store.chats[state.chatId]
        var hint = false
        if let own, own.isSpeaking, !state.muted, own.camera == nil, hasVideo, !isStream, info.canEnableVideo, !dismissedCameraHint, state.phase == .connected {
            hintSince = hintSince ?? Date()
            hint = Date().timeIntervalSince(hintSince!) < 30
        }
        let areaHeight = wide || mainIndex != nil ? area.height : frames.last.map { $0.maxY - area.height < 4 ? area.height : $0.maxY } ?? 200
        return .record([
            "ready": .bool(true), "title": .string(info.title.isEmpty ? name(state.chatId) : info.title),
            "participantCount": state.phase == .connecting && count == 0 ? .null : .int(count),
            "speakingNames": .string(speakers.map { name($0.peerId, short: true) }.joined(separator: ", ")), "isRecording": .bool(recordingStart != nil),
            "isStream": .bool(isStream), "isConference": .bool(state.isConference), "isScheduled": .bool(scheduled), "scheduleLate": .bool(remaining < 0),
            "scheduleTimerText": .string(scheduled ? countdown(remaining) : ""), "schedulePulse": .bool(scheduled && remaining <= 5),
            "scheduleDateText": .string(info.scheduled.map(date) ?? ""), "subscribedToScheduled": .bool(info.remind),
            "noStream": .bool(noStream), "noStreamTimedOut": .bool(noStream && Date().timeIntervalSince(openedAt) > 10),
            "streamPeerName": info.canManage ? .null : .string(peer?.title ?? ""),
            "mode": .string(isStream || (hasVideo || info.canEnableVideo) && !(locked && !info.canManage) ? "video" : "voice"),
            "networkState": .string(state.phase == .connected ? "connected" : "connecting"), "isMuted": .bool(state.muted), "canUnmute": .bool(state.canUnmute),
            "cantUnmute": .bool(locked), "raisedHand": .bool(state.handRaised), "canManageCall": .bool(info.canManage), "isCreator": .bool(false),
            "hasVideo": .bool(state.videoOn), "hasScreencast": .bool(false), "canShareScreen": .bool(false), "isVideoEnabled": .bool(info.canEnableVideo),
            "videoLimit": .int(30), "presentingPeerName": .string(""),
            "hasMessagesSetting": .bool(info.canChangeMessages || info.messagesAllowed), "commentsEnabled": .bool(info.canSendMessages),
            "messageInputOpen": .bool(messageInput), "messageLimit": .int(128), "hasActiveVideos": .bool(hasVideo), "hasMainVideo": .bool(hasVideo),
            "hasMultipleUnpinnedVideos": .bool(tiles.count > 1 && mainIndex == nil), "videoLimitPlaceholder": .bool(false), "videoLimitAvatar": .string(""),
            "videoAreaHeight": .double(areaHeight), "isFullScreen": .bool(fullSize), "windowIsFullscreen": .bool(isWindowFullScreen),
            "windowPinned": .bool(false), "hideParticipants": .bool(hidesPeople || isStream), "controlsHidden": .bool(!pointerInside),
            "controlsTooltip": .string(hint ? "camera" : ""), "showConferenceKey": .bool(state.isConference && showsKey), "conferenceKeyWidth": .double(keyWidth(short: fullSize && hasVideo && !hidesPeople)), "encryptionKeyEmoji": .list(state.emojis.map(Value.string)),
            "blobState": .string(blob), "blobActive": .bool(blob == "muted" || blob == "unmuted"),
            "myAudioLevel": .double(state.muted ? 0 : Double(levels[state.joinAs] ?? 0)), "canInvite": .bool(!isStream && vertical.isEmpty && !scheduled && !(state.isConference && people.count >= conferenceLimit)),
            "hasVerticalPeers": .bool(!vertical.isEmpty), "videoMode": .bool(hasVideo), "tooltipSpeaker": .null, "videoTiles": .list(tileValues), "members": .list(members),
            "messages": .list(state.messages.suffix(8).map { message in
                let author = name(message.peerId, short: true)
                return .record(["id": .string(String(message.id)), "authorId": .string(String(message.peerId)), "authorName": .string(author), "inlineAuthor": .bool(true),
                                "avatar": .string(avatar(message.peerId, size: 26)), "text": .string(message.text),
                                "spans": .list([.record(["text": .string(author + " "), "weight": .string("medium")]), .record(["text": .string(message.text)])])])
            }),
            "captionText": .string(""),
        ])
    }

    /// How many a conference call takes.
    private var conferenceLimit: Int { account.store.options["group_call_participant_count_max"].flatMap { TDObject(["v": $0]).int("v") }.map { Int($0) } ?? 200 }
    private func keyWidth(short: Bool) -> Double {
        let title = short ? strings("GroupCall.EndToEnd.TitleShort", fallback: "Encrypted") : strings("GroupCall.EndToEnd.Title", fallback: "End-to-end Encrypted")
        // The window is never narrower than 380: a wider text has 10 at each side.
        return min(360, ((Double(ChatPaneLibrary.width(title, ChatPaneLibrary.activityFont)) + 104) * 1.2).rounded(.down))
    }

    /// Asks for the pictures on show: the large one in full, small ones in a size that fits their tile.
    private func ask(_ tiles: [Tile], _ frames: [CGRect], _ main: Int?) {
        guard state?.info.isStream == false else { return }
        controller.show(tiles.enumerated().compactMap { i, tile in
            guard !tile.person.isSelf, !tile.isPaused, i < frames.count else { return nil }
            var quality: GroupVideoQuality
            if let main { quality = main == i ? .full : .thumbnail } else {
                let side = max(frames[i].width, frames[i].height)
                quality = side > 500 ? .full : side > 160 ? .medium : .thumbnail
            }
            if tile.isScreen, quality == .medium { quality = .full }
            return GroupVideoWish(endpoint: tile.endpoint, minimum: tile.isScreen && quality == .full ? .full : .thumbnail, maximum: quality)
        })
    }
}
