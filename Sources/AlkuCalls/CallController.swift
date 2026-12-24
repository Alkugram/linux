import AlkuCore
import Foundation
import TDClient

/// One private call as the call window shows it.
public struct CallState: Equatable {
    public enum End: Equatable {
        case hungUp, missed, busy, disconnected
        /// Went on as a group call, which this client does not have.
        case movedToGroup
        /// TDLib's error message ("USER_PRIVACY_RESTRICTED").
        case failed(String)

        /// The Mac keeps the window with Redial after these.
        public var canRedial: Bool { self == .busy || self == .disconnected }
    }

    public enum Phase: Equatable {
        /// Outgoing: `ringing` once the other side has received it.
        case requesting(ringing: Bool)
        /// Incoming, waiting for the user.
        case ringing
        /// Accepted: exchanging keys, then connecting.
        case connecting
        case active(since: Date)
        case reconnecting(since: Date)
        case ended(End)
    }

    /// TDLib's call id; nil until `createCall` has answered.
    public var id: Int64?
    public var userId: Int64
    public var outgoing: Bool
    /// Started as a video call.
    public var isVideo: Bool
    public var phase: Phase
    /// The four emoji of the encryption key, once there is one.
    public var emojis: [String] = []
    public var signalBars: Int?
    public var muted = false
    public var videoAvailable = true
    public var videoOn = false
    public var remoteAudio = true
    public var remoteVideo = CallVideoState.inactive
    public var remoteBatteryLow = false

    public init(id: Int64? = nil, userId: Int64, outgoing: Bool, isVideo: Bool, phase: Phase) {
        self.id = id
        self.userId = userId
        self.outgoing = outgoing
        self.isVideo = isVideo
        self.phase = phase
    }

    public var since: Date? {
        switch phase {
        case let .active(since), let .reconnecting(since): return since
        default: return nil
        }
    }
    public var end: End? {
        if case let .ended(end) = phase { return end }
        return nil
    }
}

/// The sounds of a call (the Mac's CallTone); `ringback`, `connecting` and `ringing` repeat.
public enum CallTone: Equatable { case ringback, busy, connecting, failed, ended, ringing }

/// Private calls: one at a time, between TDLib (which signs the call up, exchanges keys and carries the signaling)
/// and a `CallEngine` (the media). Main queue only. `start(userId:video:)` is what a call button calls.
public final class CallController {
    /// Nil when there is no call library: calls cannot be made, and incoming ones are left to the user's other devices.
    public let engine: CallEngine?
    private let send: (TDObject, ((TDObject) -> Void)?) -> Void

    /// The call on show, nil when there is none (the window closes).
    public private(set) var state: CallState? {
        didSet { if state != oldValue { onChange?(state) } }
    }
    public var onChange: ((CallState?) -> Void)?
    public private(set) var tone: CallTone? {
        didSet { if tone != oldValue { onTone?(tone) } }
    }
    public var onTone: ((CallTone?) -> Void)?
    public var onAudioLevel: ((Float) -> Void)?
    /// The user pressed a call button during another call: ask, then call `proceed` to end that one.
    public var onReplace: ((_ current: Int64, _ next: Int64, _ proceed: @escaping () -> Void) -> Void)?
    /// Another kind of call (a video chat) may be on: true when it was, and `proceed` ends it and goes on.
    public var onOtherCall: ((_ next: Int64, _ proceed: @escaping () -> Void) -> Bool)?
    /// The user answered an incoming call: a video chat ends.
    public var onAccept: (() -> Void)?
    /// The server wants a rating of the call that just ended (its TDLib id).
    public var onRating: ((_ callId: Int64, _ video: Bool) -> Void)?
    public enum Problem: Equatable {
        case noEngine(String)
        case noCamera
        /// The call could not be made: TDLib's error message.
        case refused(userId: Int64, String)
    }
    /// The call goes on as a conference call, joined with this link.
    public var onMoved: ((_ link: String) -> Void)?
    public var onProblem: ((Problem) -> Void)?
    /// The devices chosen in the call's settings; empty for the system's.
    public var inputDevice = "", outputDevice = "", cameraDevice: String?
    /// Fills the three from the settings before a call uses them.
    public var chosenDevices: (() -> (input: String, output: String, camera: String?))?
    private func takeDevices() { if let chosen = chosenDevices?() { (inputDevice, outputDevice, cameraDevice) = chosen } }
    /// How long "Call ended" stays before the window closes.
    public var closeDelay: TimeInterval = 1.6

    public private(set) var media: CallMedia?
    public private(set) var camera: CallCamera?
    private let engineProblem: String
    /// Tells a call apart from the next one in delayed work and late answers.
    private var serial = 0
    private var hangUpWhenCreated = Set<Int>()
    /// This session's calls (id: with video), for a rating asked for after the window has closed.
    private var calls: [Int64: Bool] = [:]
    /// Signaling that came before the engine.
    private var earlySignaling: [Data] = []

    public init(engine: CallEngine?, engineProblem: String = "", send: @escaping (TDObject, ((TDObject) -> Void)?) -> Void) {
        self.engine = engine
        self.engineProblem = engineProblem
        self.send = send
    }

    // MARK: The user's side

    /// Calls a user. During a call with someone else `onReplace` asks first; with the same user nothing changes.
    public func start(userId: Int64, video: Bool = false) {
        guard let engine else { onProblem?(.noEngine(engineProblem)); return }
        if let current = state, current.end == nil {
            guard current.userId != userId else { onChange?(current); return }
            onReplace?(current.userId, userId) { [weak self] in
                guard let self else { return }
                if self.state?.end == nil { self.hangUp() }
                self.place(userId, video, engine)
            }
            return
        }
        if onOtherCall?(userId, { [weak self] in self?.place(userId, video, engine) }) == true { return }
        place(userId, video, engine)
    }

    private func place(_ userId: Int64, _ video: Bool, _ engine: CallEngine) {
        close()
        serial += 1
        let serial = serial
        state = CallState(userId: userId, outgoing: true, isVideo: video, phase: .requesting(ringing: false))
        if video { setCamera(true) }
        send(TDObject("getUserFullInfo", ["user_id": userId])) { [weak self] info in
            guard let self, self.serial == serial, info.type == "userFullInfo" else { return }
            self.state?.videoAvailable = info.bool("supports_video_calls") || video
        }
        send(TDObject("createCall", ["user_id": userId, "protocol": Self.protocolObject(engine), "is_video": video])) { [weak self] result in
            guard let self else { return }
            let mine = self.serial == serial && self.state != nil
            if result.type == "error" {
                self.hangUpWhenCreated.remove(serial)
                guard mine else { return }
                let message = result.string("message") ?? ""
                self.finish(.failed(message))
                self.onProblem?(.refused(userId: userId, message))
            } else if let id = result.int("id") {
                // Hung up before the server had answered.
                if self.hangUpWhenCreated.remove(serial) != nil || !mine {
                    self.discard(id, disconnected: false, duration: 0, video: video)
                } else if self.state?.id == nil {
                    self.state?.id = id
                }
            }
        }
    }

    public func accept() {
        guard let engine, let call = state, call.phase == .ringing, let id = call.id else { return }
        onAccept?()
        state?.phase = .connecting
        tone = .connecting
        if call.isVideo { setCamera(true) }
        send(TDObject("acceptCall", ["call_id": id, "protocol": Self.protocolObject(engine)])) { [weak self] result in
            guard let self, result.type == "error", self.state?.id == id else { return }
            self.finish(.failed(result.string("message") ?? ""))
        }
    }

    /// Ends or declines the call; after it has ended, closes the window.
    public func hangUp() {
        guard let call = state else { return }
        if call.end == nil {
            if let id = call.id {
                discard(id, disconnected: false, duration: call.since.map { Int(max(0, Date().timeIntervalSince($0))) } ?? 0, video: call.videoOn)
            } else {
                hangUpWhenCreated.insert(serial)
            }
            let talked = media != nil || call.outgoing || call.phase == .connecting
            stopMedia()
            tone = talked ? .ended : nil
        }
        close()
    }

    public func redial() {
        guard let call = state, call.end?.canRedial == true else { return }
        start(userId: call.userId, video: call.isVideo)
    }

    public func toggleMute() {
        guard let call = state, call.end == nil else { return }
        state?.muted = !call.muted
        media?.setMuted(!call.muted)
    }

    public func toggleCamera() {
        guard let call = state, call.since != nil, call.videoAvailable else { return }
        setCamera(!call.videoOn)
    }

    public func setDevices(input: String? = nil, output: String? = nil, camera device: String? = nil) {
        if let input { inputDevice = input }
        if let output { outputDevice = output }
        if input != nil || output != nil { media?.setDevices(input: input, output: output) }
        if let device, device != cameraDevice ?? "" {
            cameraDevice = device.isEmpty ? nil : device
            if state?.videoOn == true { setCamera(false); setCamera(true) }
        }
    }

    public func rate(callId: Int64, stars: Int, comment: String = "", problems: [String] = []) {
        send(TDObject("sendCallRating", ["call_id": ["@type": "inputCallDiscarded", "call_id": callId], "rating": stars, "comment": comment,
                                         "problems": problems.map { ["@type": $0] }]), nil)
    }

    private func setCamera(_ on: Bool) {
        if on {
            let serial = serial
            takeDevices()
            camera = engine?.openCamera(cameraDevice, onFailure: { [weak self] in
                guard let self, self.serial == serial, self.camera != nil else { return }
                self.setCamera(false)
                self.onProblem?(.noCamera)
            })
            if camera == nil { onProblem?(.noCamera) }
        } else {
            camera = nil
        }
        media?.setCamera(camera)
        state?.videoOn = camera != nil
    }

    // MARK: TDLib's side

    /// Every TDLib update; only the calls' matter here.
    public func handle(_ update: TDObject) {
        switch update.type {
        case "updateCall":
            if let call = update.object("call") { apply(call) }
        case "updateNewCallSignalingData":
            guard let id = update.int("call_id"), id == state?.id, let data = update.string("data").flatMap({ Data(base64Encoded: $0) }) else { return }
            if let media { media.receiveSignaling(data) } else { earlySignaling.append(data) }
        default:
            break
        }
    }

    private func apply(_ call: TDObject) {
        guard let id = call.int("id"), let state = call.object("state"), let userId = call.int("user_id") else { return }
        if state.type == "callStateDiscarded", let video = calls.removeValue(forKey: id), state.bool("need_rating") { onRating?(id, video) }
        if self.state?.id != id {
            if call.bool("is_outgoing") {
                // The update can come before createCall's answer.
                guard let mine = self.state, mine.outgoing, mine.id == nil, mine.end == nil, mine.userId == userId else { return }
                self.state?.id = id
            } else {
                guard state.type == "callStatePending", engine != nil else { return }
                if let mine = self.state, mine.end == nil {
                    discard(id, disconnected: false, duration: 0, video: false)
                    return
                }
                close()
                serial += 1
                self.state = CallState(id: id, userId: userId, outgoing: false, isVideo: call.bool("is_video"), phase: .ringing)
                tone = .ringing
                return
            }
        }
        guard let mine = self.state, mine.end == nil else { return }
        switch state.type {
        case "callStatePending":
            guard mine.outgoing else { return }
            let ringing = state.bool("is_received")
            self.state?.phase = .requesting(ringing: ringing)
            tone = ringing ? .ringback : nil
        case "callStateExchangingKeys":
            self.state?.phase = .connecting
            tone = .connecting
        case "callStateReady":
            if media == nil { startMedia(state) }
        case "callStateHangingUp":
            break
        case "callStateDiscarded":
            if let link = state.object("reason")?.string("invite_link"), !link.isEmpty { onMoved?(link) }
            finish(Self.end(state.object("reason")))
        case "callStateError":
            let message = state.object("error")?.string("message") ?? ""
            finish(.failed(message))
            onProblem?(.refused(userId: mine.userId, message))
        default:
            break
        }
    }

    static func end(_ reason: TDObject?) -> CallState.End {
        switch reason?.type {
        case "callDiscardReasonMissed": return .missed
        case "callDiscardReasonDeclined": return .busy
        case "callDiscardReasonDisconnected": return .disconnected
        case "callDiscardReasonUpgradeToGroupCall": return .movedToGroup
        default: return .hungUp
        }
    }

    private func startMedia(_ ready: TDObject) {
        guard let engine, let call = state, let id = call.id else { return }
        calls[id] = call.isVideo
        state?.emojis = ready.fields["emojis"] as? [String] ?? []
        state?.phase = .connecting
        tone = .connecting
        let serial = serial
        takeDevices()
        if let config = Self.config(ready, outgoing: call.outgoing, versions: engine.versions, input: inputDevice, output: outputDevice) {
            media = engine.start(config, camera: camera) { [weak self] event in
                guard let self, self.serial == serial else { return }
                self.apply(event)
            }
        }
        guard let media else {
            discard(id, disconnected: true, duration: 0, video: false)
            finish(.failed("NO_COMMON_VERSION"))
            return
        }
        media.setMuted(call.muted)
        for data in earlySignaling { media.receiveSignaling(data) }
        earlySignaling = []
    }

    private func apply(_ event: CallEngineEvent) {
        guard let call = state, call.end == nil, let id = call.id else { return }
        switch event {
        case .connecting:
            break
        case .connected:
            state?.phase = .active(since: call.since ?? Date())
            tone = nil
        case .reconnecting:
            // The engine says this before its first connection too: that is still connecting.
            guard let since = call.since else { return }
            state?.phase = .reconnecting(since: since)
            tone = .connecting
        case .failed:
            discard(id, disconnected: true, duration: call.since.map { Int(max(0, Date().timeIntervalSince($0))) } ?? 0, video: call.videoOn)
            finish(.disconnected)
        case let .signalBars(bars):
            state?.signalBars = bars
        case let .audioLevel(level):
            onAudioLevel?(level)
        case let .remoteMedia(audio, video):
            state?.remoteAudio = audio
            state?.remoteVideo = video
        case let .remoteBatteryLow(low):
            state?.remoteBatteryLow = low
        case let .signaling(data):
            send(TDObject("sendCallSignalingData", ["call_id": id, "data": data.base64EncodedString()]), nil)
        }
    }

    private func discard(_ id: Int64, disconnected: Bool, duration: Int, video: Bool) {
        send(TDObject("discardCall", ["call_id": id, "is_disconnected": disconnected, "invite_link": "", "duration": duration,
                                      "is_video": video, "connection_id": "0"]), nil)
    }

    private func stopMedia() {
        media?.stop()
        media = nil
        camera = nil
        earlySignaling = []
        onAudioLevel?(0)
    }

    /// The call is over; the window shows how, then closes, or stays with Redial.
    private func finish(_ end: CallState.End) {
        guard let call = state, call.end == nil else { return }
        let ringing = call.phase == .ringing
        stopMedia()
        var ended = call
        ended.phase = .ended(end)
        ended.videoOn = false
        ended.remoteVideo = .inactive
        state = ended
        switch end {
        case _ where ringing: tone = nil
        case .busy: tone = .busy
        case .hungUp, .missed: tone = .ended
        case .movedToGroup: tone = nil
        case .failed, .disconnected: tone = .failed
        }
        guard !(end.canRedial && call.outgoing) else { return }
        let serial = serial
        DispatchQueue.main.asyncAfter(deadline: .now() + closeDelay) { [weak self] in
            guard let self, self.serial == serial else { return }
            self.close()
        }
    }

    private func close() {
        stopMedia()
        if tone == .ringing || tone == .ringback || tone == .connecting { tone = nil }
        state = nil
    }

    // MARK: TDLib's objects

    static func protocolObject(_ engine: CallEngine) -> [String: Any] {
        ["@type": "callProtocol", "udp_p2p": true, "udp_reflector": true, "min_layer": 65, "max_layer": engine.maxLayer,
         "library_versions": engine.versions]
    }

    /// The engine's configuration from `callStateReady`. The version is the first of the call's, as the other clients
    /// take it, that this engine has.
    static func config(_ ready: TDObject, outgoing: Bool, versions: [String], input: String = "", output: String = "") -> CallConfig? {
        let theirs = ready.object("protocol")?.fields["library_versions"] as? [String] ?? []
        guard let version = theirs.first(where: versions.contains),
              let key = ready.string("encryption_key").flatMap({ Data(base64Encoded: $0) }), key.count == 256 else { return nil }
        return CallConfig(version: version, key: key, outgoing: outgoing, allowP2P: ready.bool("allow_p2p"),
                          customParameters: ready.string("custom_parameters") ?? "", servers: servers(ready.objects("servers")),
                          inputDevice: input, outputDevice: output)
    }

    /// The Mac's mapping (OngoingCallContext): reflectors are numbered from 1 in the order of their ids, with the login
    /// "reflector" and the peer tag in hex; a WebRTC server is a STUN entry, a TURN entry or both.
    static func servers(_ list: [TDObject]) -> [CallServer] {
        let reflectors = list.filter { $0.object("type")?.type == "callServerTypeTelegramReflector" }.compactMap { $0.int("id") }.sorted()
        var result: [CallServer] = []
        for server in list {
            guard let type = server.object("type"), let port = server.int("port").flatMap(UInt16.init(exactly:)) else { continue }
            let hosts = ["ip_address", "ipv6_address"].compactMap { server.string($0) }.filter { !$0.isEmpty }
            for host in hosts {
                switch type.type {
                case "callServerTypeTelegramReflector":
                    guard let tag = type.string("peer_tag").flatMap({ Data(base64Encoded: $0) }),
                          let index = server.int("id").flatMap({ reflectors.firstIndex(of: $0) }), index < 255 else { continue }
                    result.append(CallServer(id: UInt8(index + 1), host: host, port: port, login: "reflector",
                                             password: tag.map { String(format: "%02x", $0) }.joined(), turn: true, tcp: type.bool("is_tcp")))
                case "callServerTypeWebrtc":
                    if type.bool("supports_stun") { result.append(CallServer(id: 0, host: host, port: port)) }
                    if type.bool("supports_turn") {
                        result.append(CallServer(id: 0, host: host, port: port, login: type.string("username") ?? "",
                                                 password: type.string("password") ?? "", turn: true))
                    }
                default:
                    break
                }
            }
        }
        return result
    }
}
