import AlkuLoom
import Foundation
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore
import LoomUILinux

/// Deleted messages fall to dust over the window (MessageDust.swift). Their pictures are recorded drawings; a window of
/// their size that is never shown draws them into pixels.
func installDust(_ app: AppContext, view: LoomView) {
    let dust = MessageDust(in: app.shell) { layer, size in
        let window = LoomLinuxWindow(title: "", size: CGSize(width: ceil(size.width), height: ceil(size.height)))
        let content = LoomCoreView(frame: CGRect(origin: .zero, size: size))
        content.wantsLayer = true
        window.contentView = content
        content.layer?.addSublayer(layer)
        defer { layer.removeFromSuperlayer(); window.close() }
        guard let canvas = window.snapshot() else { return nil }
        return (canvas.pixels(), canvas.width, canvas.height)
    }
    app.dust = { [unowned app] frame, radius in
        guard let canvas = app.window.snapshot() else { return }
        // What the window shows there, cut to its round shape.
        let scale = Double(canvas.width) / max(1, Double(app.window.contentSize.width)), pixels = canvas.pixels()
        let place = app.shell.convert(frame, to: nil), w = Int(Double(frame.width) * scale), h = Int(Double(frame.height) * scale)
        let left = Int(Double(place.minX) * scale), top = Int(Double(place.minY) * scale), r = min(Double(radius) * scale, Double(min(w, h)) / 2)
        guard w > 0, h > 0, left >= 0, top >= 0, left + w <= canvas.width, top + h <= canvas.height else { return }
        var cut = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let dx = max(0, r - Double(x) - 0.5, Double(x) + 0.5 - (Double(w) - r)), dy = max(0, r - Double(y) - 0.5, Double(y) + 0.5 - (Double(h) - r))
                guard dx * dx + dy * dy <= r * r else { continue }
                let from = ((top + y) * canvas.width + left + x) * 4, to = (y * w + x) * 4
                for i in 0..<4 { cut[to + i] = pixels[from + i] }
            }
        }
        let picture = LoomCALayer()
        picture.contentsGravity = .resize
        picture.contents = LoomCGImage.bgra(cut, width: w, height: h)
        _ = dust.start(picture, at: frame)
    }
    app.historyMotion.dust = { [unowned view] picture, frame in
        guard app.window.isKeyWindow, !app.modals.isOpen else { return false }
        return dust.start(picture, at: app.shell.convert(frame, from: view))
    }
}
