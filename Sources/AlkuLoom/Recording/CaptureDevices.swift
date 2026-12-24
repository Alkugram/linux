import CAlkuMedia
import Foundation

/// A device that is open. `close` releases it before it returns: no sound or picture comes after.
public protocol CaptureDevice: AnyObject {
    func close()
}

public enum CaptureState: Equatable {
    case ready
    case failed(String)
}

/// The microphone and the camera, which the tests replace. Callbacks come on the device's own thread.
public protocol CaptureDevices: AnyObject {
    func openMicrophone(samples: @escaping (UnsafeBufferPointer<Int16>) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice?
    /// Square BGRA pictures of side × side points. The buffer is the device's: copy what you keep.
    func openCamera(side: Int, picture: @escaping (UnsafeBufferPointer<UInt8>) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice?
    /// Whole BGRA pictures (with their width and height) for a photo; the buffer is the device's.
    func openPhotoCamera(picture: @escaping (UnsafeBufferPointer<UInt8>, Int, Int) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice?
    var hasCamera: Bool { get }
    /// The same from a device that is named: a PulseAudio source, a camera's path (Settings ▸ General ▸ Calls).
    func openMicrophone(_ device: String, samples: @escaping (UnsafeBufferPointer<Int16>) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice?
    func openCamera(_ device: String, side: Int, picture: @escaping (UnsafeBufferPointer<UInt8>) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice?
}

public extension CaptureDevices {
    func openMicrophone(_ device: String, samples: @escaping (UnsafeBufferPointer<Int16>) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice? {
        openMicrophone(samples: samples, state: state)
    }
    func openCamera(_ device: String, side: Int, picture: @escaping (UnsafeBufferPointer<UInt8>) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice? {
        openCamera(side: side, picture: picture, state: state)
    }
}

/// PulseAudio (or PipeWire's Pulse server) and V4L2.
public final class SystemCaptureDevices: CaptureDevices {
    /// The microphone and the camera calls use ("" and nil: the default ones).
    public var microphone: () -> String = { "" }
    public var camera: () -> String? = { nil }

    public init() {}

    public func openMicrophone(samples: @escaping (UnsafeBufferPointer<Int16>) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice? {
        PulseMicrophone(source: microphone(), samples: samples, state: state)
    }

    public func openCamera(side: Int, picture: @escaping (UnsafeBufferPointer<UInt8>) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice? {
        guard let device = cameraPath else { return nil }
        return V4LCamera(device: device, side: side, picture: { data, _, _ in picture(data) }, state: state)
    }

    public func openPhotoCamera(picture: @escaping (UnsafeBufferPointer<UInt8>, Int, Int) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice? {
        guard let device = cameraPath else { return nil }
        return V4LCamera(device: device, side: nil, picture: picture, state: state)
    }

    public func openMicrophone(_ device: String, samples: @escaping (UnsafeBufferPointer<Int16>) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice? {
        PulseMicrophone(source: device, samples: samples, state: state)
    }

    public func openCamera(_ device: String, side: Int, picture: @escaping (UnsafeBufferPointer<UInt8>) -> Void, state: @escaping (CaptureState) -> Void) -> CaptureDevice? {
        device.hasPrefix("/dev/video") ? V4LCamera(device: device, side: side, picture: { data, _, _ in picture(data) }, state: state) : nil
    }

    public var hasCamera: Bool { cameraPath != nil }

    private var cameraPath: String? {
        if let chosen = camera(), chosen.hasPrefix("/dev/video") { return chosen }
        var path = [CChar](repeating: 0, count: 64)
        guard am_camera_find(&path, 64) == 0 else { return nil }
        return String(cString: path)
    }
}

final class PulseMicrophone: CaptureDevice {
    private final class Callbacks {
        let samples: (UnsafeBufferPointer<Int16>) -> Void
        let state: (CaptureState) -> Void
        init(samples: @escaping (UnsafeBufferPointer<Int16>) -> Void, state: @escaping (CaptureState) -> Void) {
            self.samples = samples
            self.state = state
        }
    }

    private var mic: OpaquePointer?
    private let callbacks: Callbacks

    init?(source: String, samples: @escaping (UnsafeBufferPointer<Int16>) -> Void, state: @escaping (CaptureState) -> Void) {
        callbacks = Callbacks(samples: samples, state: state)
        mic = am_mic_open(source, { user, data, count in
            guard let user, let data else { return }
            Unmanaged<Callbacks>.fromOpaque(user).takeUnretainedValue().samples(UnsafeBufferPointer(start: data, count: Int(count)))
        }, { user, state, message in
            guard let user else { return }
            Unmanaged<Callbacks>.fromOpaque(user).takeUnretainedValue().state(state > 0 ? .ready : .failed(message.map { String(cString: $0) } ?? ""))
        }, Unmanaged.passUnretained(callbacks).toOpaque())
        if mic == nil { return nil }
    }

    func close() {
        guard let mic else { return }
        self.mic = nil
        am_mic_close(mic)
    }

    deinit { close() }
}

final class V4LCamera: CaptureDevice {
    private let lock = NSLock()
    private var stopping = false
    private let done = DispatchSemaphore(value: 0)
    private var closed = false

    /// Square pictures of `side`, or whole ones for a photo.
    init(device: String, side: Int?, picture: @escaping (UnsafeBufferPointer<UInt8>, Int, Int) -> Void, state: @escaping (CaptureState) -> Void) {
        // The thread keeps `self` until the camera is closed.
        let thread = Thread { [self] in
            defer { done.signal() }
            var error = [CChar](repeating: 0, count: 200)
            guard let camera = side == nil ? am_camera_open_photo(device, 1280, 720, &error, 200) : am_camera_open(device, &error, 200) else { state(.failed(String(cString: error))); return }
            defer { am_camera_close(camera) }
            var width = Int32(side ?? 0), height = width
            if side == nil { am_camera_size(camera, &width, &height) }
            guard width > 0, height > 0, width <= 8192, height <= 8192 else { state(.failed("the camera gives no picture")); return }
            let size = Int(width) * Int(height) * 4
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
            defer { buffer.deallocate() }
            var first = true, empty = 0
            while !lock.withLock({ stopping }) {
                let result = am_camera_read_photo(camera, 50, width, height, buffer)
                if result < 0 { state(.failed("the camera was disconnected")); return }
                if result == 0 {
                    empty += 1
                    // Ten seconds without a picture: another program has it, or it hangs.
                    if empty > 200 { state(.failed("the camera gives no picture")); return }
                    continue
                }
                empty = 0
                if first { first = false; state(.ready) }
                if !lock.withLock({ stopping }) { picture(UnsafeBufferPointer(start: buffer, count: size), Int(width), Int(height)) }
            }
        }
        thread.stackSize = 1 << 21
        thread.start()
    }

    func close() {
        guard !lock.withLock({ defer { stopping = true; closed = true }; return closed }) else { return }
        done.wait() // at most one picture's wait
    }
}
