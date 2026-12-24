import AlkuCore
import Foundation

/// A microphone and a camera that are not there, for tests, demo shots and the container: the microphone hears a tone
/// that swells and fades, the camera sees a slowly turning colour field. No device is opened.
public final class ScriptedCapture: CaptureDevices {
    public var hasCamera = true
    /// What the next open answers instead of working.
    public var microphoneProblem: String?, cameraProblem: String?
    /// How many of each are open, and how often they were opened.
    public private(set) var openMicrophones = 0, openCameras = 0, opens = 0
    /// The camera looks at this QR code.
    public var code: QRCode?
    /// Sound comes this much faster than time.
    public var speed = 1.0

    public init() {}

    private final class Device: CaptureDevice {
        let lock = NSRecursiveLock()
        var timer: DispatchSourceTimer?
        var onClose: (() -> Void)?

        init(every: Double, onClose: @escaping () -> Void, _ body: @escaping () -> Void) {
            self.onClose = onClose
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "alkugram.capture.scripted"))
            timer.schedule(deadline: .now(), repeating: every)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                self.lock.withLock { if self.timer != nil { body() } }
            }
            self.timer = timer
            timer.resume()
        }

        func close() {
            lock.withLock { timer?.cancel(); timer = nil }
            onClose?()
            onClose = nil
        }

        deinit { timer?.cancel() }
    }

    public func openMicrophone(samples: @escaping (UnsafeBufferPointer<Int16>) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice? {
        opens += 1
        if let microphoneProblem { state(.failed(microphoneProblem)) }
        openMicrophones += 1
        var at = 0, told = false
        let failed = microphoneProblem != nil, count = Int(960 * speed)
        return Device(every: 0.02, onClose: { [weak self] in self?.openMicrophones -= 1 }) {
            if failed { return }
            if !told { told = true; state(.ready) }
            let part = (0..<count).map { i -> Int16 in
                let t = Double(at + i) / 48000
                return Int16((0.25 + 0.75 * abs(sin(t * 2.1) * sin(t * 5.3))) * 15000 * sin(2 * .pi * 440 * t))
            }
            at += count
            part.withUnsafeBufferPointer(samples)
        }
    }

    public func openCamera(side: Int, picture: @escaping (UnsafeBufferPointer<UInt8>) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice? {
        open(width: side, height: side, picture: { data, _, _ in picture(data) }, state: state)
    }

    public func openPhotoCamera(picture: @escaping (UnsafeBufferPointer<UInt8>, Int, Int) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice? {
        open(width: 640, height: 480, picture: picture, state: state)
    }

    private func open(width: Int, height: Int, picture: @escaping (UnsafeBufferPointer<UInt8>, Int, Int) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice? {
        guard hasCamera else { return nil }
        opens += 1
        if let cameraProblem { state(.failed(cameraProblem)) }
        openCameras += 1
        var at = 0
        let failed = cameraProblem != nil, code = code
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        return Device(every: 1 / 15, onClose: { [weak self] in self?.openCameras -= 1 }) {
            if failed { return }
            if at == 0 { state(.ready) }
            pixels.withUnsafeMutableBufferPointer { p in
                for y in 0..<height {
                    for x in 0..<width {
                        let i = (y * width + x) * 4
                        p[i] = UInt8(truncatingIfNeeded: 90 + x * 120 / width)
                        p[i + 1] = UInt8(truncatingIfNeeded: 60 + y * 120 / height)
                        p[i + 2] = UInt8(truncatingIfNeeded: 80 + abs((at * 4 + x + y) % 240 - 120))
                    }
                }
                if let code {
                    // Six points a module, white around it.
                    let side = (code.size + 8) * 6, left = (width - side) / 2, top = (height - side) / 2
                    for y in 0..<side { for x in 0..<side {
                        let (cx, cy) = (x / 6 - 4, y / 6 - 4), dark = cx >= 0 && cy >= 0 && cx < code.size && cy < code.size && code[cx, cy]
                        for c in 0..<3 { p[((top + y) * width + left + x) * 4 + c] = dark ? 20 : 245 }
                    } }
                }
                picture(UnsafeBufferPointer(p), width, height)
            }
            at += 1
        }
    }
}
