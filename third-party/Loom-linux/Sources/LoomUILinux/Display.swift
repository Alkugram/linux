import Foundation
import LoomLinux
import LoomLinuxGtk
import LoomPlatform
import LoomUICore

public final class LoomLinuxDisplay {
    public static let shared = LoomLinuxDisplay()

    public private(set) var isStarted = false
    private var running = false
    private var clipboard = ""

    private init() {
        LoomCoreImage.encodePNG = { image in LoomDrawingReplay.canvas(for: image).map { Data($0.png()) } }
    }

    public func render(_ image: LoomCoreImage) -> Canvas? {
        LoomDrawingReplay.canvas(for: image)
    }

    @discardableResult
    public func start() -> Bool {
        guard !isStarted else { return true }
        guard Gtk.start() else { return false }
        isStarted = true
        LoomTransaction.schedule = { Gtk.idle($0) }
        LoomTransaction.didCommit = { LoomLinuxWindow.committed() }
        LoomCoreLayer.drawsWholeTree = true
        LoomSound.beeper = { Gtk.beep() }
        LoomClipboard.write = { [weak self] text in
            self?.clipboard = text
            Gtk.setClipboardText(text)
        }
        LoomClipboard.read = { [weak self] in self?.clipboard ?? "" }
        // An office program offers a picture of the text it copies: text wins over a picture, files over both.
        LoomTextFieldPaste.isOffered = {
            let offers = Gtk.clipboardOffers
            return offers.files || offers.image && !offers.text
        }
        LoomTextFieldPaste.refreshText = { [weak self] in self?.refreshClipboard($0) }
        LoomTextFieldPaste.read = { done in
            let offers = Gtk.clipboardOffers
            if offers.files {
                Gtk.readClipboardFiles { done(LoomTextFieldPaste(files: $0)) }
            } else if offers.image, !offers.text {
                Gtk.readClipboardImage { done(LoomTextFieldPaste(image: $0.map { Data($0) })) }
            } else {
                return false
            }
            return true
        }
        Gtk.every(milliseconds: 4) {
            RunLoop.main.run(mode: .default, before: Date())
            return true
        }
        return true
    }

    func refreshClipboard(_ done: @escaping () -> Void = {}) {
        Gtk.readClipboardText { [weak self] text in
            self?.clipboard = text ?? ""
            done()
        }
    }

    public func run() {
        guard start() else { return }
        running = true
        while running, !LoomLinuxWindow.windows.isEmpty { Gtk.iterate(wait: true) }
        running = false
    }

    public func quit() {
        running = false
        Gtk.idle {}
    }

    public func iterate(for seconds: Double) {
        guard start() else { return }
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { Gtk.iterate(wait: false); RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.002)) }
    }
}
