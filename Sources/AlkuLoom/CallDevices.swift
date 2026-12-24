import AlkuCalls
import AlkuTheme
import CAlkuMedia
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// The microphone, the speaker and the camera of calls (Settings ▸ General ▸ Calls, the Mac's calls.settings.loom), kept
/// on this device by the names PulseAudio and the camera's path give them. The page's level opens the chosen microphone and
/// its preview the camera, only while the page is on screen, and only where `capture` is set: silent runs have none.
public final class CallDevices {
    public enum Kind: String, CaseIterable { case input, output, camera }
    public struct Device: Equatable {
        public var id: String
        public var title: String
        public var isDefault: Bool
        public init(id: String, title: String, isDefault: Bool = false) { self.id = id; self.title = title; self.isDefault = isDefault }
    }
    public typealias Found = [Kind: [Device]]

    private let settings: LocalSettings
    /// Lists what is there. Called on a queue of its own.
    private let list: () -> Found
    /// Opens what the page shows; nil opens nothing.
    public var capture: CaptureDevices?
    /// The user chose another device (nil id: the system's).
    public var onChoose: ((Kind) -> Void)?
    public private(set) var found: Found?
    private let queue = DispatchQueue(label: "alkugram.call.devices")
    private var isListing = false
    private var emitters: [UUID: (Value) -> Void] = [:]
    private var timer: Timer?
    /// The page's open microphone and who watches its level.
    private var microphone: CaptureDevice?
    private var opened = 0
    private var previews: [Preview] { shown.compactMap(\.value) }
    private struct Weak { weak var value: Preview? }
    private var shown: [Weak] = []
    /// A call or the lock took the devices: the open page stays quiet until it is opened again.
    private var isSilenced = false

    public init(settings: LocalSettings, list: @escaping () -> Found = CallDevices.system) {
        self.settings = settings
        self.list = list
    }

    /// PulseAudio (or PipeWire's Pulse server) and V4L2.
    public static func system() -> Found {
        final class Box { var devices: [Device] = [] }
        func devices(_ ask: (UnsafeMutableRawPointer, @escaping am_device) -> Void) -> [Device] {
            let box = Box()
            ask(Unmanaged.passUnretained(box).toOpaque()) { user, id, name, standard in
                guard let user, let id, let name else { return }
                Unmanaged<Box>.fromOpaque(user).takeUnretainedValue().devices.append(Device(id: String(cString: id), title: String(cString: name), isDefault: standard != 0))
            }
            return box.devices
        }
        return [.input: devices { am_audio_devices(1, 1500, $0, $1) }, .output: devices { am_audio_devices(0, 1500, $0, $1) }, .camera: devices { am_cameras(0, $0, $1) }]
    }

    // MARK: The choice

    /// The chosen device's id; "" for the system's.
    public func chosen(_ kind: Kind) -> String { settings.string("calls." + kind.rawValue) ?? "" }

    /// The chosen device when it is there now; "" otherwise, so a call falls back to the system's own.
    public func active(_ kind: Kind) -> String {
        let id = chosen(kind)
        guard let list = found?[kind] else { return id }
        return list.contains { $0.id == id } ? id : ""
    }

    public func choose(_ kind: Kind, _ id: String) {
        guard id != chosen(kind) else { return }
        settings.set("calls." + kind.rawValue, id.isEmpty ? nil : id)
        publish()
        onChoose?(kind)
    }

    // WebRTC numbers the sound devices and calls them by their titles, at most 127 bytes of them; cameras go by their
    // place on the bus or their name.
    private static func same(_ title: String, _ name: String) -> Bool { title.utf8.prefix(127).elementsEqual(name.utf8.prefix(127)) }

    /// What the call engine calls the chosen device; "" for the system's.
    public func engineId(_ kind: Kind, in engine: CallEngine) -> String {
        let id = active(kind)
        guard !id.isEmpty else { return "" }
        guard let title = found?[kind]?.first(where: { $0.id == id })?.title else { return "" }
        return (kind == .camera ? engine.cameras() : engine.devices(input: kind == .input)).first { Self.same(title, $0.name) }?.id ?? ""
    }

    /// The user picked one of the engine's devices in a call's own menu: kept for the next calls as well.
    public func choose(_ kind: Kind, engineId id: String, in engine: CallEngine) {
        let name = (kind == .camera ? engine.cameras() : engine.devices(input: kind == .input)).first { $0.id == id }?.name
        guard let name, !id.isEmpty else { choose(kind, ""); return }
        if let device = found?[kind]?.first(where: { Self.same($0.title, name) }) { choose(kind, device.id) }
    }

    // MARK: Listing

    public func refresh() {
        guard !isListing else { return }
        isListing = true
        let list = list
        queue.async { [weak self] in
            let found = list()
            DispatchQueue.main.async {
                guard let self else { return }
                self.isListing = false
                guard found != self.found else { return }
                self.found = found
                self.publish()
            }
        }
    }

    private func publish() {
        guard !emitters.isEmpty else { return }
        for emit in emitters.values { emit(value()) }
        LoomTransaction.flush()
    }

    func value() -> Value {
        guard let found else { return .null }
        func devices(_ kind: Kind) -> Value {
            .list((found[kind] ?? []).map { .record(["id": .string($0.id), "title": .string($0.title), "isConnected": .bool(true), "isSuspended": .bool(false)]) })
        }
        func standard(_ kind: Kind) -> Value { found[kind].flatMap { list in (list.first(where: \.isDefault) ?? list.first).map { .string($0.id) } } ?? .null }
        // A device that is not there now leaves the page on the system's; the choice waits for it.
        func chosen(_ kind: Kind) -> Value { active(kind).isEmpty ? .null : .string(active(kind)) }
        return .record(["camera": devices(.camera), "input": devices(.input), "output": devices(.output), "defaultCamera": standard(.camera), "defaultInput": standard(.input),
                        "selected": .record(["camera": chosen(.camera), "input": chosen(.input), "output": chosen(.output)])])
    }

    // MARK: The page

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("calls.devices") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.isSilenced = false
            self.emitters[id] = emit
            emit(self.value())
            self.refresh()
            // A headset that is plugged in shows up while the page is open.
            if self.timer == nil { self.timer = .scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() } }
            return { [weak self] in
                self?.emitters[id] = nil
                if self?.emitters.isEmpty == true { self?.timer?.invalidate(); self?.timer = nil }
            }
        }
        libraries.implementSource("calls.captionState") { _, _, emit in emit(.record(["available": .bool(false), "enabled": .bool(false)])); return {} }
        libraries.implementSource("calls.inputLevel") { [weak self] args, _, emit in
            emit(.int(0))
            guard let self, let device = args.first?.asString, !device.isEmpty else { return {} }
            return self.listen(device, emit)
        }
        for name in ["requestAccess", "setCaptions"] { libraries.implementAction("calls." + name) { _, call in call.reply() } }
        libraries.implementAction("calls.setDevice") { [weak self] args, call in
            if args.count == 2, let kind = Kind(rawValue: args[0].text) { self?.choose(kind, args[1].isNull ? "" : args[1].text) }
            call.reply()
        }
    }

    /// The level of a microphone, 0 to 36 as the page draws it, until the page goes.
    private func listen(_ device: String, _ emit: @escaping (Value) -> Void) -> () -> Void {
        guard let capture, !isSilenced else { return {} }
        microphone?.close()
        opened += 1
        let mine = opened
        final class Meter { var peak = 0.0, last = 0 }
        let meter = Meter()
        // Only the loudest sample of each piece is looked at; no sound is kept.
        microphone = capture.openMicrophone(device, samples: { samples in
            let loudest = samples.reduce(0) { max($0, abs(Int($1))) }
            meter.peak = max(Double(loudest) / 32768, meter.peak * 0.9)
            let level = min(36, Int(36 * meter.peak))
            guard level != meter.last else { return }
            meter.last = level
            DispatchQueue.main.async { [weak self] in
                guard let self, self.opened == mine, self.microphone != nil else { return }
                emit(.int(level))
                LoomTransaction.flush()
            }
        }, state: { _ in })
        return { [weak self] in
            guard let self, self.opened == mine else { return }
            self.microphone?.close()
            self.microphone = nil
        }
    }

    /// Lets go of the microphone and the camera: a call began, or the window was locked.
    public func silence() {
        guard microphone != nil || previews.contains(where: \.isOpen) else { return }
        isSilenced = true
        microphone?.close()
        microphone = nil
        for preview in previews { preview.close() }
    }

    public var isListening: Bool { microphone != nil }

    /// For `LoomView.media`: `camera:<id>`.
    public func control(_ element: Element) -> LoomNativeControl? {
        guard element.style.image.hasPrefix("camera:") else { return nil }
        let preview = Preview(isSilenced ? nil : capture)
        shown = shown.filter { $0.value != nil } + [Weak(value: preview)]
        return preview
    }

    /// The camera's picture, mirrored as in a mirror, while its view is in a window.
    final class Preview: LoomNativeControl {
        final class Holder: LoomCoreView {
            let picture = LoomCALayer()
            var onWindow: ((Bool) -> Void)?
            override init(frame: CGRect) {
                super.init(frame: frame)
                layer?.masksToBounds = true
                layer?.addSublayer(picture)
                picture.contentsGravity = .resizeAspectFill
            }
            required init?(coder: NSCoder) { nil }
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                onWindow?(window != nil)
            }
            override func layout() {
                super.layout()
                LoomCATransaction.begin()
                LoomCATransaction.setDisableActions(true)
                picture.frame = bounds
                LoomCATransaction.commit()
            }
        }
        static let side = 480
        let holder = Holder(frame: .zero)
        var view: LoomPlatformView { holder }
        private let capture: CaptureDevices?
        private var device: CaptureDevice?
        private var name = ""
        private var serial = 0
        var isOpen: Bool { device != nil }

        init(_ capture: CaptureDevices?) {
            self.capture = capture
            holder.onWindow = { [weak self] here in if here { self?.open() } else { self?.close() } }
        }

        func update(_ element: Element, theme: LoomTheme, animated: Bool) {
            holder.layer?.cornerRadius = element.style.cornerRadius
            holder.layer?.backgroundColor = theme.color(ColorRef("grayForeground"), default: "text")
            let name = String(element.style.image.dropFirst("camera:".count))
            guard name != self.name else { return }
            self.name = name
            open()
        }

        private func open() {
            close()
            guard let capture, !name.isEmpty, holder.window != nil else { return }
            serial += 1
            let mine = serial, side = Self.side
            device = capture.openCamera(name, side: side, picture: { [weak self] pixels in
                var mirrored = [UInt8](repeating: 0, count: side * side * 4)
                pixels.withMemoryRebound(to: UInt32.self) { from in
                    mirrored.withUnsafeMutableBytes { bytes in
                        let to = bytes.bindMemory(to: UInt32.self)
                        for y in 0..<side { for x in 0..<side { to[y * side + side - 1 - x] = from[y * side + x] } }
                    }
                }
                guard let image = LoomCGImage.bgra(mirrored, width: side, height: side) else { return }
                DispatchQueue.main.async {
                    guard let self, self.serial == mine, self.device != nil else { return }
                    LoomCATransaction.begin()
                    LoomCATransaction.setDisableActions(true)
                    self.holder.picture.contents = image
                    LoomCATransaction.commit()
                    LoomTransaction.flush()
                }
            }, state: { _ in })
        }

        func close() {
            serial += 1
            device?.close()
            device = nil
            holder.picture.contents = nil
        }

        deinit { device?.close() }
    }
}

public extension CallDevices {
    /// `icon.callLevelOn` and `icon.callLevelOff`, which the Mac draws in code: 4×12 capsules.
    static func levelBar(_ c: RGBA, _ scale: Double) -> LoomCGImage? {
        let w = Int(4 * scale), h = Int(12 * scale), r = Double(w) / 2
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let dx = Double(x) + 0.5 - r, py = Double(y) + 0.5, dy = py < r ? py - r : py > Double(h) - r ? py - (Double(h) - r) : 0
                let a = max(0, min(1, r - (dx * dx + dy * dy).squareRoot() + 0.5)) * c.a
                for (i, v) in [c.b, c.g, c.r, 1].enumerated() { pixels[(y * w + x) * 4 + i] = UInt8(v * a * 255) }
            }
        }
        return LoomCGImage.bgra(pixels, width: w, height: h)
    }

    /// Invented devices for the demo.
    static func demo() -> Found {
        [.input: [Device(id: "mic", title: "Built-in Audio Analog Stereo", isDefault: true), Device(id: "headset", title: "WH-1000XM5")],
         .output: [Device(id: "speakers", title: "Built-in Audio Analog Stereo", isDefault: true), Device(id: "headphones", title: "WH-1000XM5")],
         .camera: [Device(id: "camera", title: "Integrated Camera", isDefault: true)]]
    }
}
