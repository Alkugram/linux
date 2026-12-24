import Foundation

public struct GroupCallConfig {
    public var inputDevice = "", outputDevice = ""
    public var noiseSuppression = true
    /// tgcalls' own engine instead of the one on WebRTC's PeerConnection: the app config's `ios_calls_group_custom_impl`.
    public var customEngine = false
    /// A conference call: encrypts what is sent and decrypts what comes (nil drops the frame), on the engine's threads.
    public var crypt: ((GroupCallFrame) -> Data?)?

    public init(inputDevice: String = "", outputDevice: String = "", noiseSuppression: Bool = true, customEngine: Bool = false) {
        self.inputDevice = inputDevice
        self.outputDevice = outputDevice
        self.noiseSuppression = noiseSuppression
        self.customEngine = customEngine
    }
}

/// A frame of sound or video on its way through a conference call's encryption.
public struct GroupCallFrame {
    public var data: Data
    public var encrypts: Bool
    /// Who sent it; 0 when it is the user's own.
    public var userId: Int64
    /// How many bytes at the start stay readable for the server.
    public var prefix: Int
    public init(data: Data, encrypts: Bool, userId: Int64 = 0, prefix: Int = 0) {
        self.data = data
        self.encrypts = encrypts
        self.userId = userId
        self.prefix = prefix
    }
}

public struct GroupCallLevel: Equatable {
    /// The audio source; 0 is the user's own microphone.
    public var source: UInt32
    public var level: Float
    public var voice: Bool

    public init(source: UInt32, level: Float, voice: Bool) {
        self.source = source
        self.level = level
        self.voice = voice
    }
}

public enum GroupCallEngineEvent: Equatable {
    /// What `joinVideoChat` takes: the own audio source and the parameters as JSON.
    case payload(source: UInt32, json: String)
    case network(connected: Bool)
    case levels([GroupCallLevel])
    /// Someone the engine doesn't know is heard; answer with `describe`.
    case unknown(request: Int, sources: [UInt32])
}

public enum GroupVideoQuality: Int, Comparable {
    case thumbnail, medium, full
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// A camera or a screen the engine should receive.
public struct GroupVideoRequest: Equatable {
    public struct Sources: Equatable {
        public var semantics: String
        public var ids: [UInt32]
        public init(semantics: String, ids: [UInt32]) {
            self.semantics = semantics
            self.ids = ids
        }
    }
    public var audioSource: UInt32
    public var peerId: Int64
    public var endpoint: String
    public var sources: [Sources]
    public var minimum: GroupVideoQuality
    public var maximum: GroupVideoQuality
}

/// The media of one group call. Used on the main queue. It starts muted with the microphone closed.
public protocol GroupCallMedia: AnyObject {
    /// Asks for `.payload`.
    func requestPayload()
    /// The server's answer to the join request.
    func join(_ response: String)
    func describe(request: Int, _ people: [(source: UInt32, peerId: Int64)])
    /// Opens or closes the microphone.
    func setMuted(_ muted: Bool)
    func setNoiseSuppression(_ on: Bool)
    func setCamera(_ camera: CallCamera?)
    func setDevices(input: String?, output: String?)
    /// 1 is as sent.
    func setVolume(source: UInt32, _ volume: Double)
    func requestVideos(_ videos: [GroupVideoRequest])
    /// The pictures of an endpoint, once they come; the caller keeps what is returned as long as it shows them.
    func frames(endpoint: String) -> CallFrames
    func closeFrames(endpoint: String)
    /// Ends the media; no events come after it.
    func stop()
}

public protocol GroupCallEngine: AnyObject {
    /// `onEvent` is called on the main queue.
    func startGroup(_ config: GroupCallConfig, onEvent: @escaping (GroupCallEngineEvent) -> Void) -> GroupCallMedia?
    /// Whether `GroupCallConfig.crypt` works; without it conference calls cannot be joined.
    var encrypts: Bool { get }
}

extension GroupCallEngine {
    public var encrypts: Bool { true }
}
