import AlkuCore
import Foundation
import TDClient

/// An engine without media, for the demo and tests: it says what `emit` is told.
public final class FakeCallEngine: CallEngine {
    public final class Media: CallMedia {
        public let frames = CallFrames()
        public let config: CallConfig
        public private(set) var received: [Data] = []
        public private(set) var muted = false
        public private(set) var camera: CallCamera?
        public private(set) var stopped = false
        private let onEvent: (CallEngineEvent) -> Void

        init(_ config: CallConfig, _ camera: CallCamera?, _ onEvent: @escaping (CallEngineEvent) -> Void) {
            self.config = config
            self.camera = camera
            self.onEvent = onEvent
        }
        public func emit(_ event: CallEngineEvent) { if !stopped { onEvent(event) } }
        public func receiveSignaling(_ data: Data) { received.append(data) }
        public func setMuted(_ muted: Bool) { self.muted = muted }
        public func setCamera(_ camera: CallCamera?) { self.camera = camera }
        public func setDevices(input: String?, output: String?) {}
        public func stop() { stopped = true }
    }

    public final class Camera: CallCamera {
        public let frames = CallFrames()
    }

    public var versions = ["10.0.0", "13.0.0", "7.0.0"]
    public var maxLayer = 92
    public var hasCamera = true
    public private(set) var media: Media?

    public init() {}

    public func start(_ config: CallConfig, camera: CallCamera?, onEvent: @escaping (CallEngineEvent) -> Void) -> CallMedia? {
        let media = Media(config, camera, onEvent)
        self.media = media
        return media
    }
    public func openCamera(_ device: String?, onFailure: @escaping () -> Void) -> CallCamera? { hasCamera ? Camera() : nil }
    public func devices(input: Bool) -> [CallDevice] { [] }
    public func cameras() -> [CallDevice] { hasCamera ? [CallDevice(id: "fake", name: "Camera")] : [] }
}

/// TDLib's side of one call, scripted: it answers createCall and acceptCall the way TDLib does, one state per `step`.
/// It never touches a network.
public final class ScriptedCallServer {
    /// Requests it got, oldest first.
    public private(set) var requests: [TDObject] = []
    public var onUpdate: ((TDObject) -> Void)?
    public var onRequest: ((TDObject) -> Void)?
    /// An error instead of createCall's answer.
    public var refusal: String?
    public var versions = ["13.0.0"]
    public let callId: Int64
    private var userId: Int64 = 0
    private var outgoing = true
    private var video = false

    public init(callId: Int64 = 1) { self.callId = callId }

    public func send(_ request: TDObject, _ completion: ((TDObject) -> Void)?) {
        requests.append(request)
        onRequest?(request)
        switch request.type {
        case "createCall":
            if let refusal {
                completion?(TDObject("error", ["code": 400, "message": refusal]))
                return
            }
            userId = request.int("user_id") ?? 0
            outgoing = true
            video = request.bool("is_video")
            completion?(TDObject("callId", ["id": callId]))
        case "getUserFullInfo":
            completion?(TDObject("userFullInfo", ["supports_video_calls": true, "can_be_called": true]))
        default:
            completion?(TDObject("ok"))
        }
    }

    public func update(_ state: [String: Any]) {
        onUpdate?(TDObject("updateCall", ["call": ["@type": "call", "id": callId, "unique_id": "0", "user_id": userId, "is_outgoing": outgoing,
                                                   "is_video": video, "state": state] as [String: Any]]))
    }
    public func incoming(from userId: Int64, video: Bool = false) {
        self.userId = userId
        self.video = video
        outgoing = false
        update(["@type": "callStatePending", "is_created": true, "is_received": true])
    }
    public func pending(received: Bool) { update(["@type": "callStatePending", "is_created": true, "is_received": received]) }
    public func exchangingKeys() { update(["@type": "callStateExchangingKeys"]) }
    public func ready() {
        let key = Data((0..<256).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) })
        update([
            "@type": "callStateReady", "protocol": ["@type": "callProtocol", "library_versions": versions] as [String: Any],
            "servers": [], "config": "{}", "encryption_key": key.base64EncodedString(), "emojis": ["🐳", "🎲", "🌵", "🚲"],
            "allow_p2p": true, "is_group_call_supported": true, "custom_parameters": "{}",
        ])
    }
    public func discarded(_ reason: String, rating: Bool = false) {
        update(["@type": "callStateDiscarded", "reason": ["@type": reason], "need_rating": rating, "need_debug_information": false, "need_log": false])
    }
    public func signaling(_ data: Data) {
        onUpdate?(TDObject("updateNewCallSignalingData", ["call_id": callId, "data": data.base64EncodedString()]))
    }
}

extension CallFrame {
    /// A test picture: a soft gradient with a disc; `hue` 0 or 1 picks its colours.
    public static func pattern(width: Int, height: Int, hue: Int) -> CallFrame {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let dx = x - width / 2, dy = y - height / 2, disc = dx * dx + dy * dy < height * height / 9
                let i = (y * width + x) * 4, a = UInt8(60 + 150 * x / width), b = UInt8(60 + 150 * y / height)
                pixels[i] = hue == 0 ? a : 70
                pixels[i + 1] = disc ? 220 : b
                pixels[i + 2] = hue == 0 ? 70 : a
            }
        }
        return CallFrame(pixels: pixels, width: width, height: height)
    }
}
