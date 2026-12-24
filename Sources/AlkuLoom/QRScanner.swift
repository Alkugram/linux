import AlkuCore
import Foundation

/// Reads QR codes from the camera window's pictures, twice a second, off the main thread. Tells each new code once.
@MainActor
public final class QRScanner {
    private let camera: CameraPhoto
    private var serial = -1, last = "", stopped = false
    private var onText: ((String) -> Void)?
    private static let queue = DispatchQueue(label: "alkugram.qr", qos: .userInitiated)

    public init(_ camera: CameraPhoto, onText: @escaping (String) -> Void) {
        self.camera = camera
        self.onText = onText
        look()
    }

    public func stop() { stopped = true; onText = nil }

    private func look() {
        guard !stopped else { return }
        guard let next = camera.picture(after: serial) else { again(); return }
        serial = next.serial
        let picture = next.picture
        Self.queue.async { [weak self] in
            let text = QRCodeReader.read(bgra: picture.pixels, width: picture.width, height: picture.height)
            DispatchQueue.main.async {
                guard let self, !self.stopped else { return }
                if let text, !text.isEmpty, text != self.last { self.last = text; self.onText?(text) }
                self.again()
            }
        }
    }
    private func again() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.look() } }
}
