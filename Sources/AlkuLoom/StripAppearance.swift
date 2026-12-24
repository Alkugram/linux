import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// The reaction strip comes out of the pointer (ContextAddReactionsListView.appearFromCursor): a drop of 10 points rises to its place,
/// grows into a circle and spreads into the capsule; each reaction comes as the capsule reaches it.
struct StripAppearance {
    /// AppMenuCursorAppearanceExtraHeight: the room under the strip the drop starts in.
    static let extra: CGFloat = 40
    static let duration = 1.1, reveal = 0.18

    let bar: CGRect, dot: CGRect, circle: CGRect, start: CGFloat, cells: [CGFloat]
    private var starts: [Int: Double] = [:]

    /// `point`, `bar` and `cells` (the middles of what is in the strip) in the strip, whose y runs down.
    init(from point: CGPoint, bar: CGRect, height: CGFloat, cells: [CGFloat]) {
        self.bar = bar
        self.cells = cells
        let radius = bar.height / 2
        start = min(max(point.x, bar.minX + radius), bar.maxX - radius)
        dot = CGRect(x: start - 5, y: min(point.y, height + Self.extra - 10) - 9, width: 10, height: 10)
        circle = CGRect(x: start - radius, y: bar.minY, width: radius * 2, height: radius * 2)
    }

    static func spring(_ t: Double, omega: Double, damping: Double) -> CGFloat {
        let damped = omega * (1 - damping * damping).squareRoot()
        return CGFloat(1 - exp(-damping * omega * t) * (cos(damped * t) + damping * omega / damped * sin(damped * t)))
    }

    /// The capsule and each cell's size and sight so long after the start.
    mutating func frame(at t: Double) -> (capsule: CGRect, cells: [(scale: Double, opacity: Double)]) {
        let rise = Self.spring(t, omega: 17, damping: 0.55), grow = Self.spring(t, omega: 22, damping: 0.8)
        let size = dot.height + (circle.height - dot.height) * grow, middle = dot.midY + (circle.midY - dot.midY) * rise
        let base = CGRect(x: start - size / 2, y: middle - size / 2, width: size, height: size)
        let stretch = t < 0.1 ? 0 : Self.spring(t - 0.1, omega: 15, damping: 0.72)
        let left = base.minX + (bar.minX - circle.minX) * stretch, right = base.maxX + (bar.maxX - circle.maxX) * stretch
        let capsule = CGRect(x: left, y: base.minY, width: max(1, right - left), height: base.height)
        var shown: [(scale: Double, opacity: Double)] = []
        for (index, x) in cells.enumerated() {
            // Cells that wait outside the capsule for a scroll come with its end.
            let x = min(x, bar.maxX - 8)
            if starts[index] == nil, t > 0.08, capsule.minX <= x - 8, capsule.maxX >= x + 8 { starts[index] = t }
            let progress = starts[index].map { 1 - pow(1 - min(1, (t - $0) / Self.reveal), 3) } ?? 0
            shown.append((0.6 + 0.4 * progress, progress))
        }
        return (capsule, shown)
    }

    static func run(_ strip: LoomView, from point: CGPoint, bar: CGRect, cells: [CGFloat]) {
        var appearance = StripAppearance(from: point, bar: bar, height: strip.frame.height, cells: cells)
        let begin = ProcessInfo.processInfo.systemUptime
        func step(_ strip: LoomView) {
            let t = (ProcessInfo.processInfo.systemUptime - begin) / Motion.slowness
            guard t < duration else { strip.runtime.set("grow", .null); return }
            let now = appearance.frame(at: t)
            strip.runtime.set("grow", .record(LoomRecord([
                "x": .num(Double(now.capsule.minX)), "y": .num(Double(now.capsule.minY)), "w": .num(Double(now.capsule.width)), "h": .num(Double(now.capsule.height)),
                "dy": .num(Double(now.capsule.midY - bar.midY)), "cells": .list(now.cells.map { .list([.num($0.scale), .num($0.opacity)]) }),
            ])))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak strip] in
                guard let strip, strip.window != nil else { return }
                step(strip)
                LoomTransaction.flush()
            }
        }
        step(strip)
    }
}
