import AlkuLoom
import Foundation
import LoomPlatform
import LoomUICore

/// The Mac's animated theme switch (telegramUpdateTheme): the window as it was is blown away over the new look (ThemeDissolve.swift),
/// or, when a switch comes while that runs, the new look stands there at once.
private final class DissolvingPicture: LoomCoreView {
    let dissolve: ThemeDissolve
    private let begin = ProcessInfo.processInfo.systemUptime
    private var busy = false

    init(_ dissolve: ThemeDissolve, frame: CGRect, first: LoomCGImage?) {
        self.dissolve = dissolve
        super.init(frame: frame)
        wantsLayer = true
        layer?.contents = first
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: CGPoint) -> LoomCoreView? { nil }

    /// The next picture is drawn while this one is seen.
    func run() {
        guard superview != nil, !busy else { return }
        let now = (ProcessInfo.processInfo.systemUptime - begin) / Motion.slowness
        guard now < ThemeDissolve.duration else { end(); return }
        busy = true
        let dissolve = dissolve
        dissolvingQueue.async { [weak self] in
            let pixels = dissolve.draw(at: now)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 120) {
                guard let self else { return }
                self.busy = false
                self.layer?.contents = LoomCGImage.bgra(pixels, width: dissolve.width, height: dissolve.height)
                LoomTransaction.flush()
                self.run()
            }
        }
    }
    func end() { removeFromSuperview(); LoomTransaction.flush() }
}
private let dissolvingQueue = DispatchQueue(label: "alkugram.theme", qos: .userInteractive)
private weak var dissolving: DissolvingPicture?

func fadeTheme(_ change: () -> Void) {
    let interrupted = dissolving?.superview != nil
    dissolving?.end()
    guard shot == nil, !interrupted, Motion.allowed, window.isVisible, shell.bounds.width > 0, let canvas = window.snapshot() else { return change() }
    let pixels = canvas.pixels(), (width, height) = (canvas.width, canvas.height), size = shell.bounds.size
    let scale = max(1, Int((CGFloat(width) / size.width).rounded()))
    change()
    // The Mac's wind blows from the right into a dark theme, from the left into a light one.
    guard width * height > 0, let dissolve = ThemeDissolve(pixels: pixels, width: width, height: height, scale: scale, mirrored: !currentPalette.isDark) else { return }
    let view = DissolvingPicture(dissolve, frame: shell.bounds, first: LoomCGImage.bgra(pixels, width: width, height: height))
    shell.addSubview(view)
    dissolving = view
    LoomTransaction.flush()
    view.run()
}
