import AlkuCore
import Foundation
import TDClient

/// Records one voice or round video message at a time and sends it. It opens the microphone (and the camera) only in
/// `start` and `resume`, which the user's press calls, and releases them before `pause`, `send` or `cancel` returns.
/// The sound lives in a private file until then (AudioTake), the pictures in memory (PictureTake).
///
///     idle → opening → recording ⇄ paused → idle
public final class RecordingController {
    public enum Kind: String { case voice, round }
    public enum Phase: Equatable { case idle, opening, recording, paused }
    public enum Failure: Equatable { case microphone(String), camera(String), noCamera, disk, encoding }

    /// Shorter recordings are dropped, as on the Mac.
    public static let shortest = 0.5

    let account: Account
    let devices: CaptureDevices
    public let files: RecordingFiles
    public private(set) var phase = Phase.idle
    public private(set) var kind = Kind.voice
    public private(set) var chatId: Int64 = 0
    /// The button no longer has to be held.
    public private(set) var locked = false
    /// Played one time only.
    public var once = false { didSet { if once != oldValue { onChange?() } } }
    /// The part that is kept, in seconds; the whole recording until it is trimmed.
    public private(set) var trim: Range<Double> = 0..<0
    /// Loudness of the last moment, 0 to 4 (ChatRecordingBlobAppearance.maxLevel).
    public private(set) var level = 0.0

    public var onChange: (() -> Void)?
    public var onFailure: ((Failure) -> Void)?
    /// A round message reached its minute: the Mac sends it then.
    public var onLimit: (() -> Void)?
    /// Recording for others to see starts (true) and ends, in a chat.
    public var onActivity: ((_ recording: Bool, Kind, Int64) -> Void)?

    private var sound: AudioTake?
    private var pictures: PictureTake?
    private var microphone: CaptureDevice?
    private var camera: CaptureDevice?
    private var gate = Gate()
    private var microphoneReady = false, cameraReady = false
    private var preview: SoundPlayer?
    private var previewPosition: Double?
    private let encoding = DispatchQueue(label: "alkugram.recording.encode", qos: .userInitiated)

    /// Lets sound and pictures into the take while it is open, and tells the time in it.
    private final class Gate {
        private let lock = NSLock()
        private var base: Double?
        private var opened = 0.0
        func open(at time: Double) { lock.withLock { base = time; opened = MediaClock.now() } }
        func shut() { lock.withLock { base = nil } }
        var isOpen: Bool { lock.withLock { base != nil } }
        var time: Double? { lock.withLock { base.map { $0 + MediaClock.now() - opened } } }
    }

    public init(account: Account, devices: CaptureDevices, files: RecordingFiles = RecordingFiles()) {
        self.account = account
        self.devices = devices
        self.files = files
    }

    deinit { release(); sound?.discard() }

    public var isActive: Bool { phase != .idle }
    /// Whether a device is open (the tests ask).
    public var isCapturing: Bool { microphone != nil || camera != nil }
    public var duration: Double { sound?.duration ?? 0 }
    public var canTrim: Bool { phase == .paused && duration >= RecordingTrim.trimmable }
    public var isTrimmed: Bool { trim.lowerBound > 0.01 || trim.upperBound < duration - 0.01 }

    // MARK: Recording

    /// Opens the devices and starts. Only for the user's press.
    @discardableResult
    public func start(_ kind: Kind, in chatId: Int64, locked: Bool) -> Bool {
        guard phase == .idle, chatId != 0 else { return false }
        if kind == .round, !devices.hasCamera { onFailure?(.noCamera); return false }
        guard let url = files.make("wav"), let sound = AudioTake(url: url) else { onFailure?(.disk); return false }
        if kind == .round {
            guard let pictures = PictureTake() else { sound.discard(); onFailure?(.encoding); return false }
            self.pictures = pictures
        }
        self.kind = kind
        self.chatId = chatId
        self.locked = locked
        self.sound = sound
        once = false
        trim = 0..<0
        return open()
    }

    private func open() -> Bool {
        guard let sound else { return false }
        phase = .opening
        microphoneReady = false
        cameraReady = kind == .voice
        level = 0
        let gate = Gate()
        self.gate = gate
        microphone = devices.openMicrophone(samples: { if gate.isOpen { sound.append($0) } }, state: { [weak self] state in
            DispatchQueue.main.async { self?.device(state, gate, camera: false) }
        })
        guard microphone != nil else { fail(.microphone("")); return false }
        if kind == .round, let pictures {
            camera = devices.openCamera(side: PictureTake.side, picture: { pictures.append($0, at: gate.time) }, state: { [weak self] state in
                DispatchQueue.main.async { self?.device(state, gate, camera: true) }
            })
            guard camera != nil else { fail(.noCamera); return false }
        }
        MediaClock.shared.add(self) { [weak self] _ in self?.tick() }
        onChange?()
        return true
    }

    private func device(_ state: CaptureState, _ gate: Gate, camera: Bool) {
        // A device of an earlier recording has nothing to say about this one.
        guard gate === self.gate, phase == .opening || phase == .recording else { return }
        switch state {
        case .ready:
            if camera { cameraReady = true } else { microphoneReady = true }
            guard phase == .opening, microphoneReady, cameraReady else { return }
            gate.open(at: duration)
            phase = .recording
            onActivity?(true, kind, chatId)
            onChange?()
        case .failed(let why):
            // What was recorded before the device went away can still be sent.
            if phase == .recording, duration >= Self.shortest { locked = true; pause() } else { discard() }
            onFailure?(camera ? .camera(why) : .microphone(why))
        }
    }

    private func fail(_ failure: Failure) {
        discard()
        onFailure?(failure)
    }

    /// Closes the devices; nothing is captured once it returns.
    private func release() {
        gate.shut()
        let was = isCapturing
        microphone?.close()
        microphone = nil
        camera?.close()
        camera = nil
        level = 0
        if was, phase == .recording { onActivity?(false, kind, chatId) }
    }

    /// Goes on without the button being held.
    public func lock() {
        guard phase == .opening || phase == .recording, !locked else { return }
        locked = true
        onChange?()
    }

    private func tick() {
        guard let sound else { return }
        if phase == .recording {
            if sound.failed { fail(.disk); return }
            level = min(4, max(Double(sound.takeLevel()) / 4000, level * 0.9))
            if kind == .round, sound.duration >= PictureTake.limit { onLimit?(); return }
        } else if phase == .paused, let preview, preview.isPlaying || preview.ended {
            if preview.ended || preview.position >= trim.upperBound {
                preview.pause()
                preview.seek(trim.lowerBound)
                previewPosition = trim.lowerBound
            } else {
                previewPosition = preview.position
            }
        }
        onChange?()
    }

    // MARK: Pause and preview

    public func pause() {
        guard phase == .recording || phase == .opening else { return }
        release()
        guard duration > 0 else { discard(); return }
        phase = .paused
        locked = true
        sound?.seal()
        trim = 0..<duration
        previewPosition = 0
        onChange?()
    }

    /// Records on. A trimmed recording first loses what was cut off (the host asks before).
    @discardableResult
    public func resume() -> Bool {
        guard phase == .paused, let sound else { return false }
        stopPreview()
        if isTrimmed {
            guard sound.crop(to: trim) else { fail(.disk); return false }
            pictures?.crop(to: trim)
        }
        guard kind == .voice || duration < PictureTake.limit else { onChange?(); return false }
        return open()
    }

    /// `applied`: the handle was let go, and the preview starts at the new beginning.
    public func setTrim(_ range: Range<Double>, applied: Bool) {
        guard canTrim, range.lowerBound >= 0, range.upperBound <= duration + 0.001, range.upperBound > range.lowerBound else { return }
        trim = range.lowerBound..<min(duration, range.upperBound)
        preview?.pause()
        if applied { preview?.seek(trim.lowerBound); previewPosition = trim.lowerBound }
        onChange?()
    }

    public var isPreviewing: Bool { preview?.isPlaying ?? false }
    public var position: Double { min(trim.upperBound, max(trim.lowerBound, previewPosition ?? trim.lowerBound)) }

    public func togglePreview() {
        guard phase == .paused, let sound else { return }
        if preview == nil {
            preview = SoundPlayer(path: sound.url.path)
            preview?.seek(position)
        }
        if isPreviewing { preview?.pause() } else { preview?.play() }
        onChange?()
    }

    public func seek(to time: Double) {
        guard phase == .paused else { return }
        previewPosition = min(trim.upperBound, max(trim.lowerBound, time))
        preview?.seek(position)
        onChange?()
    }

    private func stopPreview() {
        preview?.pause()
        preview = nil
        previewPosition = nil
    }

    /// The recorder's picture: the camera's last one, or the recording's at the preview's place.
    public func picture(after serial: Int) -> (serial: Int, pixels: [UInt8])? {
        guard kind == .round, let pictures else { return nil }
        if phase == .paused {
            let next = -2 - Int(position * 30)
            return next == serial ? nil : pictures.picture(at: position).map { (next, $0) }
        }
        return pictures.latest(after: serial)
    }

    public func waveform(count: Int) -> [UInt8] { sound?.waveform(count: count) ?? [] }
    public func thumbnail(at time: Double) -> [UInt8]? { pictures?.picture(at: time) }

    // MARK: The end

    /// Throws the recording away.
    public func cancel() {
        guard isActive else { return }
        discard()
    }

    private func discard() {
        release()
        stopPreview()
        MediaClock.shared.remove(self)
        phase = .idle
        sound?.discard()
        sound = nil
        pictures = nil
        locked = false
        onChange?()
    }

    /// Stops, encodes in the background and sends with `options`. False when there was too little to send.
    @discardableResult
    public func send(options: @autoclosure () -> SendOptions) -> Bool {
        guard isActive, let sound else { return false }
        let wasPaused = phase == .paused
        release()
        let range = wasPaused ? trim : 0..<duration
        guard range.upperBound - range.lowerBound >= Self.shortest, let out = files.make(kind == .voice ? "ogg" : "mp4") else { discard(); return false }
        let kind = kind, chatId = chatId, once = once, pictures = pictures, options = options()
        let length = range.upperBound - range.lowerBound
        stopPreview()
        MediaClock.shared.remove(self)
        phase = .idle
        self.sound = nil
        self.pictures = nil
        locked = false
        onChange?()
        files.sending(out.path, message: 0)
        encoding.async { [weak self] in
            var content: [String: Any]?
            if kind == .voice {
                if sound.encodeVoice(range, to: out) {
                    content = Account.voiceContent(path: out.path, duration: length, waveform: VoiceWaveform.pack(sound.waveform(range)), once: once)
                }
            } else if let pictures, pictures.encode(range, sound: sound, to: out) {
                var small: (String, Int)?
                if let thumbnail = pictures.thumbnail(at: range.lowerBound) {
                    let path = out.path + ".jpg"
                    if FileManager.default.createFile(atPath: path, contents: thumbnail.data, attributes: [.posixPermissions: 0o600]) { small = (path, thumbnail.side) }
                }
                content = Account.videoNoteContent(path: out.path, duration: length, side: PictureTake.side, thumbnail: small, once: once)
            }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: out.path)
            sound.discard()
            DispatchQueue.main.async {
                guard let self else { try? FileManager.default.removeItem(at: out); return }
                guard let content else {
                    self.files.remove(out.path)
                    self.onFailure?(.encoding)
                    return
                }
                self.account.send(content: content, to: chatId, options: options) { [files = self.files] result in
                    switch result {
                    case .success(let message): files.sending(out.path, message: message.int("id") ?? 0)
                    case .failure: files.remove(out.path)
                    }
                }
            }
        }
        return true
    }
}
