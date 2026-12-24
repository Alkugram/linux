import CAlkuCalls
import Foundation

/// Group calls of tgcalls, from the same library as `TgcallsEngine`. Fails with a library built before they were added.
public final class TgcallsGroupEngine: GroupCallEngine {
    let api: alkucalls_group_api
    public var logPath: String?
    public var testTone = 0.0
    public var encrypts: Bool { api.create_encrypted != nil }

    public init() throws {
        var api = alkucalls_group_api()
        var problem = ""
        for path in TgcallsEngine.candidates() {
            guard let error = alkucalls_load_group(path, &api) else { problem = ""; break }
            if problem.isEmpty { problem = String(cString: error) }
        }
        guard problem.isEmpty else { throw TgcallsEngine.LoadError(description: problem) }
        self.api = api
    }

    public func startGroup(_ config: GroupCallConfig, onEvent: @escaping (GroupCallEngineEvent) -> Void) -> GroupCallMedia? {
        TgcallsGroupMedia(engine: self, config: config, onEvent: onEvent)
    }
}

final class TgcallsGroupMedia: GroupCallMedia {
    final class Context {
        private let onEvent: (GroupCallEngineEvent) -> Void
        let crypt: ((GroupCallFrame) -> Data?)?
        /// Main queue only.
        var stopped = false
        init(_ onEvent: @escaping (GroupCallEngineEvent) -> Void, crypt: ((GroupCallFrame) -> Data?)?) {
            self.onEvent = onEvent
            self.crypt = crypt
        }
        func send(_ event: GroupCallEngineEvent) {
            DispatchQueue.main.async { if !self.stopped { self.onEvent(event) } }
        }
        static func from(_ pointer: UnsafeMutableRawPointer?) -> Context? {
            pointer.map { Unmanaged<Context>.fromOpaque($0).takeUnretainedValue() }
        }
    }
    private let api: alkucalls_group_api
    private let context: Context
    private var handle: OpaquePointer?
    private var camera: TgcallsCamera?
    private var outputs: [String: (handle: OpaquePointer, frames: CallFrames)] = [:]

    init?(engine: TgcallsGroupEngine, config: GroupCallConfig, onEvent: @escaping (GroupCallEngineEvent) -> Void) {
        api = engine.api
        context = Context(onEvent, crypt: config.crypt)
        if config.crypt != nil, !engine.encrypts { return nil }
        var c = alkucalls_group_config()
        c.custom = config.customEngine ? 1 : 0
        c.noise_suppression = config.noiseSuppression ? 1 : 0
        c.test_tone = engine.testTone
        c.context = Unmanaged.passUnretained(context).toOpaque()
        c.payload = { context, source, json in
            guard let json else { return }
            Context.from(context)?.send(.payload(source: source, json: String(cString: json)))
        }
        c.network = { Context.from($0)?.send(.network(connected: $1 != 0)) }
        c.levels = { context, levels, count in
            guard let levels else { return }
            Context.from(context)?.send(.levels((0..<Int(count)).map {
                GroupCallLevel(source: levels[$0].source, level: levels[$0].level, voice: levels[$0].voice != 0)
            }))
        }
        c.unknown = { context, request, sources, count in
            guard let sources else { return }
            Context.from(context)?.send(.unknown(request: Int(request), sources: Array(UnsafeBufferPointer(start: sources, count: Int(count)))))
        }
        handle = config.inputDevice.withCString { input in
            config.outputDevice.withCString { output in
                (engine.logPath ?? "").withCString { log in
                    c.input_device = input
                    c.output_device = output
                    c.log_path = log
                    guard config.crypt != nil, let create = api.create_encrypted else { return api.create(&c) }
                    return create(&c) { context, encrypt, user, prefix, data, size, out, capacity in
                        guard let crypt = Context.from(context)?.crypt, let data, let out, size > 0 else { return 0 }
                        let frame = GroupCallFrame(data: Data(bytes: data, count: Int(size)), encrypts: encrypt != 0, userId: user, prefix: Int(prefix))
                        guard let result = crypt(frame), result.count <= Int(capacity) else { return 0 }
                        result.copyBytes(to: out, count: result.count)
                        return Int32(result.count)
                    }
                }
            }
        }
        if handle == nil { return nil }
    }

    func requestPayload() { if let handle { api.emit_payload(handle) } }
    func join(_ response: String) { if let handle { api.join(handle, response) } }
    func describe(request: Int, _ people: [(source: UInt32, peerId: Int64)]) {
        guard let handle else { return }
        api.describe(handle, Int32(request), people.map(\.source), people.map(\.peerId), Int32(people.count))
    }
    func setMuted(_ muted: Bool) { if let handle { api.set_muted(handle, muted ? 1 : 0) } }
    func setNoiseSuppression(_ on: Bool) { if let handle { api.set_noise_suppression(handle, on ? 1 : 0) } }
    func setCamera(_ camera: CallCamera?) {
        guard let handle else { return }
        let next = camera as? TgcallsCamera
        api.set_camera(handle, next?.handle)
        self.camera = next
    }
    func setDevices(input: String?, output: String?) { if let handle { api.set_audio_devices(handle, input, output) } }
    func setVolume(source: UInt32, _ volume: Double) { if let handle { api.set_volume(handle, source, volume) } }

    func requestVideos(_ videos: [GroupVideoRequest]) {
        guard let handle else { return }
        // The engine copies all of it before the call returns.
        var strings: [UnsafeMutablePointer<CChar>] = [], ids: [UnsafeMutablePointer<UInt32>] = [], groups: [UnsafeMutablePointer<alkucalls_group_sources>] = []
        defer { strings.forEach { free($0) }; ids.forEach { $0.deallocate() }; groups.forEach { $0.deallocate() } }
        func text(_ value: String) -> UnsafePointer<CChar> { strings.append(strdup(value)!); return UnsafePointer(strings.last!) }
        let list = videos.map { video -> alkucalls_group_video in
            let sources = UnsafeMutablePointer<alkucalls_group_sources>.allocate(capacity: max(1, video.sources.count))
            groups.append(sources)
            for (index, group) in video.sources.enumerated() {
                let copy = UnsafeMutablePointer<UInt32>.allocate(capacity: max(1, group.ids.count))
                ids.append(copy)
                for (i, id) in group.ids.enumerated() { copy[i] = id }
                sources[index] = alkucalls_group_sources(semantics: text(group.semantics), sources: copy, count: Int32(group.ids.count))
            }
            return alkucalls_group_video(audio_source: video.audioSource, user: video.peerId, endpoint: text(video.endpoint), groups: sources,
                                         group_count: Int32(video.sources.count), min_quality: Int32(video.minimum.rawValue), max_quality: Int32(video.maximum.rawValue))
        }
        api.request_videos(handle, list, Int32(list.count))
    }

    func frames(endpoint: String) -> CallFrames {
        if let output = outputs[endpoint] { return output.frames }
        let frames = CallFrames()
        guard let handle else { return frames }
        // `outputs` keeps the frames alive as long as the C side may call back.
        let output = api.output_open(handle, endpoint, Unmanaged.passUnretained(frames).toOpaque()) { context, bgra, width, height, stride in
            guard let context, let frame = copyFrame(bgra, width, height, stride) else { return }
            Unmanaged<CallFrames>.fromOpaque(context).takeUnretainedValue().push(frame)
        }
        if let output { outputs[endpoint] = (output, frames) }
        return frames
    }
    func closeFrames(endpoint: String) {
        if let output = outputs.removeValue(forKey: endpoint) { api.output_close(output.handle) }
    }

    func stop() {
        guard let handle else { return }
        self.handle = nil
        context.stopped = true
        outputs.values.forEach { api.output_close($0.handle) }
        outputs = [:]
        api.stop(handle)
        camera = nil
    }

    /// Whether the microphone is open.
    var microphone: Bool { handle.map { api.test_microphone($0) != 0 } ?? false }

    deinit { stop() }
}
