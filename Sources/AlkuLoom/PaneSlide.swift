import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// A value that moves with the layout, step by step (LoomSplitTween): `step` gets 0...1 on easeOut and at last 1.
final class Tween {
    private var timer: Timer?
    /// kCAMediaTimingFunctionEaseOut: a bezier with (0, 0) and (0.58, 1).
    static func easeOut(_ x: Double) -> Double {
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let t = (low + high) / 2, at = 3 * (1 - t) * t * t * 0.58 + t * t * t
            if at < x { low = t } else { high = t }
        }
        let t = (low + high) / 2
        return 3 * (1 - t) * t * t + t * t * t
    }

    func run(seconds: Double, _ step: @escaping (CGFloat) -> Void) {
        stop()
        let start = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self, self.timer === timer else { return timer.invalidate() }
            let passed = (ProcessInfo.processInfo.systemUptime - start) / (seconds * Motion.slowness)
            if passed >= 1 { self.stop() }
            step(passed >= 1 ? 1 : CGFloat(Self.easeOut(passed)))
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    func stop() { timer?.invalidate(); timer = nil }
}

/// A picture of a view as it is drawn now, in its place, for what leaves while its view shows something else already.
final class PictureView: LoomCoreView {
    init?(of view: LoomCoreView) {
        let size = view.bounds.size, scale = max(1, view.window?.backingScaleFactor ?? 1)
        guard size.width >= 1, size.height >= 1, let layer = view.layer else { return nil }
        let context = LoomCGContext(width: Int(size.width * scale), height: Int(size.height * scale))
        context.translateBy(x: 0, y: size.height * scale)
        context.scaleBy(x: scale, y: -scale)
        layer.render(in: context, presented: true)
        super.init(frame: view.frame)
        wantsLayer = true
        self.layer?.contents = context.makeImage()
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: CGPoint) -> LoomCoreView? { nil }
}

/// One column's way between the list and what is open over it (NavigationViewController's push and pop): the page comes
/// from the right edge while the list goes back by a third of the width, on the Mac's spring in 0.4 seconds, longer
/// by the share of the window the folders take.
final class PaneSlide {
    static let duration: Double = 0.4

    /// LoomNavigationStage.retreat.
    static func retreat(_ width: CGFloat) -> CGFloat { -(width / 3).rounded() }
    static func seconds(width: CGFloat, leading: CGFloat) -> Double { duration * Double(1 + max(0, leading) / max(1, width)) }

    private(set) var isRunning = false
    /// Stays as it was after a slide away: the composer, which is hidden by others for reasons of their own and only leaves
    /// the window with its chat (ShellView.layoutPanes). Hidden here, nothing brought it back.
    weak var keeps: LoomCoreView?
    /// Lays the panes out as they stand after a slide.
    var onFinish: (() -> Void)?
    private var run = 0
    private var ends: [() -> Void] = []
    private var moved: [(view: LoomCoreView, hidden: Bool)] = []

    /// Runs `body` when nothing slides: at once, or after the slide.
    func after(_ body: @escaping () -> Void) {
        if isRunning { ends.append(body) } else { body() }
    }

    /// `page` over `list`, both where they are to be when they are shown; the ones to be hidden stay until the end.
    func start(page: [LoomCoreView], list: [LoomCoreView], opening: Bool, room: CGFloat, leading: CGFloat) {
        finish()
        run += 1
        isRunning = true
        let current = run, seconds = Self.seconds(width: room + leading, leading: leading)
        for (views, away, depth) in [(list, Self.retreat(room), CGFloat(-2)), (page, room, -1)] {
            let leaves = (depth == -2) == opening
            for view in views {
                moved.append((view, leaves && view !== keeps))
                view.isHidden = false
                guard let layer = view.layer else { continue }
                layer.zPosition = depth // the folders and what floats over the window stay above both
                let spring = LoomCASpringAnimation(keyPath: "position.x")
                spring.mass = 3
                spring.stiffness = 1000
                spring.damping = 500
                spring.initialVelocity = 0
                spring.duration = 0.5
                spring.speed = Float(0.5 / seconds)
                spring.isAdditive = true
                spring.fillMode = .forwards
                spring.isRemovedOnCompletion = false
                spring.fromValue = NSNumber(value: Double(leaves ? 0 : away))
                spring.toValue = NSNumber(value: Double(leaves ? away : 0))
                layer.add(spring, forKey: "pane-slide")
            }
        }
        Motion.after(seconds) { [weak self] in
            guard let self, self.run == current else { return }
            self.finish()
            LoomTransaction.flush()
        }
    }

    /// The panes were laid out in the meantime: what slides stays on screen.
    func hold() {
        guard isRunning else { return }
        for (view, _) in moved { view.isHidden = false }
    }

    /// Ends a slide where it is: everything in its place, what was asked for afterwards done.
    func finish() {
        guard isRunning else { return }
        isRunning = false
        for (view, hidden) in moved {
            view.layer?.removeAnimation(forKey: "pane-slide")
            view.layer?.zPosition = 0
            if hidden { view.isHidden = true }
        }
        moved = []
        onFinish?()
        let ends = self.ends
        self.ends = []
        for body in ends { body() }
    }
}
