import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// Clicks on the history while messages are selected (branch mac3-actions): a click on a message's row toggles it,
/// Shift+click selects the range from the last one clicked, as Telegram for macOS's selection mode does; links and
/// other targets in the rows do nothing meanwhile. A drag takes all messages from where it began to where it is; begun beside
/// the bubbles it starts the selection (ChatSelectText.runSelector). Registered before HistoryClicks so it sees the clicks first.
public final class SelectionClicks: LoomViewPlugin {
    /// Whether messages are being selected.
    public var active: () -> Bool = { false }
    /// The message drawn by a row key.
    public var messageRows: () -> [Int: Int64] = { [:] }
    /// Gets the clicked message, and whether Shift was held.
    public var onToggle: ((Int64, Bool) -> Void)?
    /// Gets a message clicked twice while nothing is being selected; true takes the click.
    public var onDouble: ((Int64, CGPoint) -> Bool)?
    /// AlkuGram: the third click in a row.
    public var onTriple: ((Int64, CGPoint) -> Bool)?
    /// Gets the message a drag began at and the one it reaches; the first call of a drag says so.
    public var onDrag: ((_ from: Int64, _ to: Int64, _ begins: Bool) -> Void)?
    /// Whether a point of a row (its key, the point in the row) is beside what the message draws there.
    public var isBeside: ((Int, CGPoint) -> Bool)?
    /// The viewport's visible part (as TextSelector's).
    public var visible: ((LoomView) -> CGRect)?
    private var pressed: (id: Int64, range: Bool)?
    private var start: (id: Int64, point: CGPoint)?
    private var reached: Int64?
    private var pointer = CGPoint.zero
    private let autoscroll = DragScroll()

    public init() {}

    private func row(in view: LoomView, at point: CGPoint) -> (key: Int, id: Int64, rect: CGRect)? {
        for (key, id) in messageRows() {
            guard let element = view.element(id: "m\(key)") else { continue }
            let rect = view.rect(of: element)
            if rect.contains(point) { return (key, id, rect) }
        }
        return nil
    }

    func message(in view: LoomView, at point: CGPoint) -> Int64? { row(in: view, at: point)?.id }

    /// The message whose row is at the pointer's height, or the nearest one.
    private func nearest(in view: LoomView, to point: CGPoint) -> Int64? {
        var best: (id: Int64, distance: CGFloat)?
        for (key, id) in messageRows() {
            guard let element = view.element(id: "m\(key)") else { continue }
            let rect = view.rect(of: element), distance = max(rect.minY - point.y, point.y - rect.maxY, 0)
            if best.map({ distance < $0.distance }) ?? true { best = (id, distance) }
        }
        return best?.id
    }

    public func didRender(_ view: LoomView) {}
    public func transform(for element: Element) -> CATransform3D? { nil }
    public func detach(_ view: LoomView) { stop() }

    private func stop() {
        pressed = nil
        start = nil
        reached = nil
        autoscroll.stop()
    }

    public func mouseDown(_ view: LoomView, at point: CGPoint, event: PlatformPointerEvent) -> Bool {
        stop()
        let row = row(in: view, at: point)
        guard active() else {
            guard let row else { return false }
            if event.clickCount == 2 { return onDouble?(row.id, point) ?? false }
            if event.clickCount == 3 { return onTriple?(row.id, point) ?? false }
            guard event.clickCount == 1, event.modifierFlags.isDisjoint(with: [.control, .command, .shift]), onDrag != nil,
                  isBeside?(row.key, CGPoint(x: point.x - row.rect.minX, y: point.y - row.rect.minY)) == true else { return false }
            start = (row.id, point)
            return true
        }
        if let row {
            pressed = (row.id, event.modifierFlags.contains(.shift))
            start = (row.id, point)
        }
        return true
    }

    public func mouseDragged(_ view: LoomView, at point: CGPoint) -> Bool {
        guard let start else { return active() }
        pointer = point
        // Another row, or ten points up or down.
        if reached == nil {
            guard abs(point.y - start.point.y) > 10 || nearest(in: view, to: point) != start.id else { return true }
            pressed = nil
        }
        reach(view)
        autoscroll.follow(view, area: { [weak self] in self?.visible?($0) ?? $0.bounds }, pointer: { [weak self] in self?.pointer ?? .zero }) { [weak self, weak view] in
            if let self, let view { self.reach(view) }
        }
        return true
    }

    private func reach(_ view: LoomView) {
        guard let start, let id = nearest(in: view, to: pointer), id != reached else { return }
        let begins = reached == nil
        reached = id
        onDrag?(start.id, id, begins)
    }

    public func mouseUp(_ view: LoomView, at point: CGPoint) -> Bool {
        defer { stop() }
        guard active() || start != nil else { return false }
        if let pressed, message(in: view, at: point) == pressed.id { onToggle?(pressed.id, pressed.range) }
        return true
    }
}
