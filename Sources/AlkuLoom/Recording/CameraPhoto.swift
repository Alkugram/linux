import CAlkuMedia
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// A photo from the camera for the attach menu (the Mac's IKPictureTaker): the camera is open only between `open` and the
/// photo, an error or `close`.
public final class CameraPhoto {
    public enum Phase: Equatable { case opening, live, taken, failed(String), missing, closed }
    public struct Picture {
        public var pixels: [UInt8], width: Int, height: Int
    }

    public private(set) var phase = Phase.closed { didSet { if phase != oldValue { onChange?() } } }
    public var onChange: (() -> Void)?
    private let devices: CaptureDevices
    private var device: CaptureDevice?
    private let lock = NSLock()
    private var last: Picture?, serial = 0, turn = 0

    public init(devices: CaptureDevices) { self.devices = devices }

    public func open() {
        close()
        turn += 1
        let mine = turn
        lock.withLock { last = nil }
        phase = .opening
        device = devices.openPhotoCamera(picture: { [weak self] data, width, height in
            guard let self else { return }
            let pixels = Array(data)
            self.lock.withLock { self.last = Picture(pixels: pixels, width: width, height: height); self.serial += 1 }
        }, state: { [weak self] state in
            DispatchQueue.main.async {
                guard let self, mine == self.turn, self.phase == .opening || self.phase == .live else { return }
                switch state {
                case .ready: self.phase = .live
                case let .failed(why): self.release(); self.phase = .failed(why)
                }
            }
        })
        if device == nil { phase = .missing }
    }

    /// Keeps the last picture and lets the camera go.
    public func take() {
        guard phase == .live, lock.withLock({ last != nil }) else { return }
        release()
        phase = .taken
    }

    public func close() {
        release()
        phase = .closed
    }

    /// A camera that is held elsewhere waits: `close` returns only when it is released.
    private func release() {
        device?.close()
        device = nil
    }

    deinit { device?.close() }

    /// The last picture when it is a newer one.
    public func picture(after known: Int) -> (serial: Int, picture: Picture)? {
        lock.withLock { serial == known ? nil : last.map { (serial, $0) } }
    }

    /// The photo as a JPEG in the folder of files to send.
    public func save() -> String? {
        guard phase == .taken, let picture = lock.withLock({ last }) else { return nil }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: ".")
        let path = OutgoingFile.folder.appendingPathComponent("Photo \(stamp).jpg").path
        return am_write_jpeg(path, picture.pixels, Int32(picture.width), Int32(picture.height), 92) == 0 ? path : nil
    }
}

/// `Media("cameraPhoto:preview")`: what the camera sees, as in a mirror, and then the photo as it will be sent.
public final class CameraPhotoView: LoomPlatformView, LoomNativeControl {
    public var view: LoomPlatformView { self }
    private let camera: CameraPhoto, picture = LoomCALayer()
    private var serial = -1, mirrored: Bool?

    public init(_ camera: CameraPhoto) {
        self.camera = camera
        super.init(frame: .zero)
        layer?.masksToBounds = true
        layer?.cornerRadius = 10
        picture.contentsGravity = .resizeAspect
        layer?.addSublayer(picture)
        MediaClock.shared.add(self) { [weak self] _ in self?.tick() }
    }

    public required init?(coder: NSCoder) { nil }
    deinit { MediaClock.shared.remove(self) }

    public func update(_ element: Element, theme: LoomTheme, animated: Bool) {}

    public override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        picture.frame = CGRect(origin: .zero, size: newSize)
        LoomCATransaction.commit()
    }

    private func tick() {
        let mirror = camera.phase != .taken
        guard let next = camera.picture(after: mirrored == mirror ? serial : -1) else { return }
        serial = next.serial
        mirrored = mirror
        var pixels = next.picture.pixels
        let width = next.picture.width, height = next.picture.height
        if mirror {
            pixels.withUnsafeMutableBytes { raw in
                let p = raw.bindMemory(to: UInt32.self)
                for y in 0..<height { for x in 0..<width / 2 { p.swapAt(y * width + x, y * width + width - 1 - x) } }
            }
        }
        picture.setPicture(LoomCGImage.bgra(pixels, width: width, height: height))
    }
}
