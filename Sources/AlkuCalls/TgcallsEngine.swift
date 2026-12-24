import CAlkuCalls
import Foundation

/// tgcalls, from libalkucalls.so (scripts/linux/build-calls.sh), opened at run time.
public final class TgcallsEngine: CallEngine {
    public let versions: [String]
    public let maxLayer: Int
    let api: alkucalls_api
    /// Where the engine writes a call's log; nil for none.
    public var logPath: String?
    /// For checks without a sound card: the microphone is a tone of this many hertz.
    public var testTone = 0.0

    public struct LoadError: Error, CustomStringConvertible {
        public let description: String
    }

    /// `ALKUGRAM_CALLS_LIBRARY`, beside the program, ../lib/alkugram, the build volume, then the system's folders.
    static func candidates(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        if let path = environment["ALKUGRAM_CALLS_LIBRARY"] { return [path] }
        let name = "libalkucalls.so"
        let program = URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath().deletingLastPathComponent()
        #if arch(arm64)
        let arch = "aarch64"
        #else
        let arch = "x86_64"
        #endif
        let files = [program.appendingPathComponent(name).path,
                     program.appendingPathComponent("../lib/alkugram/" + name).path,
                     "/build/calls-engine/\(arch)/lib/\(name)"]
        return files.filter { FileManager.default.fileExists(atPath: $0) } + [name]
    }

    public init() throws {
        var api = alkucalls_api()
        var problem = ""
        for path in Self.candidates() {
            guard let error = alkucalls_load(path, &api) else { problem = ""; break }
            if problem.isEmpty { problem = String(cString: error) }
        }
        guard problem.isEmpty else { throw LoadError(description: problem) }
        self.api = api
        // In the order of their text, as the Mac offers them ("10.0.0" first).
        versions = (0..<api.version_count()).compactMap { api.version($0).map { String(cString: $0) } }.sorted()
        maxLayer = Int(api.max_layer())
    }

    public func start(_ config: CallConfig, camera: CallCamera?, onEvent: @escaping (CallEngineEvent) -> Void) -> CallMedia? {
        TgcallsMedia(engine: self, config: config, camera: camera as? TgcallsCamera, onEvent: onEvent)
    }

    public func openCamera(_ device: String?, onFailure: @escaping () -> Void) -> CallCamera? {
        guard let id = device ?? cameras().first?.id else { return nil }
        return TgcallsCamera(api: api, device: id, onFailure: onFailure)
    }

    private final class Found { var devices: [CallDevice] = [] }
    private static let add: alkucalls_device = { context, id, name in
        guard let context, let id, let name else { return }
        Unmanaged<Found>.fromOpaque(context).takeUnretainedValue().devices.append(CallDevice(id: String(cString: id), name: String(cString: name)))
    }

    public func devices(input: Bool) -> [CallDevice] {
        let found = Found()
        api.audio_devices(input ? 1 : 0, Unmanaged.passUnretained(found).toOpaque(), Self.add)
        // WebRTC's PulseAudio list starts with the default device again, as "default: <name>".
        return found.devices.filter { !$0.name.hasPrefix("default: ") }
    }

    public func cameras() -> [CallDevice] {
        let found = Found()
        api.cameras(Unmanaged.passUnretained(found).toOpaque(), Self.add)
        return found.devices
    }
}

func copyFrame(_ bgra: UnsafePointer<UInt8>?, _ width: Int32, _ height: Int32, _ stride: Int32) -> CallFrame? {
    guard let bgra, stride == width * 4 else { return nil }
    return CallFrame(pixels: Array(UnsafeBufferPointer(start: bgra, count: Int(stride) * Int(height))), width: Int(width), height: Int(height))
}

final class TgcallsCamera: CallCamera {
    /// What the C callbacks point to; kept alive by the camera.
    final class Context {
        let frames = CallFrames()
        var failed: () -> Void = {}
    }
    private let api: alkucalls_api
    private let context = Context()
    let handle: OpaquePointer
    var frames: CallFrames { context.frames }

    init?(api: alkucalls_api, device: String, onFailure: @escaping () -> Void) {
        self.api = api
        context.failed = onFailure
        guard let handle = api.camera_open(device, Unmanaged.passUnretained(context).toOpaque(), { context, bgra, width, height, stride in
            guard let context, let frame = copyFrame(bgra, width, height, stride) else { return }
            Unmanaged<Context>.fromOpaque(context).takeUnretainedValue().frames.push(frame)
        }, { context in
            guard let context else { return }
            let owner = Unmanaged<Context>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { owner.failed() }
        }) else { return nil }
        self.handle = handle
    }

    deinit { api.camera_close(handle) }
}

final class TgcallsMedia: CallMedia {
    final class Context {
        let frames = CallFrames()
        private let onEvent: (CallEngineEvent) -> Void
        /// Main queue only.
        var stopped = false
        init(_ onEvent: @escaping (CallEngineEvent) -> Void) { self.onEvent = onEvent }
        func send(_ event: CallEngineEvent) {
            DispatchQueue.main.async { if !self.stopped { self.onEvent(event) } }
        }
        static func from(_ pointer: UnsafeMutableRawPointer?) -> Context? {
            pointer.map { Unmanaged<Context>.fromOpaque($0).takeUnretainedValue() }
        }
    }
    private let api: alkucalls_api
    private let context: Context
    private var handle: OpaquePointer?
    private var camera: TgcallsCamera?
    var frames: CallFrames { context.frames }

    init?(engine: TgcallsEngine, config: CallConfig, camera: TgcallsCamera?, onEvent: @escaping (CallEngineEvent) -> Void) {
        guard config.key.count == 256 else { return nil }
        api = engine.api
        context = Context(onEvent)
        self.camera = camera
        var c = alkucalls_config()
        c.outgoing = config.outgoing ? 1 : 0
        c.allow_p2p = config.allowP2P ? 1 : 0
        c.connect_timeout = 30
        c.packet_timeout = 10
        c.test_tone = engine.testTone
        c.camera = camera?.handle
        c.context = Unmanaged.passUnretained(context).toOpaque()
        c.state = { context, state in
            let event: CallEngineEvent
            switch Int(state) {
            case Int(ALKUCALLS_CONNECTED): event = .connected
            case Int(ALKUCALLS_FAILED): event = .failed
            case Int(ALKUCALLS_RECONNECTING): event = .reconnecting
            default: event = .connecting
            }
            Context.from(context)?.send(event)
        }
        c.signal_bars = { Context.from($0)?.send(.signalBars(Int($1))) }
        c.audio_level = { Context.from($0)?.send(.audioLevel($1)) }
        c.remote_battery_low = { Context.from($0)?.send(.remoteBatteryLow($1 != 0)) }
        c.remote_media = { context, audio, video in
            let state: CallVideoState = Int(video) == Int(ALKUCALLS_VIDEO_ACTIVE) ? .active : Int(video) == Int(ALKUCALLS_VIDEO_PAUSED) ? .paused : .inactive
            Context.from(context)?.send(.remoteMedia(audio: audio != 0, video: state))
        }
        c.signaling = { context, data, length in
            guard let data else { return }
            Context.from(context)?.send(.signaling(Data(bytes: data, count: Int(length))))
        }
        c.frame = { context, bgra, width, height, stride in
            guard let frame = copyFrame(bgra, width, height, stride) else { return }
            Context.from(context)?.frames.push(frame)
        }
        // The engine copies every string before `create` returns.
        var strings: [UnsafeMutablePointer<CChar>] = []
        func text(_ value: String) -> UnsafePointer<CChar> {
            let copy = strdup(value)!
            strings.append(copy)
            return UnsafePointer(copy)
        }
        defer { strings.forEach { free($0) } }
        c.version = text(config.version)
        c.custom_parameters = text(config.customParameters)
        if let path = engine.logPath { c.log_path = text(path) }
        c.input_device = text(config.inputDevice)
        c.output_device = text(config.outputDevice)
        let servers = config.servers.map {
            alkucalls_server(id: $0.id, host: text($0.host), port: $0.port, login: text($0.login), password: text($0.password),
                             turn: $0.turn ? 1 : 0, tcp: $0.tcp ? 1 : 0)
        }
        handle = [UInt8](config.key).withUnsafeBufferPointer { key in
            servers.withUnsafeBufferPointer { servers in
                c.key = key.baseAddress
                c.servers = servers.baseAddress
                c.server_count = Int32(servers.count)
                return api.create(&c)
            }
        }
        if handle == nil { return nil }
    }

    func receiveSignaling(_ data: Data) {
        guard let handle, !data.isEmpty else { return }
        [UInt8](data).withUnsafeBufferPointer { api.receive_signaling(handle, $0.baseAddress, Int32($0.count)) }
    }

    func setMuted(_ muted: Bool) { if let handle { api.set_muted(handle, muted ? 1 : 0) } }

    func setCamera(_ camera: CallCamera?) {
        guard let handle else { return }
        let next = camera as? TgcallsCamera
        api.set_camera(handle, next?.handle)
        self.camera = next
    }

    func setDevices(input: String?, output: String?) {
        if let handle { api.set_audio_devices(handle, input, output) }
    }

    func stop() {
        guard let handle else { return }
        self.handle = nil
        context.stopped = true
        api.stop(handle)
        camera = nil
    }

    /// How strong a tone was in what the call played in the last second (`TgcallsEngine.testTone`).
    func heard(_ hertz: Double) -> Double { handle.map { api.test_level($0, hertz) } ?? 0 }

    deinit { stop() }
}
