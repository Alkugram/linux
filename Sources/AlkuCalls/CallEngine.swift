import Foundation

/// A server the media may go through: STUN or TURN, or one of Telegram's reflectors.
public struct CallServer: Equatable {
    public var id: UInt8
    public var host: String
    public var port: UInt16
    public var login = ""
    public var password = ""
    public var turn = false
    public var tcp = false

    public init(id: UInt8, host: String, port: UInt16, login: String = "", password: String = "", turn: Bool = false, tcp: Bool = false) {
        self.id = id
        self.host = host
        self.port = port
        self.login = login
        self.password = password
        self.turn = turn
        self.tcp = tcp
    }
}

/// What an engine needs for one call: TDLib's `callStateReady`.
public struct CallConfig {
    public var version: String
    /// 256 bytes.
    public var key: Data
    public var outgoing: Bool
    public var allowP2P: Bool
    public var customParameters: String
    public var servers: [CallServer]
    public var inputDevice = ""
    public var outputDevice = ""

    public init(version: String, key: Data, outgoing: Bool, allowP2P: Bool, customParameters: String = "", servers: [CallServer] = [],
                inputDevice: String = "", outputDevice: String = "") {
        self.version = version
        self.key = key
        self.outgoing = outgoing
        self.allowP2P = allowP2P
        self.customParameters = customParameters
        self.servers = servers
        self.inputDevice = inputDevice
        self.outputDevice = outputDevice
    }
}

public enum CallVideoState: Equatable { case inactive, paused, active }

public enum CallEngineEvent: Equatable {
    case connecting, connected, reconnecting, failed
    /// 0 to 4.
    case signalBars(Int)
    /// 0 to 1.
    case audioLevel(Float)
    case remoteMedia(audio: Bool, video: CallVideoState)
    case remoteBatteryLow(Bool)
    /// Bytes for the other side (`sendCallSignalingData`).
    case signaling(Data)
}

/// A picture from the engine: premultiplied BGRA rows without padding.
public struct CallFrame {
    public var pixels: [UInt8]
    public var width: Int
    public var height: Int

    public init(pixels: [UInt8], width: Int, height: Int) {
        self.pixels = pixels
        self.width = width
        self.height = height
    }
}

/// Hands frames from an engine's thread to the main queue. Only the newest waits: a slow window skips frames.
public final class CallFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CallFrame?
    private var onFrame: ((CallFrame) -> Void)?

    public init() {}

    /// Called on the main queue.
    public func observe(_ onFrame: ((CallFrame) -> Void)?) { self.onFrame = onFrame }

    public func push(_ frame: CallFrame) {
        lock.lock()
        let scheduled = waiting != nil
        waiting = frame
        lock.unlock()
        guard !scheduled else { return }
        DispatchQueue.main.async {
            self.lock.lock()
            let frame = self.waiting
            self.waiting = nil
            self.lock.unlock()
            if let frame { self.onFrame?(frame) }
        }
    }
}

public struct CallDevice: Equatable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// The user's own video while it is on.
public protocol CallCamera: AnyObject {
    var frames: CallFrames { get }
}

/// One call's media. Used on the main queue.
public protocol CallMedia: AnyObject {
    /// The other side's video.
    var frames: CallFrames { get }
    func receiveSignaling(_ data: Data)
    func setMuted(_ muted: Bool)
    func setCamera(_ camera: CallCamera?)
    func setDevices(input: String?, output: String?)
    /// Ends the call; no events come after it.
    func stop()
}

/// Makes calls' media: tgcalls (`TgcallsEngine`), or `FakeCallEngine` for the demo and tests.
public protocol CallEngine: AnyObject {
    /// The protocol versions it speaks (`callProtocol.library_versions`).
    var versions: [String] { get }
    var maxLayer: Int { get }
    /// `onEvent` is called on the main queue.
    func start(_ config: CallConfig, camera: CallCamera?, onEvent: @escaping (CallEngineEvent) -> Void) -> CallMedia?
    /// Nil when there is no camera. `onFailure` is called on the main queue.
    func openCamera(_ device: String?, onFailure: @escaping () -> Void) -> CallCamera?
    func devices(input: Bool) -> [CallDevice]
    func cameras() -> [CallDevice]
}
